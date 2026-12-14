import GoCoMusicKit
import SwiftUI
import UIKit

struct WatchDiscoverView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var catalog: WatchMusicCatalogService
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var accountStore: WatchAccountStore
    @EnvironmentObject private var router: WatchNavigationRouter
    @ObservedObject private var downloader = WatchOfflineDownloadCoordinator.shared

    @State private var pinnedPlaylists: [WatchProviderPlaylist] = []
    @State private var recentRecords: [RecentSongPlayRecord] = []
    @State private var isLoadingContent = false
    @State private var busyQuickAction: QuickActionKind?
    @State private var quickActionError: String?
    @State private var hapticTrigger = 0
    @State private var showTrackActions = false
    /// The three pages of the app's front screen, owned by the root view:
    /// Home, Library and Settings.
    enum HomePage: Int, Hashable, CaseIterable {
        case home
        case library
        case settings
    }

    private enum QuickActionKind: Equatable {
        case fm
        case daily
    }

    private let twoColumnGrid = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    private var accountSignature: String {
        accountStore.accounts.map { "\($0.provider.rawValue):\($0.userID)" }.sorted().joined(separator: ",")
    }

    var body: some View {
        List {
            if let track = coordinator.currentTrack {
                nowPlayingCard(track)
            } else if let checkpoint = coordinator.restorableCheckpoint {
                checkpointCard(checkpoint)
            }

            if !pinnedPlaylists.isEmpty {
                pinnedPlaylistsSection
            }

            shortcutGridSection

            recentHistorySection
        }
        .watchLibraryBackground()
        .navigationTitle("主页")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
        .task(id: "\(accountSignature)|\(catalog.pinnedPlaylistIDs.count)") {
            await reloadDiscoverContent()
        }
    }

    // MARK: - Now Playing Card

    /// The Apple Music home card: the cover, title and artist over a blurred
    /// wash of the artwork itself, with the `…` button that opens the track's
    /// actions and the download state in the corner.
    private func nowPlayingCard(_ track: Track) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Button {
                        router.openNowPlaying(subPage: .controls)
                    } label: {
                        WatchArtworkView(
                            urlString: track.album.picUrl,
                            cgImage: coordinator.artworkImage,
                            size: 46,
                            cornerRadiusRatio: 0.12
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开正在播放")

                    Spacer(minLength: 6)

                    Button {
                        showTrackActions = true
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 24, height: 24)
                            .background(.white, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("更多选项")
                }

                Spacer(minLength: 10)

                Button {
                    router.openNowPlaying(subPage: .controls)
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.name)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(track.artistNames)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                HStack {
                    Spacer()
                    offlineBadge(track)
                }
            }
            .padding(10)
            .frame(height: 132)
            // The backdrop ignores the safe area; clipping it to the card is
            // what keeps it from stretching the row past its height.
            .background {
                WatchArtworkBackdrop(urlString: track.album.picUrl, cgImage: coordinator.artworkImage)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 6, trailing: 0))
            .listRowBackground(Color.clear)
            .environment(\.colorScheme, .dark)
            .confirmationDialog(track.name, isPresented: $showTrackActions, titleVisibility: .visible) {
                Button("待播清单") {
                    router.openNowPlaying(subPage: .queueOutput)
                }
                Button("实时歌词") {
                    router.openNowPlaying(subPage: .lyrics)
                }
                if !track.isGoCoLocal {
                    Button(coordinator.isFavorite ? "取消喜爱" : "喜爱") {
                        coordinator.toggleFavorite()
                    }
                }
                if offlineManager.isOffline(track) {
                    Button("移除下载项", role: .destructive) {
                        Task { await offlineManager.removeTrack(trackID: track.id) }
                    }
                } else if !track.isGoCoLocal {
                    Button("下载到手表") {
                        Task { await downloader.downloadTrack(track) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func offlineBadge(_ track: Track) -> some View {
        if let progress = offlineManager.activeDownloads[track.id] {
            ProgressView(value: progress)
                .progressViewStyle(.circular)
                .tint(.white)
                .frame(width: 16, height: 16)
                .accessibilityLabel("正在下载 \(Int(progress * 100))%")
        } else if offlineManager.isOffline(track) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.75))
                .accessibilityLabel("已下载")
        }
    }

    // MARK: - Cloud Checkpoint

    @State private var checkpointArtworkImage: CGImage?

    private func checkpointCard(_ checkpoint: WatchPlaybackCheckpoint) -> some View {
        Section {
            Button {
                hapticTrigger += 1
                coordinator.applyRestoredCheckpoint(checkpoint, autoplay: true)
                router.openNowPlaying(subPage: .controls)
            } label: {
                HStack(spacing: 9) {
                    WatchArtworkView(
                        urlString: checkpoint.currentTrack.album.picUrl,
                        cgImage: checkpointArtworkImage,
                        size: 38
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(checkpoint.currentTrack.name)
                            .font(.headline)
                            .lineLimit(1)
                        Text("\(checkpoint.sourceDeviceName) · \(WatchFormatters.timestamp(checkpoint.progress))")
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                            .lineLimit(1)
                    }
                }
            }
            .task(id: checkpoint.currentTrack.id) {
                if let url = await offlineManager.artworkFileURL(trackID: checkpoint.currentTrack.id) {
                    checkpointArtworkImage = UIImage(contentsOfFile: url.path)?.cgImage
                } else {
                    checkpointArtworkImage = nil
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("继续播放 \(checkpoint.currentTrack.name)，来自 \(checkpoint.sourceDeviceName)")
            .accessibilityHint("轻点从上次进度恢复播放")
        } header: {
            Label("继续播放", systemImage: "clock.arrow.circlepath")
        }
    }

    // MARK: - Shortcut Grid

    /// One grid of shortcuts, in two groups that read at a glance: what the
    /// watch can start by itself, and where the library lives.
    private var shortcutGridSection: some View {
        Section {
            LazyVGrid(columns: twoColumnGrid, spacing: 8) {
                shortcutCard(
                    title: "每日推荐",
                    subtitle: "为你精选",
                    systemImage: "sparkles",
                    colors: WatchTheme.dailyCard,
                    isLoading: busyQuickAction == .daily,
                    accessibilityHint: "轻点播放聚合每日推荐"
                ) {
                    runQuickAction(.daily) {
                        await coordinator.playDailyRecommendations()
                        finishQuickAction()
                    }
                }

                shortcutCard(
                    title: "私人漫游",
                    subtitle: "电台",
                    systemImage: "dot.radiowaves.left.and.right",
                    colors: WatchTheme.radioCard,
                    isLoading: busyQuickAction == .fm,
                    accessibilityHint: "轻点开始播放私人漫游电台"
                ) {
                    runQuickAction(.fm) {
                        await coordinator.playPersonalFM()
                        finishQuickAction()
                    }
                }

                NavigationLink(value: WatchLibraryDestination.offlineManager) {
                    shortcutCardLabel(
                        title: "已下载",
                        subtitle: offlineManager.items.isEmpty ? "管理离线歌曲" : "\(offlineManager.items.count) 首",
                        systemImage: "arrow.down.circle.fill",
                        colors: WatchTheme.offlineCard
                    )
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("已下载，\(offlineManager.items.isEmpty ? "暂无离线歌曲" : "\(offlineManager.items.count) 首")")

                NavigationLink(value: WatchLibraryDestination.search(nil)) {
                    shortcutCardLabel(
                        title: "搜索",
                        subtitle: "在线音乐",
                        systemImage: "magnifyingglass",
                        colors: WatchTheme.searchCard
                    )
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("搜索在线音乐")
                .accessibilityHint("支持听写与输入，聚合搜索多平台歌曲")
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)

            if let quickActionError {
                Text(quickActionError)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
        } header: {
            Label("快捷入口", systemImage: "square.grid.2x2")
        }
    }

    private func shortcutCard(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        systemImage: String,
        colors: [Color],
        isLoading: Bool,
        accessibilityHint: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            shortcutCardLabel(
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                colors: colors,
                isLoading: isLoading
            )
        }
        .buttonStyle(.plain)
        .disabled(busyQuickAction != nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)，\(subtitle)")
        .accessibilityHint(accessibilityHint)
    }

    /// A square, gradient-filled tile with the icon top-trailing and the
    /// title bottom-leading, the Apple Music shortcut layout on watchOS.
    private func shortcutCardLabel(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        systemImage: String,
        colors: [Color],
        isLoading: Bool = false
    ) -> some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)

            VStack {
                HStack {
                    Spacer()
                    if isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: systemImage)
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
                Spacer()
            }
            .padding(8)

            LinearGradient(
                colors: [.clear, .black.opacity(0.38)],
                startPoint: .center,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 7)
        }
        .aspectRatio(1.05, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: WatchTheme.cardCornerRadius, style: .continuous))
    }

    private func finishQuickAction() {
        if coordinator.currentTrack != nil {
            router.openNowPlaying(subPage: .controls)
        } else {
            quickActionError = coordinator.errorMessage
        }
    }

    // MARK: - Pinned Playlists

    private var pinnedPlaylistsSection: some View {
        Section {
            LazyVGrid(columns: twoColumnGrid, spacing: 10) {
                ForEach(pinnedPlaylists) { playlist in
                    NavigationLink(value: WatchLibraryDestination.playlist(playlist)) {
                        VStack(alignment: .leading, spacing: 4) {
                            GeometryReader { geo in
                                if playlist.isLikedSongsList {
                                    ZStack {
                                        WatchTheme.favoritesArtwork
                                        Image(systemName: "heart.fill")
                                            .font(.system(size: geo.size.width * 0.36, weight: .semibold))
                                            .foregroundStyle(.white)
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                } else {
                                    WatchArtworkView(
                                        urlString: playlist.coverURL,
                                        size: geo.size.width,
                                        cornerRadiusRatio: 0.14
                                    )
                                }
                            }
                            .aspectRatio(1, contentMode: .fit)

                            Text(playlist.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(WatchTheme.primaryText)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("歌单 \(playlist.name)，\(playlist.provider.name)，共 \(playlist.trackCount) 首")
                    .accessibilityHint("轻点查看歌单详情")
                }
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
        } header: {
            Label("置顶与常听", systemImage: "pin.fill")
        }
    }

    // MARK: - Recent History

    private var recentHistorySection: some View {
        Section {
            if isLoadingContent && recentRecords.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("正在载入最近播放")
            } else if recentRecords.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(accountStore.accounts.isEmpty ? "请先在 iPhone 同步音乐账号" : "暂无最近播放记录")
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.secondaryText)
                }
                if accountStore.accounts.isEmpty {
                    NavigationLink(value: WatchLibraryDestination.accounts) {
                        WatchLibraryRow(title: "账号与同步", systemImage: "person.crop.circle")
                    }
                }
            } else {
                let tracks = recentRecords.map(\.song)
                ForEach(Array(recentRecords.enumerated()), id: \.element.id) { index, record in
                    let track = record.song
                    Button {
                        hapticTrigger += 1
                        coordinator.play(tracks, startingAt: index, source: .none)
                        router.openNowPlaying(subPage: .controls)
                    } label: {
                        WatchTrackRowView(
                            track: track,
                            isCurrent: coordinator.currentTrack?.id == track.id,
                            showsProvider: accountStore.signedInProviders.count > 1,
                            isOffline: offlineManager.isOffline(track),
                            downloadProgress: offlineManager.activeDownloads[track.id]
                        )
                    }
                    .watchTrackOfflineActions(
                        track: track,
                        isOffline: offlineManager.isOffline(track),
                        onDownload: { Task { await downloader.downloadTrack(track) } },
                        onRemove: { Task { await offlineManager.removeTrack(trackID: track.id) } }
                    )
                }
            }
        } header: {
            Label("最近播放", systemImage: "clock")
        }
    }

    // MARK: - Actions & Loading

    private func runQuickAction(_ kind: QuickActionKind, operation: @escaping () async -> Void) {
        hapticTrigger += 1
        quickActionError = nil
        busyQuickAction = kind
        Task {
            defer { busyQuickAction = nil }
            await operation()
        }
    }

    private func reloadDiscoverContent() async {
        isLoadingContent = true
        defer { isLoadingContent = false }

        async let historyTask = catalog.fetchRecentHistory(limit: 20)
        async let playlistsTask = try? catalog.fetchPinnedAndLibraryPlaylists()

        let (history, library) = await (historyTask, playlistsTask)
        guard !Task.isCancelled else { return }

        recentRecords = history
        if let library {
            if !library.pinnedPlaylists.isEmpty {
                pinnedPlaylists = Array(library.pinnedPlaylists.prefix(4))
            } else {
                pinnedPlaylists = Array(library.likedPlaylists.prefix(2))
            }
        } else {
            pinnedPlaylists = []
        }
    }
}
