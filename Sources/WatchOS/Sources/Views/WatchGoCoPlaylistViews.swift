import GoCoMusicKit
import SwiftUI

// MARK: - Playlists Carried From the iPhone

struct WatchGoCoPlaylistSummaryRow: View {
    let playlist: WatchPlaylistManifest
    let status: WatchPlaylistStatus?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                WatchTheme.secondarySurface
                Image(systemName: "music.note.list")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(WatchTheme.accent)
            }
            .frame(width: 38, height: 38)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .opacity : .numericText())
            }
            Spacer(minLength: 2)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: subtitle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(playlist.name)，\(subtitle)")
    }

    private var subtitle: String {
        guard let status, status.version == playlist.version else { return "正在核对已下载歌曲…" }
        let count = "已同步 \(status.readyCount)/\(status.memberCount) 首"
        return playlist.isTruncated ? count + " · 部分曲目" : count
    }
}

/// A playlist in the exact order the iPhone arranged. Members whose audio
/// has not arrived yet stay visible at their position, greyed out; "播放全部"
/// starts from the first playable member and continues in that order.
struct WatchGoCoPlaylistDetailView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var router: WatchNavigationRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let playlistID: Int

    @State private var hapticTrigger = 0
    @State private var startError: String?

    private var manifest: WatchPlaylistManifest? {
        offlineManager.playlists.first { $0.playlistID == playlistID }
    }

    private var status: WatchPlaylistStatus? {
        guard let manifest, let status = offlineManager.playlistStatusesByID[playlistID],
              status.version == manifest.version else { return nil }
        return status
    }

    private var readyCount: Int { status?.readyCount ?? 0 }

    var body: some View {
        List {
            Section {
                VStack(spacing: 6) {
                    ZStack {
                        WatchTheme.secondarySurface
                        Image(systemName: "music.note.list")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(WatchTheme.accent)
                    }
                    .frame(width: 60, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    VStack(spacing: 2) {
                        Text(manifest?.name ?? "播放列表")
                            .font(.system(size: 15, weight: .bold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        Text(status.map { "已同步 \($0.readyCount)/\($0.memberCount) 首" } ?? "正在核对已下载歌曲…")
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .opacity : .numericText())
                    }

                    if readyCount > 0 {
                        HStack(spacing: 8) {
                            Button {
                                play()
                            } label: {
                                Label("播放", systemImage: "play.fill")
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .accessibilityLabel("按顺序播放已存的 \(readyCount) 首歌曲")

                            Button {
                                play(shuffled: true)
                            } label: {
                                Label("随机", systemImage: "shuffle")
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .accessibilityLabel("随机播放已存的歌曲")
                        }
                        .padding(.top, 2)
                        .transition(.opacity)
                    }

                    if let status, readyCount < status.memberCount {
                        Text("还有 \(status.memberCount - readyCount) 首待传输，可在 iPhone 上查看进度")
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                            .multilineTextAlignment(.center)
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .opacity : .numericText())
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: readyCount)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: status)
            }

            if let startError {
                Text(startError)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            }

            Section("歌曲") {
                if let manifest, !manifest.members.isEmpty {
                    let missing = Set(status?.missingTrackIDs ?? [])
                    let stored = Dictionary(offlineManager.items.map { ($0.id, $0.track) }, uniquingKeysWith: { first, _ in first })
                    ForEach(manifest.members, id: \.position) { member in
                        memberRow(member, track: status != nil && !missing.contains(member.trackID) ? stored[member.trackID] : nil)
                    }
                } else {
                    Text(manifest == nil ? "此播放列表已移除" : "此播放列表无歌曲")
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.secondaryText)
                        .transition(.opacity)
                }
            }

        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: startError)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: manifest?.members.count)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: status)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: offlineManager.items.map(\.id))
        .watchLibraryBackground()
        .navigationTitle(manifest?.name ?? "播放列表")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
    }

    @ViewBuilder
    private func memberRow(_ member: WatchPlaylistMember, track: Track?) -> some View {
        if let track {
            Button {
                play(startingAt: member.position)
            } label: {
                WatchTrackRowView(
                    track: track,
                    isCurrent: coordinator.route == .local && coordinator.currentTrack?.id == track.id,
                    showsProvider: true,
                    isOffline: true
                )
            }
            .buttonStyle(.plain)
            .transition(.opacity)
            .watchTrackOfflineActions(
                track: track,
                playlistID: playlistID,
                isOffline: true,
                onDownload: {},
                onRemove: { Task { await offlineManager.removeTrack(trackID: track.id) } }
            )
        } else {
            // Not stored yet: the row keeps its position so the order the
            // user arranged is visible, and it cannot start playback.
            HStack(spacing: 9) {
                ZStack {
                    WatchTheme.secondarySurface.opacity(0.6)
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(WatchTheme.secondaryText)
                }
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(member.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(WatchTheme.secondaryText)
                        .lineLimit(2)
                    if !member.artistNames.isEmpty {
                        Text(member.artistNames)
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 2)
                Text(status == nil ? "核对中" : "未就绪")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(member.title)，\(member.artistNames)，\(status == nil ? "核对中" : "离线音频尚未就绪")")
            .transition(.opacity)
        }
    }

    private func play(startingAt position: Int? = nil, shuffled: Bool = false) {
        hapticTrigger += 1
        startError = nil
        // The displayed row can change while the user taps. Validate the same
        // manifest revision and member before changing the playback route.
        guard let manifest else { return }
        Task {
            if await coordinator.playOfflinePlaylist(
                playlistID: playlistID,
                version: manifest.version,
                startingAt: position,
                shuffled: shuffled
            ) {
                router.openNowPlaying(subPage: .controls)
            } else {
                startError = "歌曲状态已更新，请重新选择"
            }
        }
    }
}
