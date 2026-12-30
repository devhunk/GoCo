#if os(iOS) && canImport(ActivityKit)
import ActivityKit
import AppIntents
import GoCoMusicKit
import SwiftUI
import UIKit
import WidgetKit

// MARK: - Live Activity Widget

@available(iOS 18.0, *)
struct GoCoPlaybackLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        GoCoLiveActivityConfigurationFactory.makeConfiguration()
            .supplementalActivityFamilies([.small])
    }
}

@available(iOS 16.1, *)
struct GoCoPlaybackLiveActivityLegacyWidget: Widget {
    var body: some WidgetConfiguration {
        GoCoLiveActivityConfigurationFactory.makeConfiguration()
    }
}

@available(iOS 16.1, *)
private enum GoCoLiveActivityConfigurationFactory {
    static func makeConfiguration() -> ActivityConfiguration<GoCoPlaybackActivityAttributes> {
        ActivityConfiguration(for: GoCoPlaybackActivityAttributes.self) { context in
            GoCoLiveActivitySurfaceView(state: context.state)
                .activityBackgroundTint(backgroundTint(for: context.state))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    LiveActivityArtworkThumb(state: context.state, size: 42, cornerRadius: 10)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(primaryTitle(for: context.state))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(secondarySubtitle(for: context.state))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(primaryTitle(for: context.state))，\(secondarySubtitle(for: context.state))")
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.hasActiveTransfer {
                        Label("\(Int((context.state.transferProgress * 100).rounded()))%", systemImage: "applewatch.and.arrow.forward")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.cyan)
                            .accessibilityLabel("Apple Watch 传输进度 \(Int((context.state.transferProgress * 100).rounded()))%")
                    } else if !context.state.providerName.isEmpty {
                        Text(context.state.providerName)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .accessibilityLabel("音源平台：\(context.state.providerName)")
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        LiveActivityProgressRow(state: context.state, compact: false)
                        LiveActivityControlBar(state: context.state, compact: false)
                    }
                    .padding(.top, 4)
                }
            } compactLeading: {
                if context.state.mode == .offlineTransfer {
                    Image(systemName: "applewatch.and.arrow.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.cyan)
                        .accessibilityLabel("正在将离线歌曲传输至 Apple Watch")
                } else {
                    LiveActivityArtworkThumb(state: context.state, size: 22, cornerRadius: 5)
                }
            } compactTrailing: {
                if context.state.mode == .offlineTransfer {
                    Text("\(Int((context.state.transferProgress * 100).rounded()))%")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.cyan)
                        .accessibilityLabel("传输进度 \(Int((context.state.transferProgress * 100).rounded()))%")
                } else {
                    Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accentColor(for: context.state))
                        .accessibilityLabel(context.state.isPlaying ? "正在播放" : "已暂停")
                }
            } minimal: {
                if context.state.mode == .offlineTransfer {
                    Image(systemName: "applewatch.and.arrow.forward")
                        .font(.caption2)
                        .foregroundStyle(.cyan)
                        .accessibilityLabel("正在同步离线歌曲")
                } else {
                    Image(systemName: context.state.isPlaying ? "music.note" : "pause.fill")
                        .font(.caption2)
                        .foregroundStyle(accentColor(for: context.state))
                        .accessibilityLabel(context.state.isPlaying ? "正在播放 \(context.state.title)" : "已暂停 \(context.state.title)")
                }
            }
            .keylineTint(accentColor(for: context.state))
        }
    }

    private static func primaryTitle(for state: GoCoPlaybackActivityState) -> String {
        if state.mode == .offlineTransfer {
            return state.transferTrackTitle ?? "正在传输至 Apple Watch"
        }
        return state.hasTrack ? state.title : "GoCo"
    }

    private static func secondarySubtitle(for state: GoCoPlaybackActivityState) -> String {
        if state.mode == .offlineTransfer {
            return "Apple Watch 离线传输 \(state.transferCompletedCount)/\(max(1, state.transferTotalCount))"
        }
        return state.artist.isEmpty ? "未在播放" : state.artist
    }

    private static func accentColor(for state: GoCoPlaybackActivityState) -> Color {
        guard let rgb = state.artworkRGB, rgb.count >= 3 else {
            return state.mode == .offlineTransfer ? .cyan : .pink
        }
        return Color(
            red: min(max(rgb[0], 0.2), 1.0),
            green: min(max(rgb[1], 0.2), 1.0),
            blue: min(max(rgb[2], 0.2), 1.0)
        )
    }

    private static func backgroundTint(for state: GoCoPlaybackActivityState) -> Color {
        guard let rgb = state.artworkRGB, rgb.count >= 3 else {
            return Color.black.opacity(0.85)
        }
        return Color(
            red: rgb[0] * 0.28,
            green: rgb[1] * 0.28,
            blue: rgb[2] * 0.28
        )
        .opacity(0.92)
    }
}

// MARK: - Lock Screen & watchOS 11 Smart Stack Surface

private struct GoCoLiveActivitySurfaceView: View {
    let state: GoCoPlaybackActivityState

    var body: some View {
        if #available(iOS 18.0, *) {
            AdaptiveActivityFamilyView(state: state)
        } else {
            LockScreenBannerView(state: state)
        }
    }
}

@available(iOS 18.0, *)
private struct AdaptiveActivityFamilyView: View {
    @Environment(\.activityFamily) private var activityFamily
    let state: GoCoPlaybackActivityState

    var body: some View {
        switch activityFamily {
        case .small:
            WatchSmartStackMirrorView(state: state)
        default:
            LockScreenBannerView(state: state)
        }
    }
}

/// Dedicated compact layout rendered in the Apple Watch Smart Stack (watchOS 11+ mirroring)
/// with track metadata, live progress bar, and pause / next / favorite controls.
private struct WatchSmartStackMirrorView: View {
    let state: GoCoPlaybackActivityState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                LiveActivityArtworkThumb(state: state, size: 32, cornerRadius: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.mode == .offlineTransfer ? (state.transferTrackTitle ?? "传输至 Apple Watch") : (state.hasTrack ? state.title : "GoCo"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(headerAccessibilityLabel)
            }

            LiveActivityProgressRow(state: state, compact: true)

            if state.hasTrack {
                LiveActivityControlBar(state: state, compact: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var subtitle: String {
        if state.mode == .offlineTransfer {
            return "离线传输 \(Int((state.transferProgress * 100).rounded()))%"
        }
        return state.artist.isEmpty ? (state.isPlaying ? "正在播放" : "已暂停") : state.artist
    }

    private var headerAccessibilityLabel: String {
        if state.mode == .offlineTransfer {
            return "Apple Watch 离线传输，\(state.transferTrackTitle ?? "歌曲")，进度 \(Int((state.transferProgress * 100).rounded()))%"
        }
        let status = state.isPlaying ? "正在播放" : "已暂停"
        return "\(status)，\(state.title)，\(state.artist)"
    }
}

/// Full Lock Screen / StandBy banner view on iOS.
private struct LockScreenBannerView: View {
    let state: GoCoPlaybackActivityState

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                LiveActivityArtworkThumb(state: state, size: 46, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.hasTrack ? state.title : "GoCo 离线同步")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(bannerSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(state.hasTrack ? state.title : "GoCo 离线同步")，\(bannerSubtitle)")

                if state.hasActiveTransfer {
                    Label("\(state.transferCompletedCount)/\(max(1, state.transferTotalCount))", systemImage: "applewatch.and.arrow.forward")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.cyan)
                        .accessibilityLabel("正在向 Apple Watch 同步离线歌曲，已完成 \(state.transferCompletedCount) 首，共 \(max(1, state.transferTotalCount)) 首")
                }
            }

            LiveActivityProgressRow(state: state, compact: false)

            if state.hasTrack {
                LiveActivityControlBar(state: state, compact: false)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var bannerSubtitle: String {
        if state.mode == .offlineTransfer {
            return "正在同步至 Apple Watch · \(Int((state.transferProgress * 100).rounded()))%"
        }
        if state.hasActiveTransfer, !state.artist.isEmpty {
            return "\(state.artist) · 传输至手表 \(Int((state.transferProgress * 100).rounded()))%"
        }
        return state.artist.isEmpty ? "iPhone 播放中" : state.artist
    }
}

// MARK: - Subcomponents

private struct LiveActivityProgressRow: View {
    let state: GoCoPlaybackActivityState
    let compact: Bool

    var body: some View {
        if state.mode == .offlineTransfer {
            ProgressView(value: state.transferProgress, total: 1)
                .progressViewStyle(.linear)
                .tint(.cyan)
                .accessibilityLabel("离线同步进度")
                .accessibilityValue("\(Int((state.transferProgress * 100).rounded()))%")
        } else if let interval = state.timerInterval() {
            VStack(spacing: compact ? 2 : 4) {
                ProgressView(timerInterval: interval, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.linear)
                .tint(.white)

                if !compact {
                    HStack {
                        Text(timerInterval: interval, countsDown: false)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                        Spacer()
                        Text(formatTime(state.duration))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("播放进度")
            .accessibilityValue("正在播放，总时长 \(formatTime(state.duration))")
        } else if state.duration > 0 {
            ProgressView(value: state.clampedProgress, total: 1)
                .progressViewStyle(.linear)
                .tint(.white.opacity(0.6))
                .accessibilityLabel("播放进度")
                .accessibilityValue("\(Int((state.clampedProgress * 100).rounded()))%")
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct LiveActivityControlBar: View {
    let state: GoCoPlaybackActivityState
    let compact: Bool

    var body: some View {
        if #available(iOS 17.0, *) {
            HStack(spacing: compact ? 10 : 18) {
                Button(intent: ToggleIOSFavoriteIntent()) {
                    Image(systemName: state.isFavorite ? "heart.fill" : "heart")
                        .font(compact ? .caption.weight(.semibold) : .body.weight(.semibold))
                        .foregroundStyle(state.isFavorite ? .pink : .white.opacity(0.85))
                        .frame(maxWidth: .infinity, minHeight: compact ? 26 : 32)
                        .background(Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.isFavorite ? "取消喜爱" : "喜爱")

                if !compact {
                    Button(intent: PreviousIOSTrackIntent()) {
                        Image(systemName: "backward.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("上一首")
                }

                Button(intent: ToggleIOSPlaybackIntent()) {
                    Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                        .font(compact ? .caption.weight(.bold) : .body.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: compact ? 26 : 32)
                        .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.isPlaying ? "暂停播放" : "继续播放")

                Button(intent: NextIOSTrackIntent()) {
                    Image(systemName: "forward.fill")
                        .font(compact ? .caption.weight(.semibold) : .body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: compact ? 26 : 32)
                        .background(Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("下一首")
            }
        } else {
            HStack(spacing: 8) {
                Image(systemName: state.isPlaying ? "speaker.wave.2.fill" : "pause.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
                Text(state.isPlaying ? "正在播放" : "已暂停")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                if state.isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.caption)
                        .foregroundStyle(.pink)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(state.isPlaying ? "正在播放" : "已暂停")
        }
    }
}

private struct LiveActivityArtworkThumb: View {
    let state: GoCoPlaybackActivityState
    let size: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        Group {
            if let image = loadThumbnailImage() {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.white.opacity(0.15))
                    Image(systemName: state.mode == .offlineTransfer ? "applewatch.and.arrow.forward" : "music.note")
                        .font(.system(size: size * 0.45, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }

    private func loadThumbnailImage() -> UIImage? {
        guard state.artworkFilename != nil,
              let url = GoCoAppGroup.liveActivityArtworkThumbnailURL() else {
            return nil
        }
        return UIImage(contentsOfFile: url.path)
    }
}
#endif
