import AppIntents
import GoCoMusicKit
import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

// MARK: - Playback Control Intents (Audio Process, No Foreground UI)

/// Toggles playback in the Watch app's audio process without bringing up foreground UI.
/// Used by interactive Watch widgets (`Button(intent:)`), Siri, and Shortcuts.
struct ToggleWatchPlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放或暂停"
    static var description = IntentDescription("切换 GoCo 的播放或暂停状态。")
    static var openAppWhenRun: Bool = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !GOCO_WATCH_WIDGET_EXTENSION
        let coordinator = WatchPlaybackCoordinator.shared
        let restored = await coordinator.prepareForPlaybackIntent(autoplayIfRestored: true)
        if !restored {
            coordinator.togglePlayback()
        }
        #endif
        return .result()
    }
}

/// Skips to the next track in the Watch app's audio process without launching UI.
struct NextTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "下一首"
    static var description = IntentDescription("切换到当前队列的下一首歌曲。")
    static var openAppWhenRun: Bool = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !GOCO_WATCH_WIDGET_EXTENSION
        let coordinator = WatchPlaybackCoordinator.shared
        _ = await coordinator.prepareForPlaybackIntent(autoplayIfRestored: false)
        coordinator.next()
        #endif
        return .result()
    }
}

/// Returns to the previous track in the Watch app's audio process without launching UI.
struct PreviousTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "上一首"
    static var description = IntentDescription("切换到当前队列的上一首歌曲。")
    static var openAppWhenRun: Bool = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !GOCO_WATCH_WIDGET_EXTENSION
        let coordinator = WatchPlaybackCoordinator.shared
        _ = await coordinator.prepareForPlaybackIntent(autoplayIfRestored: false)
        coordinator.previous()
        #endif
        return .result()
    }
}

/// Toggles favorite status for the current track in the Watch app's audio process.
struct ToggleFavoriteIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "喜爱当前歌曲"
    static var description = IntentDescription("将正在播放的歌曲设为喜爱或取消喜爱。")
    static var openAppWhenRun: Bool = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !GOCO_WATCH_WIDGET_EXTENSION
        let coordinator = WatchPlaybackCoordinator.shared
        _ = await coordinator.prepareForPlaybackIntent(autoplayIfRestored: false)
        coordinator.toggleFavorite()
        #endif
        return .result()
    }
}

// MARK: - Launch Intents (Siri & Apple Watch Ultra Action Button)

/// Launches GoCo on Apple Watch and starts the aggregated 5-platform Daily Mix.
struct PlayDailyMixIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放每日推荐"
    static var description = IntentDescription("打开 GoCo 并播放聚合每日推荐播放列表。")
    static var openAppWhenRun: Bool = true

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !GOCO_WATCH_WIDGET_EXTENSION
        let coordinator = WatchPlaybackCoordinator.shared
        coordinator.activate()
        await coordinator.playDailyRecommendations()
        #endif
        return .result()
    }
}

/// Launches GoCo on Apple Watch and immediately plays the downloaded offline library.
struct PlayOfflineFavoritesIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放已下载音乐"
    static var description = IntentDescription("打开 GoCo 并播放已下载至 Apple Watch 的歌曲。")
    static var openAppWhenRun: Bool = true

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !GOCO_WATCH_WIDGET_EXTENSION
        let coordinator = WatchPlaybackCoordinator.shared
        coordinator.activate()
        if WatchOfflineManager.shared.items.isEmpty {
            await WatchOfflineManager.shared.refreshState()
        }
        coordinator.playOfflineLibrary()
        #endif
        return .result()
    }
}

/// Launches GoCo on Apple Watch and starts Personal FM radio.
struct PlayPersonalFMIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放私人漫游"
    static var description = IntentDescription("打开 GoCo 并启动私人漫游电台。")
    static var openAppWhenRun: Bool = true

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !GOCO_WATCH_WIDGET_EXTENSION
        let coordinator = WatchPlaybackCoordinator.shared
        coordinator.activate()
        await coordinator.playPersonalFM()
        #endif
        return .result()
    }
}

// MARK: - Widget Configuration Intents (Shared Between App & Watch Widgets)

/// Parameter-free configuration intent for `NowPlayingWidget` so Smart Stack `RelevantIntent`
/// (watchOS 10+) and `WidgetRelevance` (watchOS 11+) can promote it automatically without prompting the user.
struct NowPlayingWidgetConfigurationIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "正在播放"
    static var description = IntentDescription("显示当前播放曲目、实时进度与快捷控制。")

    init() {}
}

/// One-tap destination for `QuickPlayWidget` complications and Smart Stack cards.
enum WatchQuickPlayDestination: String, AppEnum, CaseIterable, Sendable {
    case daily
    case fm
    case offline

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "快捷播放入口")
    }

    static var caseDisplayRepresentations: [WatchQuickPlayDestination: DisplayRepresentation] {
        [
            .daily: DisplayRepresentation(
                title: "每日推荐",
                subtitle: "全平台聚合精选",
                image: .init(systemName: "sparkles")
            ),
            .fm: DisplayRepresentation(
                title: "私人漫游",
                subtitle: "随心电台",
                image: .init(systemName: "dot.radiowaves.left.and.right")
            ),
            .offline: DisplayRepresentation(
                title: "已下载",
                subtitle: "离线播放",
                image: .init(systemName: "arrow.down.circle.fill")
            ),
        ]
    }

    var title: String {
        switch self {
        case .daily: return "每日推荐"
        case .fm: return "私人漫游"
        case .offline: return "已下载"
        }
    }

    var shortTitle: String {
        switch self {
        case .daily: return "推荐"
        case .fm: return "漫游"
        case .offline: return "离线"
        }
    }

    var defaultSubtitle: String {
        switch self {
        case .daily: return "聚合精选"
        case .fm: return "随心电台"
        case .offline: return "离线播放"
        }
    }

    var systemImage: String {
        switch self {
        case .daily: return "sparkles"
        case .fm: return "dot.radiowaves.left.and.right"
        case .offline: return "arrow.down.circle.fill"
        }
    }

    var deepLink: URL {
        switch self {
        case .daily: return WatchDeepLinks.url("daily")
        case .fm: return WatchDeepLinks.url("fm")
        case .offline: return WatchDeepLinks.url("offline")
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .daily: return "播放每日推荐"
        case .fm: return "播放私人漫游"
        case .offline: return "播放已下载音乐"
        }
    }
}

/// Configuration intent for `QuickPlayWidget`, allowing circular / corner / inline complications
/// to pin Personal FM, Offline Library, or Daily Mix while rectangular shows all three.
struct QuickPlayWidgetConfigurationIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "快捷播放"
    static var description = IntentDescription("快速打开每日推荐、私人漫游或已下载音乐。")

    @Parameter(title: "默认入口", default: .daily)
    var destination: WatchQuickPlayDestination

    init() {
        self.destination = .daily
    }

    init(destination: WatchQuickPlayDestination) {
        self.destination = destination
    }
}
