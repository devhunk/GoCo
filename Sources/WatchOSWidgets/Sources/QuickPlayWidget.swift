import AppIntents
import GoCoMusicKit
import SwiftUI
import WidgetKit

// MARK: - Timeline Entry

struct QuickPlayEntry: TimelineEntry {
    let date: Date
    let destination: WatchQuickPlayDestination
    let snapshot: WatchQuickPlaySnapshot
    let relevance: TimelineEntryRelevance?

    static func defaultSnapshot(at date: Date = Date()) -> WatchQuickPlaySnapshot {
        WatchQuickPlaySnapshot(
            items: [
                WatchQuickPlayItem(
                    id: "daily",
                    title: "每日推荐",
                    subtitle: "聚合精选",
                    systemImage: "sparkles",
                    deepLink: GoCoWatchDeepLink.daily
                ),
                WatchQuickPlayItem(
                    id: "fm",
                    title: "私人漫游",
                    subtitle: "随心电台",
                    systemImage: "dot.radiowaves.left.and.right",
                    deepLink: GoCoWatchDeepLink.fm
                ),
                WatchQuickPlayItem(
                    id: "offline",
                    title: "离线曲库",
                    subtitle: "无网也能听",
                    systemImage: "arrow.down.circle.fill",
                    deepLink: GoCoWatchDeepLink.offline
                ),
            ],
            offlineTrackCount: 0,
            updatedAt: date
        )
    }

    static var placeholder: QuickPlayEntry {
        QuickPlayEntry(
            date: Date(),
            destination: .daily,
            snapshot: WatchQuickPlaySnapshot(
                items: defaultSnapshot().items,
                offlineTrackCount: 24,
                updatedAt: Date()
            ),
            relevance: TimelineEntryRelevance(score: 30, duration: 0)
        )
    }
}

// MARK: - Timeline Provider

struct QuickPlayTimelineProvider: AppIntentTimelineProvider {
    typealias Entry = QuickPlayEntry
    typealias Intent = QuickPlayWidgetConfigurationIntent

    func recommendations() -> [AppIntentRecommendation<QuickPlayWidgetConfigurationIntent>] {
        [
            AppIntentRecommendation(
                intent: QuickPlayWidgetConfigurationIntent(destination: .daily),
                description: "每日推荐"
            ),
            AppIntentRecommendation(
                intent: QuickPlayWidgetConfigurationIntent(destination: .fm),
                description: "私人漫游"
            ),
            AppIntentRecommendation(
                intent: QuickPlayWidgetConfigurationIntent(destination: .offline),
                description: "离线曲库"
            ),
        ]
    }

    func placeholder(in context: Context) -> QuickPlayEntry {
        .placeholder
    }

    func snapshot(for configuration: QuickPlayWidgetConfigurationIntent, in context: Context) async -> QuickPlayEntry {
        let now = Date()
        let stored = GoCoAppGroup.readQuickPlay() ?? QuickPlayEntry.defaultSnapshot(at: now)
        return QuickPlayEntry(
            date: now,
            destination: configuration.destination,
            snapshot: stored,
            relevance: makeRelevance(for: configuration.destination, snapshot: stored)
        )
    }

    func timeline(
        for configuration: QuickPlayWidgetConfigurationIntent,
        in context: Context
    ) async -> Timeline<QuickPlayEntry> {
        WatchSmartStackRelevance.registerWatchOS10RelevantIntents()

        let now = Date()
        let stored = GoCoAppGroup.readQuickPlay() ?? QuickPlayEntry.defaultSnapshot(at: now)
        let entry = QuickPlayEntry(
            date: now,
            destination: configuration.destination,
            snapshot: stored,
            relevance: makeRelevance(for: configuration.destination, snapshot: stored)
        )
        return Timeline(entries: [entry], policy: .never)
    }

    @available(watchOS 11.0, *)
    func relevance() async -> WidgetRelevance<QuickPlayWidgetConfigurationIntent> {
        WidgetRelevance([
            WidgetRelevanceAttribute(
                configuration: QuickPlayWidgetConfigurationIntent(destination: .offline),
                context: .fitness(.workoutActive)
            ),
            WidgetRelevanceAttribute(
                configuration: QuickPlayWidgetConfigurationIntent(destination: .daily),
                context: .hardware(headphones: .connected)
            ),
            WidgetRelevanceAttribute(
                configuration: QuickPlayWidgetConfigurationIntent(destination: .fm),
                context: .location(inferred: .commute)
            ),
        ])
    }

    private func makeRelevance(
        for destination: WatchQuickPlayDestination,
        snapshot: WatchQuickPlaySnapshot
    ) -> TimelineEntryRelevance {
        let score: Float = (destination == .offline && snapshot.offlineTrackCount > 0) ? 45 : 30
        return TimelineEntryRelevance(score: score, duration: 0)
    }
}

// MARK: - Widget Configuration

struct QuickPlayWidget: Widget {
    let kind: String = GoCoWatchWidgetKind.quickPlay

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: QuickPlayWidgetConfigurationIntent.self,
            provider: QuickPlayTimelineProvider()
        ) { entry in
            QuickPlayWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("快捷播放")
        .description("一键打开私人漫游、离线曲库或每日推荐")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryCorner,
            .accessoryInline,
        ])
    }
}

// MARK: - Views

private struct QuickPlayWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: QuickPlayEntry

    var body: some View {
        Group {
            switch family {
            case .accessoryRectangular:
                QuickPlayRectangularView(entry: entry)
            case .accessoryCircular:
                QuickPlayCircularView(entry: entry)
            case .accessoryCorner:
                QuickPlayCornerView(entry: entry)
            case .accessoryInline:
                QuickPlayInlineView(entry: entry)
            default:
                QuickPlayRectangularView(entry: entry)
            }
        }
        .widgetURL(entry.destination.deepLink)
        .containerBackground(for: .widget) {
            if family == .accessoryRectangular {
                LinearGradient(
                    colors: [WatchWidgetPalette.slate, Color.black.opacity(0.85)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            } else {
                Color.clear
            }
        }
    }
}

/// Rectangular / Smart Stack card with three one-tap deep-link tiles:
/// Daily Mix (`gocowatch://daily`), Personal FM (`gocowatch://fm`), Offline (`gocowatch://offline`).
private struct QuickPlayRectangularView: View {
    let entry: QuickPlayEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: "music.note")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WatchWidgetPalette.accent)
                Text("快捷播放")
                    .font(.caption2.weight(.semibold))
                Spacer()
                if entry.snapshot.offlineTrackCount > 0 {
                    Text("离线 \(entry.snapshot.offlineTrackCount) 首")
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                entry.snapshot.offlineTrackCount > 0
                    ? "GoCo 快捷播放，本地已缓存 \(entry.snapshot.offlineTrackCount) 首离线歌曲"
                    : "GoCo 快捷播放"
            )

            HStack(spacing: 5) {
                quickTile(
                    destination: .daily,
                    badge: nil
                )
                quickTile(
                    destination: .fm,
                    badge: nil
                )
                quickTile(
                    destination: .offline,
                    badge: entry.snapshot.offlineTrackCount > 0 ? "\(entry.snapshot.offlineTrackCount)" : nil
                )
            }
        }
    }

    private func quickTile(
        destination: WatchQuickPlayDestination,
        badge: String?
    ) -> some View {
        let tint = destination.tint
        return Link(destination: destination.deepLink) {
            VStack(spacing: 2) {
                Image(systemName: destination.systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                Text(destination.shortTitle)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .accessibilityLabel(destination.accessibilityLabel)
        .accessibilityValue(badge.map { "已缓存 \($0) 首" } ?? destination.defaultSubtitle)
    }
}

private struct QuickPlayCircularView: View {
    let entry: QuickPlayEntry

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 1) {
                Image(systemName: entry.destination.systemImage)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(entry.destination.tint)
                Text(entry.destination.shortTitle)
                    .font(.system(size: 9, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.destination.accessibilityLabel)
        .accessibilityValue(valueDescription)
    }

    private var valueDescription: String {
        if entry.destination == .offline, entry.snapshot.offlineTrackCount > 0 {
            return "已缓存 \(entry.snapshot.offlineTrackCount) 首"
        }
        return entry.destination.defaultSubtitle
    }
}

private struct QuickPlayCornerView: View {
    let entry: QuickPlayEntry

    var body: some View {
        Image(systemName: entry.destination.systemImage)
            .font(.title3.weight(.semibold))
            .foregroundStyle(entry.destination.tint)
            .widgetCurvesContent()
            .widgetLabel {
                if entry.destination == .offline, entry.snapshot.offlineTrackCount > 0 {
                    Text("离线 \(entry.snapshot.offlineTrackCount)首")
                } else {
                    Text(entry.destination.title)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entry.destination.accessibilityLabel)
    }
}

private extension WatchQuickPlayDestination {
    var tint: Color {
        switch self {
        case .daily: return WatchWidgetPalette.accent
        case .fm: return WatchWidgetPalette.radio
        case .offline: return WatchWidgetPalette.offline
        }
    }
}

private struct QuickPlayInlineView: View {
    let entry: QuickPlayEntry

    var body: some View {
        let labelText: String = {
            if entry.destination == .offline, entry.snapshot.offlineTrackCount > 0 {
                return "\(entry.destination.title) · \(entry.snapshot.offlineTrackCount)首"
            }
            return "GoCo · \(entry.destination.title)"
        }()

        Label(labelText, systemImage: entry.destination.systemImage)
            .accessibilityLabel(entry.destination.accessibilityLabel)
    }
}
