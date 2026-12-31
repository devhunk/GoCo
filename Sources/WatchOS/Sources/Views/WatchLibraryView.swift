import GoCoMusicKit
import SwiftUI

/// The watch app's front screen: three pages the user swipes between — Home,
/// Library and Settings. Opening the app lands here directly.
struct WatchLibraryRootView: View {
    @EnvironmentObject private var router: WatchNavigationRouter

    var body: some View {
        NavigationStack(path: $router.libraryPath) {
            TabView(selection: $router.frontPage) {
                WatchDiscoverView()
                    .tag(WatchDiscoverView.HomePage.home)

                WatchLibraryView()
                    .tag(WatchDiscoverView.HomePage.library)

                WatchAppSettingsView()
                    .tag(WatchDiscoverView.HomePage.settings)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .watchLibraryBackground()
            .navigationDestination(for: WatchLibraryDestination.self) { destination in
                WatchLibraryDestinationView(destination: destination)
            }
        }
    }
}

private struct WatchLibraryDestinationView: View {
    let destination: WatchLibraryDestination

    var body: some View {
        switch destination {
        case .radio:
            WatchRadioView()
        case .library:
            WatchLibraryView()
        case .home:
            WatchDiscoverView()
        case .artists:
            WatchArtistsDirectoryView()
        case .albums:
            WatchAlbumsDirectoryView()
        case .artist(let id, let name):
            WatchArtistDetailView(artistID: id, artistName: name)
        case .album(let id, let name):
            WatchAlbumDetailView(albumID: id, albumName: name)
        case .playlists:
            WatchPlaylistsDirectoryView()
        case .search(let provider):
            WatchAggregatedSearchView(provider: provider)
        case .offlineManager:
            WatchOfflineManagementView()
        case .accounts:
            WatchAccountsSyncView()
        case .plugins:
            WatchPluginsManagementView()
        case .feedback:
            WatchFeedbackView()
        case .feedbackTicket(let issueNumber):
            WatchFeedbackTicketRouteView(issueNumber: issueNumber)
        case .about:
            WatchAboutView()
        case .playlist(let playlist):
            WatchPlaylistDetailView(playlist: playlist)
        case .playlistByID(let playlistID):
            WatchPlaylistByIDDetailView(playlistID: playlistID)
        case .goCoPlaylist(let playlistID):
            WatchGoCoPlaylistDetailView(playlistID: playlistID)
        }
    }
}

/// Apple Music's "资料库": Playlists / Artists / Albums, then Downloads and
/// Recently Added. Every row here is backed by real data: playlists and
/// downloads come from the watch's own state, artists and albums from the
/// signed-in platforms' collections.
struct WatchLibraryView: View {
    @EnvironmentObject private var catalog: WatchMusicCatalogService
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var accountStore: WatchAccountStore
    @EnvironmentObject private var router: WatchNavigationRouter

    @State private var library: WatchLibraryPlaylists = .empty
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var loadedAccountSignature: String?
    @State private var refreshNonce = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hapticTrigger = 0

    private var accountSignature: String {
        accountStore.accounts.map { "\($0.provider.rawValue):\($0.userID)" }.sorted().joined(separator: ",")
    }

    /// Offline songs in the order they reached the watch: what "最近添加"
    /// means on a device that only stores what was sent to it.
    private var recentlyAddedItems: [WatchOfflineItem] {
        offlineManager.items.sorted { $0.addedAt > $1.addedAt }
    }

    var body: some View {
        List {
            Section {
                NavigationLink(value: WatchLibraryDestination.search(nil)) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(WatchTheme.secondaryText)
                            .accessibilityHidden(true)
                        Text("搜索艺人、歌曲、歌词")
                            .foregroundStyle(WatchTheme.secondaryText)
                            .lineLimit(1)
                    }
                }
                .accessibilityLabel("搜索艺人、歌曲、歌词")
                .accessibilityHint("搜索多平台歌曲")
            }

            Section {
                NavigationLink(value: WatchLibraryDestination.playlists) {
                    WatchLibraryRow(
                        title: "播放列表",
                        systemImage: "music.note.list",
                        detail: playlistCount > 0 ? "\(playlistCount)" : nil
                    )
                }

                NavigationLink(value: WatchLibraryDestination.artists) {
                    WatchLibraryRow(title: "艺人", systemImage: "mic.fill")
                }

                NavigationLink(value: WatchLibraryDestination.albums) {
                    WatchLibraryRow(title: "专辑", systemImage: "square.stack")
                }
            }

            Section {
                NavigationLink(value: WatchLibraryDestination.offlineManager) {
                    WatchLibraryRow(
                        title: "已下载",
                        systemImage: "arrow.down.circle",
                        detail: "\(offlineManager.items.count) 首"
                    )
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("已下载，共 \(offlineManager.items.count) 首，已用 \(WatchFormatters.byteCount(offlineManager.usedBytes))")
            }

            if let warning = catalog.lastWarning {
                Text(warning)
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
            if let errorMessage, !library.isEmpty {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
            }

            recentlyAddedSection
        }
        .watchLibraryBackground()
        .navigationTitle("资料库")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: recentlyAddedItems.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: recentlyAddedItems.prefix(8).map(\.id))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: catalog.lastWarning)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: accountStore.accounts.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isLoading)
        .task(id: "\(accountSignature)|\(catalog.pinnedPlaylistIDs.count)|\(refreshNonce)") {
            await loadPlaylists()
        }
    }

    private var playlistCount: Int {
        library.allPlaylists.count + offlineManager.playlists.count
    }

    @ViewBuilder
    private var recentlyAddedSection: some View {
        if !recentlyAddedItems.isEmpty {
            Section("最近添加") {
                ForEach(Array(recentlyAddedItems.prefix(8))) { item in
                    Button {
                        hapticTrigger += 1
                        coordinator.playOfflineLibrary(
                            startingAt: offlineManager.items.firstIndex(where: { $0.id == item.id }) ?? 0
                        )
                        router.openNowPlaying(subPage: .controls)
                    } label: {
                        WatchTrackRowView(
                            track: item.track,
                            isCurrent: coordinator.currentTrack?.id == item.track.id,
                            showsProvider: accountStore.signedInProviders.count > 1,
                            isOffline: true
                        )
                    }
                    .accessibilityHint("播放")
                }
            }
        } else if isLoading {
            Section("最近添加") {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("正在载入资料库")
            }
        } else if let errorMessage, library.isEmpty, offlineManager.playlists.isEmpty {
            Section("资料库") {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
                if accountStore.accounts.isEmpty {
                    NavigationLink(value: WatchLibraryDestination.accounts) {
                        Label("前往账户", systemImage: "person.crop.circle")
                    }
                } else {
                    Button("重试") {
                        refreshNonce += 1
                    }
                }
            }
        }
    }

    private func loadPlaylists() async {
        let signature = accountSignature
        if loadedAccountSignature != signature {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                library = .empty
            }
            loadedAccountSignature = signature
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            isLoading = true
            errorMessage = nil
        }
        defer {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                isLoading = false
            }
        }

        do {
            let loaded = try await catalog.fetchPinnedAndLibraryPlaylists()
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                library = loaded
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// Apple Music's "广播": what the watch can start by itself from the signed-in
/// platforms. Each entry is a real feed, not a shortcut to another page.
struct WatchRadioView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var accountStore: WatchAccountStore
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var router: WatchNavigationRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var busyKind: FeedKind?
    @State private var errorMessage: String?
    @State private var hapticTrigger = 0

    private enum FeedKind: Equatable {
        case fm
        case daily
    }

    var body: some View {
        List {
            if accountStore.accounts.isEmpty {
                Section {
                    Text("请先在 iPhone 上同步音乐账户")
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.secondaryText)
                    NavigationLink(value: WatchLibraryDestination.accounts) {
                        WatchLibraryRow(title: "账户", systemImage: "person.crop.circle")
                    }
                }
            }

            Section {
                Button {
                    runFeed(.fm) {
                        await coordinator.playPersonalFM()
                    }
                } label: {
                    WatchHomeListRow(
                        title: "私人漫游",
                        subtitle: "随心电台",
                        systemImage: "dot.radiowaves.left.and.right",
                        tint: .teal,
                        isLoading: busyKind == .fm
                    )
                }
                .disabled(busyKind != nil)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("私人漫游，随心电台")
                .accessibilityHint("开始播放")

                Button {
                    runFeed(.daily) {
                        await coordinator.playDailyRecommendations()
                    }
                } label: {
                    WatchHomeListRow(
                        title: "每日推荐",
                        subtitle: "为你精选",
                        systemImage: "sparkles",
                        tint: .indigo,
                        isLoading: busyKind == .daily
                    )
                }
                .disabled(busyKind != nil)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("每日推荐，为你精选")
                .accessibilityHint("开始播放")

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                }
            } header: {
                Label("为你推荐", systemImage: "radio")
            }

            if !offlineManager.items.isEmpty {
                Section("离线") {
                    Button {
                        hapticTrigger += 1
                        coordinator.playOfflineLibrary()
                        router.openNowPlaying(subPage: .controls)
                    } label: {
                        WatchLibraryRow(
                            title: "已下载",
                            systemImage: "arrow.down.circle.fill",
                            detail: "\(offlineManager.items.count) 首"
                        )
                    }
                }
            }
        }
        .watchLibraryBackground()
        .navigationTitle("广播")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: errorMessage)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: busyKind)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: accountStore.accounts.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: offlineManager.items.isEmpty)
    }

    private func runFeed(_ kind: FeedKind, action: @escaping () async -> Bool) {
        hapticTrigger += 1
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            errorMessage = nil
            busyKind = kind
        }
        Task {
            defer {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    busyKind = nil
                }
            }
            let started = await action()
            if started {
                router.openNowPlaying(subPage: .controls)
            } else {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    errorMessage = coordinator.errorMessage
                }
            }
        }
    }
}

/// Consistent label and status treatment across the launch and library lists.
struct WatchLibraryRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    var detail: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(WatchTheme.accent)
                    .accessibilityHidden(true)
            }
            .labelStyle(.titleAndIcon)

            if let detail {
                Spacer(minLength: 0)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .opacity : .numericText())
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: detail)
    }
}

// MARK: - Playlists Directory View ("播放列表")

/// "播放列表" grouped the way the user owns them: pinned first, then one
/// section per platform, and the playlists the iPhone arranged at the end.
struct WatchPlaylistsDirectoryView: View {
    @EnvironmentObject private var catalog: WatchMusicCatalogService
    @EnvironmentObject private var accountStore: WatchAccountStore
    @EnvironmentObject private var offlineManager: WatchOfflineManager

    @State private var library: WatchLibraryPlaylists = .empty
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var loadedAccountSignature: String?
    @State private var refreshNonce = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var accountSignature: String {
        accountStore.accounts.map { "\($0.provider.rawValue):\($0.userID)" }.sorted().joined(separator: ",")
    }

    /// Platforms in the user's own order, each with its lists as
    /// 「喜爱」→「创建」→「收藏」.
    private var providerGroups: [(provider: MusicProvider, playlists: [WatchProviderPlaylist])] {
        let pinnedIDs = Set(library.pinnedPlaylists.map(\.id))
        return accountStore.providerOrder.compactMap { provider in
            let playlists = library.allPlaylists
                .filter { $0.provider == provider && !pinnedIDs.contains($0.id) }
                .sorted { rank($0) < rank($1) }
            return playlists.isEmpty ? nil : (provider, playlists)
        }
    }

    private func rank(_ playlist: WatchProviderPlaylist) -> Int {
        if playlist.isLikedSongsList { return 0 }
        if playlist.isSubscribed { return 2 }
        return 1
    }

    var body: some View {
        List {
            if !library.pinnedPlaylists.isEmpty {
                Section("置顶") {
                    ForEach(library.pinnedPlaylists) { playlist in
                        playlistLink(playlist)
                    }
                }
            }

            ForEach(providerGroups, id: \.provider.id) { group in
                Section(group.provider.name) {
                    ForEach(group.playlists) { playlist in
                        playlistLink(playlist)
                    }
                }
            }

            if !offlineManager.playlists.isEmpty {
                Section("从 iPhone 同步") {
                    ForEach(offlineManager.playlists) { playlist in
                        NavigationLink(value: WatchLibraryDestination.goCoPlaylist(playlist.playlistID)) {
                            WatchGoCoPlaylistSummaryRow(
                                playlist: playlist,
                                status: offlineManager.playlistStatusesByID[playlist.playlistID]
                            )
                        }
                    }
                }
            }

            if isLoading && library.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("正在载入播放列表")
            } else if let errorMessage, library.isEmpty, offlineManager.playlists.isEmpty {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
                if accountStore.accounts.isEmpty {
                    NavigationLink(value: WatchLibraryDestination.accounts) {
                        Label("前往账户", systemImage: "person.crop.circle")
                    }
                } else {
                    Button("重试") { refreshNonce += 1 }
                }
            } else if library.isEmpty && offlineManager.playlists.isEmpty && !isLoading {
                Text("无播放列表")
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
            }

            if let warning = catalog.lastWarning {
                Text(warning)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
            if let errorMessage, !library.isEmpty {
                Text(errorMessage)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
        }
        .watchLibraryBackground()
        .navigationTitle("播放列表")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .task(id: "\(accountSignature)|\(catalog.pinnedPlaylistIDs.count)|\(refreshNonce)") {
            await loadPlaylists()
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isLoading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: library.pinnedPlaylists.map(\.id))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: library.allPlaylists.count)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: offlineManager.playlists.map(\.id))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: catalog.lastWarning)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: accountStore.accounts.isEmpty)
    }

    private func playlistLink(_ playlist: WatchProviderPlaylist) -> some View {
        NavigationLink(value: WatchLibraryDestination.playlist(playlist)) {
            WatchPlaylistSummaryRow(
                playlist: playlist,
                isPinned: catalog.isPinned(playlistID: playlist.id)
            )
        }
    }

    private func loadPlaylists() async {
        let signature = accountSignature
        if loadedAccountSignature != signature {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                library = .empty
            }
            loadedAccountSignature = signature
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            isLoading = true
            errorMessage = nil
        }
        defer {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                isLoading = false
            }
        }

        do {
            let loaded = try await catalog.fetchPinnedAndLibraryPlaylists()
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                library = loaded
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Playlist Row

struct WatchPlaylistSummaryRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                    .font(.headline)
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
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.6)))
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isPinned)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(playlist.name)，\(playlist.provider.name)，共 \(playlist.trackCount) 首\(isPinned ? "，已置顶" : "")")
        .accessibilityHint("查看播放列表详情")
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                            .font(.headline)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)

                        Text("\(playlist.provider.name) · \(tracks.isEmpty ? playlist.trackCount : tracks.count) 首")
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .opacity : .numericText())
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
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityLabel("播放全部 \(tracks.count) 首歌曲")

                            Button {
                                hapticTrigger += 1
                                let randomIndex = Int.random(in: 0..<tracks.count)
                                coordinator.setShuffle(true)
                                coordinator.play(tracks, startingAt: randomIndex, source: .playlist(playlist.id))
                                router.openNowPlaying(subPage: .controls)
                            } label: {
                                Label("随机", systemImage: "shuffle")
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("随机播放")
                        }
                        .padding(.top, 2)
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: tracks.isEmpty)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: tracks.count)
            }

            if !tracks.isEmpty {
                Section {
                    Button {
                        hapticTrigger += 1
                        Task { await downloader.downloadPlaylist(tracks, playlistID: playlist.id) }
                    } label: {
                        HStack {
                            Label("下载至 Apple Watch", systemImage: "arrow.down.circle.fill")
                                .foregroundStyle(WatchTheme.accent)
                            Spacer()
                            if let batch = downloader.activePlaylistDownloads[playlist.id] {
                                Text("\(batch.completed)/\(batch.total)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(WatchTheme.secondaryText)
                                    .contentTransition(reduceMotion ? .opacity : .numericText())
                            } else if offlineCountInPlaylist > 0 {
                                Text("已下载 \(offlineCountInPlaylist)")
                                    .font(.caption2)
                                    .foregroundStyle(WatchTheme.secondaryText)
                                    .contentTransition(reduceMotion ? .opacity : .numericText())
                            }
                        }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: downloader.activePlaylistDownloads[playlist.id]?.completed)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: offlineCountInPlaylist)
                    }
                    .disabled(downloader.activePlaylistDownloads[playlist.id] != nil)
                    .accessibilityLabel("下载播放列表至 Apple Watch")

                    Button {
                        hapticTrigger += 1
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            catalog.togglePinned(playlistID: playlist.id)
                        }
                    } label: {
                        let pinned = catalog.isPinned(playlistID: playlist.id)
                        Label(pinned ? "取消置顶" : "置顶到主页", systemImage: pinned ? "pin.slash" : "pin")
                    }
                }

                if let status = downloader.lastStatusMessage {
                    Text(status)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                        .transition(.opacity)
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
                    Text("此播放列表无歌曲")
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
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: downloader.lastStatusMessage)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isLoading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: errorMessage)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: tracks.isEmpty)
        .navigationTitle(playlist.name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
        .sensoryFeedback(.impact(weight: .light), trigger: boundaryHapticTrigger)
        .task(id: refreshNonce) {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                isLoading = true
                errorMessage = nil
            }
            defer {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    isLoading = false
                }
            }
            do {
                let loaded = try await catalog.fetchPlaylistTracks(playlist)
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    tracks = loaded
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    errorMessage = error.localizedDescription
                }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            let randomIndex = Int.random(in: 0..<tracks.count)
                            coordinator.setShuffle(true)
                            coordinator.play(tracks, startingAt: randomIndex, source: .playlist(playlistID))
                            router.openNowPlaying(subPage: .controls)
                        } label: {
                            Label("随机", systemImage: "shuffle")
                        }
                        .buttonStyle(.bordered)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)

                    Button {
                        Task { await downloader.downloadPlaylist(tracks, playlistID: playlistID) }
                    } label: {
                        Label("下载至 Apple Watch", systemImage: "arrow.down.circle.fill")
                            .foregroundStyle(WatchTheme.accent)
                    }
                }
                .transition(.opacity)
            }

            if isLoading {
                ProgressView().frame(maxWidth: .infinity).transition(.opacity)
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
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
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isLoading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: tracks.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: errorMessage)
        .watchLibraryBackground()
        .navigationTitle("播放列表")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .task(id: playlistID) {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                isLoading = true
                errorMessage = nil
            }
            defer {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    isLoading = false
                }
            }
            do {
                let loaded = try await catalog.fetchPlaylistTracks(playlistID: playlistID)
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    tracks = loaded
                }
            } catch {
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
