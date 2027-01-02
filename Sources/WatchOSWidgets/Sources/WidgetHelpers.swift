import AppIntents
import GoCoMusicKit
import Foundation
import SwiftUI
import UIKit
import WidgetKit

enum GoCoWatchWidgetKind {
    // Kinds are persisted by WidgetKit, so they come from the build
    // configuration (GoCoWatchWidgetKindPrefix) rather than a literal in
    // this file: GoCo's widgets must not collide with GoCo's.
    static let nowPlaying = GoCoIdentity.watchWidgetKindPrefix + ".nowplaying"
    static let quickPlay = GoCoIdentity.watchWidgetKindPrefix + ".quickplay"
}

enum WatchWidgetPalette {
    static let accent = Color.cyan
    static let radio = Color.cyan
    static let offline = Color.green
    static let slate = Color(white: 0.13)
}

enum GoCoWatchDeepLink {
    static let nowPlaying = WatchDeepLinks.url("nowplaying")
    static let daily = WatchDeepLinks.url("daily")
    static let fm = WatchDeepLinks.url("fm")
    static let offline = WatchDeepLinks.url("offline")
}

// MARK: - Thumbnail Loader (Zero Network, <=160px JPEG from App Group)

enum WatchWidgetArtworkLoader {
    /// Loads the pre-downsampled `<= 160px` JPEG thumbnail written by `WatchPlaybackCoordinator`.
    /// Never performs network I/O so WidgetKit stays well inside its ~30 MB memory ceiling.
    static func loadNowPlayingThumbnail(for snapshot: WatchNowPlayingSnapshot?) -> UIImage? {
        guard let snapshot, snapshot.artworkFilename != nil,
              let url = GoCoAppGroup.artworkThumbnailURL() else {
            return nil
        }
        return UIImage(contentsOfFile: url.path)
    }
}

// MARK: - Snapshot Presentation Helpers

extension WatchNowPlayingSnapshot {
    /// Live `ProgressView(timerInterval:)` range when actively playing, avoiding per-second timeline reloads.
    func timerInterval(referenceDate: Date = Date()) -> ClosedRange<Date>? {
        guard isPlaying, duration.isFinite, duration > 1, elapsed.isFinite else { return nil }
        let safeElapsed = min(max(elapsed, 0), duration)
        let start = updatedAt.addingTimeInterval(-safeElapsed)
        let end = start.addingTimeInterval(duration)
        guard end > start, end > referenceDate else { return nil }
        return start...end
    }

    var clampedProgress: Double {
        guard duration.isFinite, duration > 0, elapsed.isFinite else { return 0 }
        return min(max(elapsed / duration, 0), 1)
    }

    var accentColor: Color {
        guard let rgb = artworkRGB, rgb.count >= 3,
              rgb[0].isFinite, rgb[1].isFinite, rgb[2].isFinite else {
            return WatchWidgetPalette.accent
        }
        return Color(
            red: min(max(rgb[0], 0.25), 1.0),
            green: min(max(rgb[1], 0.25), 1.0),
            blue: min(max(rgb[2], 0.25), 1.0)
        )
    }

    var routeBadgeLabel: String {
        if route == .remoteIPhone {
            return "iPhone"
        }
        return isOffline ? "离线" : "手表"
    }

    var routeBadgeIcon: String {
        if route == .remoteIPhone {
            return "iphone"
        }
        return isOffline ? "arrow.down.circle.fill" : "applewatch"
    }

    var accessibilitySummary: String {
        let playState = isPlaying ? "正在播放" : "已暂停"
        let routeDesc: String
        if route == .remoteIPhone {
            routeDesc = "控制 iPhone"
        } else if isOffline {
            routeDesc = "手表离线播放"
        } else {
            routeDesc = "手表独立播放"
        }
        if artist.isEmpty {
            return "\(playState)，\(title)，\(routeDesc)"
        }
        return "\(playState)，\(title)，艺人 \(artist)，\(routeDesc)"
    }
}

func formatWidgetDuration(_ seconds: TimeInterval) -> String {
    let total = SafeNumericConversion.roundedNonNegativeInt(seconds)
    return String(format: "%d:%02d", total / 60, total % 60)
}

// MARK: - Smart Stack Relevance (watchOS 10 RelevantContext + watchOS 11 WidgetRelevance)

enum WatchSmartStackRelevance {
    /// Registers watchOS 10+ `RelevantIntent` hints backed by `RelevantContext` so the Smart Stack
    /// surfaces Now Playing and Quick Play cards automatically during workouts, commutes, or
    /// when headphones (AirPods) connect.
    static func registerWatchOS10RelevantIntents() {
        let intents: [RelevantIntent] = [
            RelevantIntent(
                NowPlayingWidgetConfigurationIntent(),
                widgetKind: GoCoWatchWidgetKind.nowPlaying,
                relevance: .hardware(headphones: .connected)
            ),
            RelevantIntent(
                NowPlayingWidgetConfigurationIntent(),
                widgetKind: GoCoWatchWidgetKind.nowPlaying,
                relevance: .fitness(.workoutActive)
            ),
            RelevantIntent(
                NowPlayingWidgetConfigurationIntent(),
                widgetKind: GoCoWatchWidgetKind.nowPlaying,
                relevance: .location(inferred: .commute)
            ),
            RelevantIntent(
                QuickPlayWidgetConfigurationIntent(destination: .offline),
                widgetKind: GoCoWatchWidgetKind.quickPlay,
                relevance: .fitness(.workoutActive)
            ),
            RelevantIntent(
                QuickPlayWidgetConfigurationIntent(destination: .daily),
                widgetKind: GoCoWatchWidgetKind.quickPlay,
                relevance: .hardware(headphones: .connected)
            ),
            RelevantIntent(
                QuickPlayWidgetConfigurationIntent(destination: .fm),
                widgetKind: GoCoWatchWidgetKind.quickPlay,
                relevance: .location(inferred: .commute)
            ),
        ]

        Task {
            try? await RelevantIntentManager.shared.updateRelevantIntents(intents)
        }
    }
}
