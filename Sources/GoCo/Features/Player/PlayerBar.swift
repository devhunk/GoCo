#if os(iOS)
import SwiftUI

/// Shared favorite glyph for song rows, the full player and playback controls.
struct PlayerHeartIcon: View {
    let liked: Bool
    var size: CGFloat = 22
    var tint: Color = .primary
    var feedbackTrigger = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Image(systemName: "heart")
                .opacity(liked ? 0 : 1)
            Image(systemName: "heart.fill")
                .foregroundStyle(Color(red: 1, green: 59 / 255.0, blue: 48 / 255.0))
                .opacity(liked ? 1 : 0)
        }
        .font(.system(size: size, weight: .regular))
        .foregroundStyle(tint)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: liked)
        .modifier(PlayerSymbolBounce(trigger: feedbackTrigger))
        .accessibilityHidden(true)
    }
}

/// Keep animation identity with the song; optimistic state changes only fade.
/// A single bounce confirms a completed favorite request from this button.
struct PlayerFavoriteButton: View {
    let trackID: Int?
    var size: CGFloat = 22
    var side: CGFloat = 44
    var tint: Color = .primary

    var body: some View {
        PlayerFavoriteButtonBody(trackID: trackID, size: size, side: side, tint: tint)
            .id(trackID)
    }

    /// Both the heart and the row menu wait for the optimistic edit to settle.
    static func toggleFavorite(trackID: Int, account: AccountStore, onAdded: () -> Void = {}) async {
        let session = account.sessionRevision
        let wasLiked = account.isLiked(trackID)
        await account.toggleLike(trackID: trackID)
        guard session == account.sessionRevision, wasLiked != account.isLiked(trackID) else { return }
        if wasLiked {
            AppHaptics.selection()
        } else {
            AppHaptics.lightImpact()
            onAdded()
        }
    }
}

private struct PlayerFavoriteButtonBody: View {
    let trackID: Int?
    let size: CGFloat
    let side: CGFloat
    let tint: Color
    @EnvironmentObject private var account: AccountStore
    @State private var feedbackTrigger = 0
    @State private var isUpdating = false

    var body: some View {
        let liked = trackID.map { account.isLiked($0) } ?? false
        Button {
            guard let trackID, !isUpdating else { return }
            isUpdating = true
            Task { @MainActor in
                defer { isUpdating = false }
                await PlayerFavoriteButton.toggleFavorite(trackID: trackID, account: account) {
                    feedbackTrigger += 1
                }
            }
        } label: {
            PlayerHeartIcon(liked: liked, size: size, tint: tint, feedbackTrigger: feedbackTrigger)
                .frame(width: side, height: side)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(trackID == nil || !account.provider(for: trackID).supportsFavoriteChanges)
        .accessibilityLabel(liked ? "取消喜爱" : "喜爱")
        .accessibilityValue(liked ? "已喜爱" : "未喜爱")
        .help(liked ? String(localized: "取消喜爱") : String(localized: "喜爱"))
    }
}

// MARK: - Like button

struct LikeButton: View {
    let trackID: Int
    var size: CGFloat = 13

    var body: some View {
        PlayerFavoriteButton(trackID: trackID, size: size, side: 26)
    }
}

/// The system-volume adapter supplies its observed level on iOS.
struct PlayerVolumeIcon: View {
    let volume: Double
    var size: CGFloat = 15

    private var symbol: String {
        switch volume {
        case ...0.001: return "speaker.slash.fill"
        case ..<0.35: return "speaker.wave.1.fill"
        case ..<0.7: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size))
            .modifier(PlayerSymbolTransition(symbol: symbol))
            .frame(width: 22)
            .accessibilityHidden(true)
    }
}

/// Local buttons and artwork swipes share one feedback path. Remote commands
/// and automatic track changes call the playback service directly.
extension PlayerService {
    func playPauseTapped() {
        if hasCurrentTrack || showsPlaybackLoading { AppHaptics.lightImpact() }
        togglePlayPause()
    }

    func previousTapped() {
        if previous() { AppHaptics.lightImpact() }
    }

    func nextTapped() {
        if next() { AppHaptics.lightImpact() }
    }

    func fmTrashTapped() {
        if isFMMode && hasCurrentTrack { AppHaptics.lightImpact() }
        fmTrash()
    }

    func repeatTapped() {
        guard !isFMMode else { return }
        cycleRepeatMode()
        AppHaptics.selection()
    }
}

/// One transport row for iPhone, in either orientation.
struct PlayerTransportControls: View {
    @EnvironmentObject private var player: PlayerService
    let width: CGFloat
    var height: CGFloat = 64
    /// The split player lets glyphs grow with its cover.
    var maxGlyphScale: CGFloat = 1

    private var glyphScale: CGFloat { min(maxGlyphScale, width / 280) }

    var body: some View {
        HStack(spacing: 0) {
            PlayerTransportButton(
                icon: player.isFMMode ? "trash" : "shuffle",
                label: player.isFMMode ? "不喜欢" : "随机播放",
                size: 17 * glyphScale, width: width / 5, height: height,
                active: !player.isFMMode && player.shuffleEnabled
            ) {
                if player.isFMMode {
                    player.fmTrashTapped()
                } else {
                    player.toggleShuffle()
                    AppHaptics.selection()
                }
            }
            PlayerTransportButton(icon: "backward.fill", label: "上一首", size: 28 * glyphScale,
                                  width: width / 5, height: height, disabled: player.isFMMode, action: player.previousTapped)
            PlayerPlayPauseButton(isPlaying: player.isPlaying, isLoading: player.showsPlaybackLoading,
                                  size: 40 * glyphScale, width: width / 5, height: height,
                                  action: player.playPauseTapped)
                .accessibilityIdentifier("playPauseButton")
            PlayerTransportButton(icon: "forward.fill", label: "下一首", size: 28 * glyphScale,
                                  width: width / 5, height: height, action: player.nextTapped)
            PlayerTransportButton(icon: player.repeatMode == .one ? "repeat.1" : "repeat",
                                  label: "循环模式", size: 17 * glyphScale, width: width / 5, height: height,
                                  active: player.repeatMode != .off, disabled: player.isFMMode,
                                  action: player.repeatTapped)
        }
    }
}

enum PlayerControlAppearance {
    static let tint: Color = .white
    static let barTint: Color = .primary
}

/// Shared transport appearance for full and docked playback controls.
struct PlayerTransportButton: View {
    let icon: String
    let label: String
    var size: CGFloat = 28
    let width: CGFloat
    var tint: Color = PlayerControlAppearance.tint
    var height: CGFloat = 64
    var active = false
    var disabled = false
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .modifier(PlayerSymbolTransition(symbol: icon))
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: width, height: height)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(tint.opacity(active ? 0.14 : 0))
                        .frame(width: min(width, size + 16), height: min(height, size + 12))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerTransportButtonStyle(diameter: min(width, height, size + 16), tint: tint))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: active)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(Text(label))
        .accessibilityValue(active ? "已开启" : "")
    }
}

struct PlayerPlayPauseButton: View {
    let isPlaying: Bool
    let isLoading: Bool
    var size: CGFloat = 40
    let width: CGFloat
    var tint: Color = PlayerControlAppearance.tint
    var height: CGFloat = 64
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                ProgressView()
                    .tint(tint)
                    .opacity(isLoading ? 1 : 0)
                    .scaleEffect(isLoading ? 1 : 0.6)
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: size, weight: .semibold))
                    .modifier(PlayerSymbolTransition(symbol: isPlaying ? "pause.fill" : "play.fill"))
                    .opacity(isLoading ? 0 : 1)
            }
            .animation(reduceMotion ? nil : AppAnimation.standard, value: isLoading)
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .foregroundStyle(tint)
        }
        .buttonStyle(PlayerTransportButtonStyle(diameter: min(width, height, size + 16), tint: tint))
        .accessibilityLabel(isLoading ? "正在加载" : (isPlaying ? "暂停" : "播放"))
    }
}
#endif
