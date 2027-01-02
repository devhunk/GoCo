import AppIntents
import GoCoMusicKit
import SwiftUI
import UIKit
import WidgetKit

// MARK: - Timeline Entry

struct NowPlayingEntry: TimelineEntry {
    let date: Date
    let snapshot: WatchNowPlayingSnapshot?
    let thumbnail: UIImage?
    let relevance: TimelineEntryRelevance?

    static var placeholder: NowPlayingEntry {
        NowPlayingEntry(
            date: Date(),
            snapshot: WatchNowPlayingSnapshot(
                trackID: 1,
                provider: .netease,
                title: "夜曲",
                artist: "周杰伦",
                album: "十一月的萧邦",
                artworkFilename: nil,
                artworkRGB: [0.92, 0.28, 0.45],
                isPlaying: true,
                isFavorite: true,
                isOffline: true,
                elapsed: 64,
                duration: 226,
                route: .local,
                updatedAt: Date()
            ),
            thumbnail: nil,
            relevance: TimelineEntryRelevance(score: 80, duration: 226)
        )
    }
}

// MARK: - Timeline Provider

struct NowPlayingTimelineProvider: AppIntentTimelineProvider {
    typealias Entry = NowPlayingEntry
    typealias Intent = NowPlayingWidgetConfigurationIntent

    func recommendations() -> [AppIntentRecommendation<NowPlayingWidgetConfigurationIntent>] {
        [
            AppIntentRecommendation(
                intent: NowPlayingWidgetConfigurationIntent(),
                description: "正在播放"
            ),
        ]
    }

    func placeholder(in context: Context) -> NowPlayingEntry {
        .placeholder
    }

    func snapshot(for configuration: NowPlayingWidgetConfigurationIntent, in context: Context) async -> NowPlayingEntry {
        if context.isPreview, GoCoAppGroup.readNowPlaying() == nil {
            return .placeholder
        }
        return currentEntry(at: Date())
    }

    func timeline(
        for configuration: NowPlayingWidgetConfigurationIntent,
        in context: Context
    ) async -> Timeline<NowPlayingEntry> {
        WatchSmartStackRelevance.registerWatchOS10RelevantIntents()

        let now = Date()
        let current = currentEntry(at: now)
        var entries: [NowPlayingEntry] = [current]

        // When playing, add a single boundary entry at track end so ProgressView(timerInterval:)
        // settles cleanly without ever polling or scheduling per-second reloads.
        if let snapshot = current.snapshot,
           let interval = snapshot.timerInterval(referenceDate: now),
           interval.upperBound > now.addingTimeInterval(2) {
            let finishedSnapshot = WatchNowPlayingSnapshot(
                trackID: snapshot.trackID,
                provider: snapshot.provider,
                title: snapshot.title,
                artist: snapshot.artist,
                album: snapshot.album,
                artworkFilename: snapshot.artworkFilename,
                artworkRGB: snapshot.artworkRGB,
                isPlaying: false,
                isFavorite: snapshot.isFavorite,
                isOffline: snapshot.isOffline,
                elapsed: snapshot.duration,
                duration: snapshot.duration,
                route: snapshot.route,
                updatedAt: interval.upperBound
            )
            entries.append(
                NowPlayingEntry(
                    date: interval.upperBound,
                    snapshot: finishedSnapshot,
                    thumbnail: current.thumbnail,
                    relevance: TimelineEntryRelevance(score: 25, duration: 600)
                )
            )
        }

        // Reloads are pushed exclusively on state transitions by WatchPlaybackCoordinator.
        return Timeline(entries: entries, policy: .never)
    }

    @available(watchOS 11.0, *)
    func relevance() async -> WidgetRelevance<NowPlayingWidgetConfigurationIntent> {
        let config = NowPlayingWidgetConfigurationIntent()
        return WidgetRelevance([
            WidgetRelevanceAttribute(configuration: config, context: .hardware(headphones: .connected)),
            WidgetRelevanceAttribute(configuration: config, context: .fitness(.workoutActive)),
            WidgetRelevanceAttribute(configuration: config, context: .location(inferred: .commute)),
        ])
    }

    private func currentEntry(at date: Date) -> NowPlayingEntry {
        let snapshot = GoCoAppGroup.readNowPlaying()
        let thumbnail = WatchWidgetArtworkLoader.loadNowPlayingThumbnail(for: snapshot)
        let relevance = Self.makeRelevance(for: snapshot, at: date)
        return NowPlayingEntry(
            date: date,
            snapshot: snapshot,
            thumbnail: thumbnail,
            relevance: relevance
        )
    }

    private static func makeRelevance(for snapshot: WatchNowPlayingSnapshot?, at date: Date) -> TimelineEntryRelevance {
        guard let snapshot else {
            return TimelineEntryRelevance(score: 5, duration: 0)
        }
        if snapshot.isPlaying {
            let remaining = max(30, snapshot.duration - snapshot.elapsed)
            return TimelineEntryRelevance(score: 95, duration: remaining)
        }
        let age = date.timeIntervalSince(snapshot.updatedAt)
        if age < 1800 {
            return TimelineEntryRelevance(score: 40, duration: max(60, 1800 - age))
        }
        return TimelineEntryRelevance(score: 12, duration: 0)
    }
}

// MARK: - Widget Configuration

struct NowPlayingWidget: Widget {
    let kind: String = GoCoWatchWidgetKind.nowPlaying

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: NowPlayingWidgetConfigurationIntent.self,
            provider: NowPlayingTimelineProvider()
        ) { entry in
            NowPlayingWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("正在播放")
        .description("显示当前歌曲、实时进度与快捷播放控制")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryCorner,
            .accessoryInline,
        ])
    }
}

// MARK: - Views

private struct NowPlayingWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NowPlayingEntry

    var body: some View {
        Group {
            switch family {
            case .accessoryRectangular:
                NowPlayingRectangularView(entry: entry)
            case .accessoryCircular:
                NowPlayingCircularView(entry: entry)
            case .accessoryCorner:
                NowPlayingCornerView(entry: entry)
            case .accessoryInline:
                NowPlayingInlineView(entry: entry)
            default:
                NowPlayingRectangularView(entry: entry)
            }
        }
        .widgetURL(GoCoWatchDeepLink.nowPlaying)
        .containerBackground(for: .widget) {
            backgroundFill
        }
    }

    @ViewBuilder
    private var backgroundFill: some View {
        if family == .accessoryRectangular, let snapshot = entry.snapshot {
            LinearGradient(
                colors: [
                    snapshot.accentColor.opacity(0.32),
                    Color.black.opacity(0.85),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            Color.clear
        }
    }
}

/// Smart Stack & Rectangular Complication with artwork, live timer progress, and interactive controls.
private struct NowPlayingRectangularView: View {
    let entry: NowPlayingEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    artworkView(snapshot: snapshot, size: 28, cornerRadius: 6)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(snapshot.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        HStack(spacing: 3) {
                            Image(systemName: snapshot.routeBadgeIcon)
                                .font(.system(size: 8, weight: .semibold))
                            Text(snapshot.artist.isEmpty ? snapshot.routeBadgeLabel : snapshot.artist)
                                .font(.caption2)
                                .lineLimit(1)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(snapshot.accessibilitySummary)

                    HStack(spacing: 4) {
                        Button(intent: ToggleWatchPlaybackIntent()) {
                            Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 11, weight: .bold))
                                .frame(width: 24, height: 24)
                                .background(snapshot.accentColor.opacity(0.3), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(snapshot.isPlaying ? "暂停播放" : "继续播放")

                        Button(intent: NextTrackIntent()) {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 22, height: 24)
                                .background(Color.white.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("下一首")
                    }
                }

                progressBar(for: snapshot)
            }
        } else {
            HStack(spacing: 8) {
                Image(systemName: "music.note")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(WatchWidgetPalette.accent)
                    .frame(width: 28, height: 28)
                    .background(WatchWidgetPalette.accent.opacity(0.2), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text("GoCo")
                        .font(.caption.weight(.semibold))
                    Text("轻点以开始播放")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("GoCo，未在播放")
        }
    }

    @ViewBuilder
    private func progressBar(for snapshot: WatchNowPlayingSnapshot) -> some View {
        if let interval = snapshot.timerInterval(referenceDate: entry.date) {
            HStack(spacing: 5) {
                ProgressView(timerInterval: interval, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.linear)
                .tint(snapshot.accentColor)

                Text(timerInterval: interval, countsDown: false)
                    .font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 26, alignment: .trailing)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("播放进度")
            .accessibilityValue("正在播放，总时长 \(formatWidgetDuration(snapshot.duration))")
        } else if snapshot.duration.isFinite, snapshot.duration > 0 {
            HStack(spacing: 5) {
                ProgressView(value: snapshot.clampedProgress, total: 1)
                    .progressViewStyle(.linear)
                    .tint(snapshot.accentColor.opacity(0.75))

                Text(formatWidgetDuration(snapshot.elapsed))
                    .font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 26, alignment: .trailing)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("播放进度")
            .accessibilityValue("已暂停，进度 \(SafeNumericConversion.roundedNonNegativeInt(snapshot.clampedProgress * 100))%")
        }
    }

    @ViewBuilder
    private func artworkView(snapshot: WatchNowPlayingSnapshot, size: CGFloat, cornerRadius: CGFloat) -> some View {
        Group {
            if let thumbnail = entry.thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(snapshot.accentColor.opacity(0.28))
                    Image(systemName: snapshot.isPlaying ? "waveform" : "music.note")
                        .font(.system(size: size * 0.45, weight: .semibold))
                        .foregroundStyle(snapshot.accentColor)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Circular complication with live progress ring and artwork / play-state glyph.
private struct NowPlayingCircularView: View {
    let entry: NowPlayingEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            ZStack {
                if let interval = snapshot.timerInterval(referenceDate: entry.date) {
                    ProgressView(timerInterval: interval, countsDown: false) {
                        EmptyView()
                    } currentValueLabel: {
                        circularCenterContent(snapshot: snapshot)
                    }
                    .progressViewStyle(.circular)
                    .tint(snapshot.accentColor)
                } else {
                    Gauge(value: snapshot.clampedProgress, in: 0...1) {
                        EmptyView()
                    } currentValueLabel: {
                        circularCenterContent(snapshot: snapshot)
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(snapshot.accentColor)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(snapshot.accessibilitySummary)
            .accessibilityValue(snapshot.duration.isFinite && snapshot.duration > 0 ? "进度 \(SafeNumericConversion.roundedNonNegativeInt(snapshot.clampedProgress * 100))%" : "")
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "music.note")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(WatchWidgetPalette.accent)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("GoCo，未在播放")
        }
    }

    @ViewBuilder
    private func circularCenterContent(snapshot: WatchNowPlayingSnapshot) -> some View {
        if let thumbnail = entry.thumbnail {
            Image(uiImage: thumbnail)
                .resizable()
                .scaledToFill()
                .frame(width: 24, height: 24)
                .clipShape(Circle())
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: snapshot.isPlaying ? "play.fill" : "pause.fill")
                        .font(.system(size: 7, weight: .bold))
                        .padding(2)
                        .background(Color.black.opacity(0.7), in: Circle())
                }
        } else {
            Image(systemName: snapshot.isPlaying ? "waveform" : "pause.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(snapshot.accentColor)
        }
    }
}

/// Corner complication with curved bezel label / live progress gauge.
private struct NowPlayingCornerView: View {
    let entry: NowPlayingEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            ZStack {
                if let thumbnail = entry.thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 24, height: 24)
                        .clipShape(Circle())
                } else {
                    Image(systemName: snapshot.isPlaying ? "waveform" : "music.note")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(snapshot.accentColor)
                }
            }
            .widgetCurvesContent()
            .widgetLabel {
                if let interval = snapshot.timerInterval(referenceDate: entry.date) {
                    ProgressView(timerInterval: interval, countsDown: false) {
                        Text(snapshot.title)
                    } currentValueLabel: {
                        Text(snapshot.title)
                    }
                    .tint(snapshot.accentColor)
                } else {
                    Text(snapshot.title)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(snapshot.accessibilitySummary)
        } else {
            Image(systemName: "music.note")
                .font(.title3.weight(.semibold))
                .foregroundStyle(WatchWidgetPalette.accent)
                .widgetCurvesContent()
                .widgetLabel {
                    Text("GoCo")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("GoCo，未在播放")
        }
    }
}

/// Inline complication for watch faces with single-line text slots.
private struct NowPlayingInlineView: View {
    let entry: NowPlayingEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            let line = snapshot.artist.isEmpty ? snapshot.title : "\(snapshot.title) · \(snapshot.artist)"
            Label(line, systemImage: snapshot.isPlaying ? "waveform" : "pause.fill")
                .accessibilityLabel(snapshot.accessibilitySummary)
        } else {
            Label("GoCo", systemImage: "music.note")
                .accessibilityLabel("GoCo")
        }
    }
}
