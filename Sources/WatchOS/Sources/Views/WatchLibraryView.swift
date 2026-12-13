import ComusicMusicKit
import SwiftUI

struct WatchLibraryRootView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var catalog: WatchMusicCatalogService
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var accountStore: WatchAccountStore
    @EnvironmentObject private var companionClient: WatchCompanionClient
    @EnvironmentObject private var router: WatchNavigationRouter

    @State private var library: WatchLibraryPlaylists = .empty
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var refreshNonce = 0
    @State private var boundaryHapticTrigger = 0

    private var accountSignature: String {
        accountStore.accounts.map { "\($0.provider.rawValue):\($0.userID)" }.sorted().joined(separator: ",")
    }

    var body: some View {
        NavigationStack(path: $router.libraryPath) {
            List {
                Section {
                    NavigationLink(value: WatchLibraryDestination.home) {
                        libraryCategoryRow(title: "现在就听", systemImage: "play.square.stack.fill")
                    }

                    NavigationLink(value: WatchLibraryDestination.search) {
                        libraryCategoryRow(title: "搜索", systemImage: "magnifyingglass")
                    }
                    .accessibilityLabel("搜索")
                    .accessibilityHint("支持听写与输入，聚合搜索多平台歌曲")

                    NavigationLink(value: WatchLibraryDestination.playlists) {
                        libraryCategoryRow(
                            title: "播放列表",
                            systemImage: "music.note.list",
                            badge: library.allPlaylists.isEmpty ? nil : "\(library.allPlaylists.count)"
                        )
                    }

                    if !offlineManager.playlists.isEmpty {
                        NavigationLink(value: WatchLibraryDestination.goCoPlaylists) {
                            libraryCategoryRow(
                                title: "手表歌单",
                                systemImage: "music.note.list",
                                badge: "\(offlineManager.playlists.count)"
                            )
                        }
                        .accessibilityLabel("手表歌单，共 \(offlineManager.playlists.count) 个")
                    }

                    NavigationLink(value: WatchLibraryDestination.offlineManager) {
                        libraryCategoryRow(
                            title: "已下载",
                            systemImage: "arrow.down.circle.fill",
                            badge: "\(offlineManager.items.count) 首"
                        )
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("已下载音乐，共 \(offlineManager.items.count) 首，已用 \(WatchFormatters.byteCount(offlineManager.usedBytes))")

                    NavigationLink(value: WatchLibraryDestination.accounts) {
                        libraryCategoryRow(
                            title: "账号与同步",
                            systemImage: "person.crop.circle",
                            badge: "\(accountStore.signedInProviders.count)/5"
                        )
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("账号与同步，已登录 \(accountStore.signedInProviders.count) 个平台，iPhone \(companionClient.isReachable ? "已连接" : "未连接")")
                }
                .listRowBackground(WatchTheme.listRowSurface)

                if let warning = catalog.lastWarning {
                    Text(warning)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                }

                recentOrPinnedPlaylistsSection
            }
            .watchLibraryBackground()
            .navigationTitle("资料库")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    WatchNowPlayingToolbarButton()
                }
            }
            .navigationDestination(for: WatchLibraryDestination.self) { destination in
                switch destination {
                case .home:
                    WatchDiscoverView()
                case .playlists:
                    WatchPlaylistsDirectoryView(
                        library: library,
                        isLoading: isLoading,
                        errorMessage: errorMessage,
                        onRetry: { refreshNonce += 1 }
                    )
                case .search:
                    WatchAggregatedSearchView()
                case .offlineManager:
                    WatchOfflineManagementView()
                case .accounts:
                    WatchAccountsSyncView()
                case .playlist(let playlist):
                    WatchPlaylistDetailView(playlist: playlist)
                case .playlistByID(let playlistID):
                    WatchPlaylistByIDDetailView(playlistID: playlistID)
                case .goCoPlaylist(let playlistID):
                    WatchGoCoPlaylistDetailView(playlistID: playlistID)
                case .goCoPlaylists:
                    WatchGoCoPlaylistsDirectoryView()
                }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: boundaryHapticTrigger)
            .task(id: "\(accountSignature)|\(catalog.pinnedPlaylistIDs.count)|\(refreshNonce)") {
                await loadPlaylists()
            }
        }
    }

    private func libraryCategoryRow(title: String, systemImage: String, badge: String? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(WatchTheme.accent)
                .frame(width: 27, height: 27)
                .background(WatchTheme.accent.opacity(0.13), in: .rect(cornerRadius: 8))
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(WatchTheme.primaryText)
            Spacer(minLength: 4)
            if let badge {
                Text(badge)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
        }
    }

    @ViewBuilder
    private var recentOrPinnedPlaylistsSection: some View {
        if isLoading && library.isEmpty {
            Section("最近添加") {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("正在载入歌单")
            }
        } else if let errorMessage, library.isEmpty {
            Section("歌单") {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
                if accountStore.accounts.isEmpty {
                    NavigationLink(value: WatchLibraryDestination.accounts) {
                        Label("前往账号与同步", systemImage: "person.crop.circle")
                    }
                } else {
                    Button("重试") {
                        refreshNonce += 1
                    }
                }
            }
        } else if !library.isEmpty {
            let previewPlaylists = Array(library.allPlaylists.prefix(8))
            Section("最近添加的歌单") {
                ForEach(Array(previewPlaylists.enumerated()), id: \.element.id) { index, playlist in
                    NavigationLink(value: WatchLibraryDestination.playlist(playlist)) {
                        WatchPlaylistSummaryRow(
                            playlist: playlist,
                            isPinned: catalog.isPinned(playlistID: playlist.id)
                        )
                    }
                    .onAppear {
                        if index == previewPlaylists.count - 1 {
                            boundaryHapticTrigger += 1
                        }
                    }
                }
            }
        }
    }

    private func loadPlaylists() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let loaded = try await catalog.fetchPinnedAndLibraryPlaylists()
            guard !Task.isCancelled else { return }
            library = loaded
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Playlists Directory View ("播放列表")

struct WatchPlaylistsDirectoryView: View {
    @EnvironmentObject private var catalog: WatchMusicCatalogService
    @EnvironmentObject private var accountStore: WatchAccountStore

    let library: WatchLibraryPlaylists
    let isLoading: Bool
    let errorMessage: String?
    let onRetry: () -> Void

    var body: some View {
        List {
            if isLoading && library.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
            } else if let errorMessage, library.isEmpty {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
                if accountStore.accounts.isEmpty {
                    NavigationLink(value: WatchLibraryDestination.accounts) {
                        Label("前往账号与同步", systemImage: "person.crop.circle")
                    }
                } else {
                    Button("重试", action: onRetry)
                }
            } else if library.isEmpty {
                Text("暂无播放列表")
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
            } else {
                if !library.pinnedPlaylists.isEmpty {
                    playlistSection("置顶歌单", playlists: library.pinnedPlaylists)
                }
                if !library.likedPlaylists.isEmpty {
                    playlistSection("喜爱的音乐", playlists: library.likedPlaylists)
                }
                if !library.createdPlaylists.isEmpty {
                    playlistSection("创建的歌单", playlists: library.createdPlaylists)
                }
                if !library.subscribedPlaylists.isEmpty {
                    playlistSection("收藏的歌单", playlists: library.subscribedPlaylists)
                }
            }
        }
        .watchLibraryBackground()
        .navigationTitle("播放列表")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
    }

    private func playlistSection(_ title: String, playlists: [WatchProviderPlaylist]) -> some View {
        Section(title) {
            ForEach(playlists) { playlist in
                NavigationLink(value: WatchLibraryDestination.playlist(playlist)) {
                    WatchPlaylistSummaryRow(
                        playlist: playlist,
                        isPinned: catalog.isPinned(playlistID: playlist.id)
                    )
                }
            }
        }
    }
}

// MARK: - Playlist Row

struct WatchPlaylistSummaryRow: View {
    let playlist: WatchProviderPlaylist
    let isPinned: Bool

    var body: some View {
        HStack(spacing: 9) {
            if playlist.isLikedSongsList {
                ZStack {
                    WatchTheme.favoritesArtwork
                    Image(systemName: "heart.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(WatchTheme.primaryText)
                }
                .frame(width: 38, height: 38)
                .clipShape(.rect(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            } else {
                WatchArtworkView(urlString: playlist.coverURL, size: 38)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text("\(playlist.provider.name) · \(playlist.trackCount) 首")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 2)

            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(WatchTheme.accent)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(playlist.name)，\(playlist.provider.name)，共 \(playlist.trackCount) 首\(isPinned ? "，已置顶" : "")")
        .accessibilityHint("轻点查看歌单详情")
    }
}

// MARK: - Playlist Detail

struct WatchPlaylistDetailView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var catalog: WatchMusicCatalogService
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var router: WatchNavigationRouter
    @ObservedObject private var downloader = WatchOfflineDownloadCoordinator.shared

    let playlist: WatchProviderPlaylist

    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var refreshNonce = 0
    @State private var hapticTrigger = 0
    @State private var boundaryHapticTrigger = 0

    private var offlineCountInPlaylist: Int {
        tracks.filter { offlineManager.isOffline($0) }.count
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    if playlist.isLikedSongsList {
                        ZStack {
                            WatchTheme.favoritesArtwork
                            Image(systemName: "heart.fill")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(WatchTheme.primaryText)
                        }
                        .frame(width: 68, height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        WatchArtworkView(urlString: playlist.coverURL, size: 68, cornerRadiusRatio: 0.16)
                    }

                    VStack(spacing: 2) {
                        Text(playlist.name)
                            .font(.system(size: 15, weight: .bold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)

                        Text("\(playlist.provider.name) · \(tracks.isEmpty ? playlist.trackCount : tracks.count) 首")
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                    }

                    if !tracks.isEmpty {
                        HStack(spacing: 8) {
                            Button {
                                hapticTrigger += 1
                                coordinator.setShuffle(false)
                                coordinator.play(tracks, startingAt: 0, source: .playlist(playlist.id))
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
                            .accessibilityLabel("播放全部 \(tracks.count) 首歌曲")

                            Button {
                                hapticTrigger += 1
                                let randomIndex = Int.random(in: 0..<tracks.count)
                                coordinator.setShuffle(true)
                                coordinator.play(tracks, startingAt: randomIndex, source: .playlist(playlist.id))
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
                            .accessibilityLabel("随机播放歌单")
                        }
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
            }

            if !tracks.isEmpty {
                Section {
                    Button {
                        hapticTrigger += 1
                        Task { await downloader.downloadPlaylist(tracks, playlistID: playlist.id) }
                    } label: {
                        HStack {
                            Label("下载到手表", systemImage: "arrow.down.circle.fill")
                                .foregroundStyle(WatchTheme.accent)
                            Spacer()
                            if let batch = downloader.activePlaylistDownloads[playlist.id] {
                                Text("\(batch.completed)/\(batch.total)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(WatchTheme.secondaryText)
                            } else if offlineCountInPlaylist > 0 {
                                Text("已存 \(offlineCountInPlaylist)")
                                    .font(.caption2)
                                    .foregroundStyle(WatchTheme.secondaryText)
                            }
                        }
                    }
                    .disabled(downloader.activePlaylistDownloads[playlist.id] != nil)
                    .accessibilityLabel("下载歌单到手表")

                    Button {
                        hapticTrigger += 1
                        catalog.togglePinned(playlistID: playlist.id)
                    } label: {
                        let pinned = catalog.isPinned(playlistID: playlist.id)
                        Label(pinned ? "取消置顶" : "置顶到主页", systemImage: pinned ? "pin.slash" : "pin")
                    }
                }

                if let status = downloader.lastStatusMessage {
                    Text(status)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                }
            }

            Section("歌曲") {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("正在载入歌曲")
                } else if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.secondaryText)
                    Button("重试") { refreshNonce += 1 }
                } else if tracks.isEmpty {
                    Text("歌单里还没有歌曲")
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.secondaryText)
                } else {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        Button {
                            hapticTrigger += 1
                            coordinator.play(tracks, startingAt: index, source: .playlist(playlist.id))
                            router.openNowPlaying(subPage: .controls)
                        } label: {
                            WatchTrackRowView(
                                track: track,
                                isCurrent: coordinator.currentTrack?.id == track.id,
                                showsProvider: false,
                                isOffline: offlineManager.isOffline(track),
                                downloadProgress: offlineManager.activeDownloads[track.id]
                            )
                        }
                        .watchTrackOfflineActions(
                            track: track,
                            playlistID: playlist.id,
                            isOffline: offlineManager.isOffline(track),
                            onDownload: { Task { await downloader.downloadTrack(track, playlistID: playlist.id) } },
                            onRemove: { Task { await offlineManager.removeTrack(trackID: track.id) } }
                        )
                        .onAppear {
                            if index == 0 || index == tracks.count - 1 {
                                boundaryHapticTrigger += 1
                            }
                        }
                    }
                }
            }
        }
        .watchLibraryBackground()
        .navigationTitle(playlist.name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
        .sensoryFeedback(.impact(weight: .light), trigger: boundaryHapticTrigger)
        .task(id: refreshNonce) {
            isLoading = true
            errorMessage = nil
            defer { isLoading = false }
            do {
                let loaded = try await catalog.fetchPlaylistTracks(playlist)
                guard !Task.isCancelled else { return }
                tracks = loaded
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Deep-Link Playlist By ID Detail View

struct WatchPlaylistByIDDetailView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var catalog: WatchMusicCatalogService
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var router: WatchNavigationRouter
    @ObservedObject private var downloader = WatchOfflineDownloadCoordinator.shared

    let playlistID: Int

    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        List {
            if !tracks.isEmpty {
                Section {
                    HStack(spacing: 8) {
                        Button {
                            coordinator.setShuffle(false)
                            coordinator.play(tracks, startingAt: 0, source: .playlist(playlistID))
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

                        Button {
                            let randomIndex = Int.random(in: 0..<tracks.count)
                            coordinator.setShuffle(true)
                            coordinator.play(tracks, startingAt: randomIndex, source: .playlist(playlistID))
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
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)

                    Button {
                        Task { await downloader.downloadPlaylist(tracks, playlistID: playlistID) }
                    } label: {
                        Label("下载到手表", systemImage: "arrow.down.circle.fill")
                            .foregroundStyle(WatchTheme.accent)
                    }
                }
            }

            if isLoading {
                ProgressView().frame(maxWidth: .infinity)
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
            } else {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    Button {
                        coordinator.play(tracks, startingAt: index, source: .playlist(playlistID))
                        router.openNowPlaying(subPage: .controls)
                    } label: {
                        WatchTrackRowView(
                            track: track,
                            isCurrent: coordinator.currentTrack?.id == track.id,
                            showsProvider: true,
                            isOffline: offlineManager.isOffline(track),
                            downloadProgress: offlineManager.activeDownloads[track.id]
                        )
                    }
                    .watchTrackOfflineActions(
                        track: track,
                        playlistID: playlistID,
                        isOffline: offlineManager.isOffline(track),
                        onDownload: { Task { await downloader.downloadTrack(track, playlistID: playlistID) } },
                        onRemove: { Task { await offlineManager.removeTrack(trackID: track.id) } }
                    )
                }
            }
        }
        .watchLibraryBackground()
        .navigationTitle("歌单")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .task(id: playlistID) {
            isLoading = true
            errorMessage = nil
            defer { isLoading = false }
            do {
                tracks = try await catalog.fetchPlaylistTracks(playlistID: playlistID)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
