import ComusicMusicKit
import SwiftUI

// MARK: - Playlists Carried From the iPhone

/// Lists every playlist the iPhone has sent, in the order it was arranged,
/// whether or not its audio has arrived yet. A playlist is readable as soon
/// as its manifest lands; playing starts with whatever is stored.
struct WatchGoCoPlaylistsDirectoryView: View {
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var router: WatchNavigationRouter

    @State private var hapticTrigger = 0

    var body: some View {
        List {
            if offlineManager.playlists.isEmpty {
                Text("iPhone 还没有传来歌单。在 iPhone 上把歌单传到手表后会出现在这里。")
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
            }

            ForEach(Array(offlineManager.playlists.enumerated()), id: \.element.id) { index, playlist in
                NavigationLink(value: WatchLibraryDestination.goCoPlaylist(playlist.playlistID)) {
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
                                .foregroundStyle(WatchTheme.primaryText)
                                .lineLimit(2)
                            Text(playlistSubtitle(playlist))
                                .font(.caption2)
                                .foregroundStyle(WatchTheme.secondaryText)
                                .lineLimit(1)
                        }
                    }
                }
                .simultaneousGesture(TapGesture().onEnded { hapticTrigger += 1 })
                .onAppear {
                    if index == offlineManager.playlists.count - 1 {
                        hapticTrigger += 1
                    }
                }
            }
        }
        .watchLibraryBackground()
        .navigationTitle("手表歌单")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
    }

    private func playlistSubtitle(_ playlist: WatchPlaylistManifest) -> String {
        let stored = offlineManager.items.filter { item in
            playlist.members.contains { $0.trackID == item.id }
        }.count
        var text = "已存 \(stored)/\(playlist.members.count) 首"
        if playlist.isTruncated {
            text += " · 已截取"
        }
        return text
    }
}

/// A playlist in the exact order the iPhone arranged. Members whose audio
/// has not arrived yet stay visible at their position, greyed out; "播放全部"
/// starts from the first playable member and continues in that order.
struct WatchGoCoPlaylistDetailView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var router: WatchNavigationRouter
    let playlistID: Int

    @State private var manifest: WatchPlaylistManifest?
    @State private var readiness: [WatchPlaylistMemberReadiness] = []
    @State private var isLoading = true
    @State private var hapticTrigger = 0

    private var readyMembers: [WatchPlaylistMemberReadiness] {
        readiness.filter(\.isReady)
    }

    private var readyCount: Int { readyMembers.count }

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
                        Text(manifest?.name ?? "歌单")
                            .font(.system(size: 15, weight: .bold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        Text("已存 \(readyCount)/\(readiness.count) 首")
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                    }

                    if let manifest, !readyMembers.isEmpty {
                        HStack(spacing: 8) {
                            Button {
                                hapticTrigger += 1
                                coordinator.setShuffle(false)
                                coordinator.playOfflinePlaylist(playlistID: manifest.playlistID)
                                router.openNowPlaying(subPage: .controls)
                            } label: {
                                Label("播放", systemImage: "play.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(WatchTheme.accentInk)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(WatchTheme.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("按顺序播放已存的 \(readyCount) 首歌曲")

                            Button {
                                hapticTrigger += 1
                                let tracks = readyTracks(in: manifest)
                                guard !tracks.isEmpty else { return }
                                coordinator.setShuffle(true)
                                coordinator.play(tracks, startingAt: Int.random(in: 0..<tracks.count),
                                                 source: .playlist(manifest.playlistID))
                                router.openNowPlaying(subPage: .controls)
                            } label: {
                                Label("随机", systemImage: "shuffle")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(WatchTheme.accent)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(WatchTheme.secondarySurface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("随机播放已存的歌曲")
                        }
                        .padding(.top, 2)
                    }

                    if let manifest, readyCount < readiness.count, !readyMembers.isEmpty {
                        Text("其余 \(readiness.count - readyCount) 首仍在 iPhone 上，可继续下载")
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section("歌曲") {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("正在载入歌单")
                } else if readiness.isEmpty {
                    Text("歌单里还没有歌曲")
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.secondaryText)
                } else {
                    ForEach(readiness, id: \.member.trackID) { entry in
                        memberRow(entry)
                    }
                }
            }

        }
        .watchLibraryBackground()
        .navigationTitle(manifest?.name ?? "歌单")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
        .task(id: playlistID) {
            await reload()
        }
        .onReceive(offlineManager.$items) { _ in
            Task { await reload() }
        }
    }

    @ViewBuilder
    private func memberRow(_ entry: WatchPlaylistMemberReadiness) -> some View {
        if entry.isReady, let track = storedTrack(for: entry.member.trackID) {
            Button {
                hapticTrigger += 1
                playStarting(at: entry.member.trackID)
            } label: {
                WatchTrackRowView(
                    track: track,
                    isCurrent: coordinator.currentTrack?.id == track.id,
                    isOffline: true
                )
            }
            .buttonStyle(.plain)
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
                    Text(entry.member.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(WatchTheme.secondaryText)
                        .lineLimit(2)
                    if !entry.member.artistNames.isEmpty {
                        Text(entry.member.artistNames)
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 2)
                Text("未传")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(entry.member.title)，\(entry.member.artistNames)，尚未传到手表")
        }
    }

    private func storedTrack(for trackID: Int) -> Track? {
        offlineManager.items.first { $0.id == trackID }?.track
    }

    private func readyTracks(in manifest: WatchPlaylistManifest) -> [Track] {
        readiness.filter(\.isReady).compactMap { storedTrack(for: $0.member.trackID) }
    }

    private func playStarting(at trackID: Int) {
        let ready = readiness.filter(\.isReady)
        guard let index = ready.firstIndex(where: { $0.member.trackID == trackID }) else { return }
        // `playOfflinePlaylist` skips not-yet-stored members in the same
        // order, so the ready index is the queue index.
        coordinator.playOfflinePlaylist(playlistID: playlistID, startingAt: index)
        router.openNowPlaying(subPage: .controls)
    }

    private func reload() async {
        let loadedManifest = await offlineManager.playlist(id: playlistID)
        let loadedReadiness = await offlineManager.playlistReadiness(playlistID: playlistID) ?? []
        guard !Task.isCancelled else { return }
        manifest = loadedManifest
        readiness = loadedReadiness
        isLoading = false
    }
}
