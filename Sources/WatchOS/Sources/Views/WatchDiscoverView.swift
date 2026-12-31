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
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var pinnedPlaylists: [WatchProviderPlaylist] = []
    @State private var totalPlaylistCount = 0
    @State private var recentRecords: [RecentSongPlayRecord] = []
    @State private var isLoadingContent = false
    @State private var busyQuickAction: QuickActionKind?
    @State private var quickActionError: String?
    @State private var hapticTrigger = 0
    @State private var showTrackActions = false
    @State private var checkpointArtworkImage: CGImage?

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

    private var accountSignature: String {
        accountStore.accounts.map { "\($0.provider.rawValue):\($0.userID)" }.sorted().joined(separator: ",")
    }

    private var combinedPlaylistCount: Int {
        totalPlaylistCount + offlineManager.playlists.count
    }

    var body: some View {
        List {
            if let track = coordinator.currentTrack {
                nowPlayingRow(track)
                    .transition(.opacity)
            } else if let checkpoint = coordinator.restorableCheckpoint {
                checkpointRow(checkpoint)
                    .transition(.opacity)
            }

            quickEntriesSection

            if !pinnedPlaylists.isEmpty {
                pinnedPlaylistsSection
                    .transition(.opacity)
            }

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
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: coordinator.currentTrack != nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: coordinator.restorableCheckpoint?.currentTrack.id)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: recentRecords.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isLoadingContent)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: pinnedPlaylists.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: accountStore.accounts.isEmpty)
        .task(id: "\(accountSignature)|\(catalog.pinnedPlaylistIDs.count)") {
            await reloadDiscoverContent()
        }
    }

    // MARK: - Now Playing / Checkpoint

    private func nowPlayingRow(_ track: Track) -> some View {
        Section {
            Button {
                router.openNowPlaying(subPage: .controls)
            } label: {
                HStack(spacing: 9) {
                    WatchArtworkView(
                        urlString: track.album.picUrl,
                        cgImage: coordinator.artworkImage,
                        size: 40
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.name)
                            .font(.headline)
                            .foregroundStyle(WatchTheme.primaryText)
                            .lineLimit(1)

                        Text("\(coordinator.isPlaying ? "正在播放" : "已暂停")\(track.artistNames.isEmpty ? "" : " · \(track.artistNames)")")
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if let progress = offlineManager.activeDownloads[track.id] {
                        ProgressView(value: progress)
                            .progressViewStyle(.circular)
                            .frame(width: 16, height: 16)
                            .animation(reduceMotion ? nil : .linear(duration: 0.2), value: progress)
                            .transition(.opacity)
                    } else {
                        let isWaveformAnimating = coordinator.isPlaying
                            && !isLuminanceReduced
                            && scenePhase == .active
                            && !reduceMotion
                            && !router.isShowingNowPlaying
                        Image(systemName: "waveform")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(WatchTheme.accent)
                            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: isWaveformAnimating)
                            .symbolEffectsRemoved(reduceMotion || isLuminanceReduced)
                    }
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button {
                    showTrackActions = true
                } label: {
                    Label("更多", systemImage: "ellipsis")
                }
            }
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
                    Button("下载至 Apple Watch") {
                        Task { await downloader.downloadTrack(track) }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(coordinator.isPlaying ? "正在播放" : "已暂停") \(track.name)\(track.artistNames.isEmpty ? "" : "，\(track.artistNames)")")
            .accessibilityHint("打开正在播放，向左轻扫查看更多选项")
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.isPlaying)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track.id)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: offlineManager.activeDownloads[track.id] != nil)
    }

    private func checkpointRow(_ checkpoint: WatchPlaybackCheckpoint) -> some View {
        Section("继续播放") {
            Button {
                hapticTrigger += 1
                coordinator.applyRestoredCheckpoint(checkpoint, autoplay: true)
                router.openNowPlaying(subPage: .controls)
            } label: {
                HStack(spacing: 9) {
                    WatchArtworkView(
                        urlString: checkpoint.currentTrack.album.picUrl,
                        cgImage: checkpointArtworkImage,
                        size: 40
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
            .accessibilityHint("从上次进度继续播放")
        }
    }

    // MARK: - Quick Entries

    private var quickEntriesSection: some View {
        Section {
            Button {
                runQuickAction(.daily) {
                    let started = await coordinator.playDailyRecommendations()
                    finishQuickAction(didStart: started)
                }
            } label: {
                WatchHomeListRow(
                    title: "每日推荐",
                    subtitle: "为你精选",
                    systemImage: "sparkles",
                    tint: .indigo,
                    isLoading: busyQuickAction == .daily
                )
            }
            .disabled(busyQuickAction != nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("每日推荐，为你精选")
            .accessibilityHint("播放每日推荐")

            Button {
                runQuickAction(.fm) {
                    let started = await coordinator.playPersonalFM()
                    finishQuickAction(didStart: started)
                }
            } label: {
                WatchHomeListRow(
                    title: "私人漫游",
                    subtitle: "随心电台",
                    systemImage: "dot.radiowaves.left.and.right",
                    tint: .teal,
                    isLoading: busyQuickAction == .fm
                )
            }
            .disabled(busyQuickAction != nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("私人漫游，随心电台")
            .accessibilityHint("播放私人漫游")

            NavigationLink(value: WatchLibraryDestination.search(nil)) {
                WatchHomeListRow(
                    title: "搜索",
                    subtitle: "在线音乐",
                    systemImage: "magnifyingglass",
                    tint: .orange
                )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("搜索在线音乐")
            .accessibilityHint("支持听写与输入，聚合搜索多平台歌曲")

            NavigationLink(value: WatchLibraryDestination.playlists) {
                WatchHomeListRow(
                    title: "播放列表",
                    subtitle: "全部播放列表",
                    systemImage: "music.note.list",
                    tint: .pink,
                    detail: combinedPlaylistCount > 0 ? "\(combinedPlaylistCount)" : nil
                )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("播放列表\(combinedPlaylistCount > 0 ? "，共 \(combinedPlaylistCount) 个" : "")")
            .accessibilityHint("浏览全部播放列表")

            NavigationLink(value: WatchLibraryDestination.offlineManager) {
                WatchHomeListRow(
                    title: "已下载",
                    subtitle: "离线歌曲",
                    systemImage: "arrow.down.circle.fill",
                    tint: .green,
                    detail: "\(offlineManager.items.count) 首"
                )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("已下载，\(offlineManager.items.isEmpty ? "无歌曲" : "\(offlineManager.items.count) 首")")
            .accessibilityHint("管理已下载歌曲")

            if let quickActionError {
                Text(quickActionError)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: quickActionError)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: combinedPlaylistCount)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: offlineManager.items.count)
    }

    private func finishQuickAction(didStart: Bool) {
        if didStart {
            router.openNowPlaying(subPage: .controls)
        } else {
            quickActionError = coordinator.errorMessage
        }
    }

    // MARK: - Pinned Playlists

    private var pinnedPlaylistsSection: some View {
        Section("置顶与常听") {
            ForEach(pinnedPlaylists) { playlist in
                NavigationLink(value: WatchLibraryDestination.playlist(playlist)) {
                    WatchPlaylistSummaryRow(
                        playlist: playlist,
                        isPinned: catalog.pinnedPlaylistIDs.contains(playlist.id)
                    )
                }
            }
        }
    }

    // MARK: - Recent History

    private var recentHistorySection: some View {
        Section("最近播放") {
            if isLoadingContent && recentRecords.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
                    .accessibilityLabel("正在载入最近播放")
            } else if recentRecords.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(accountStore.accounts.isEmpty ? "请先在 iPhone 上同步音乐账户" : "无最近播放记录")
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.secondaryText)
                }
                .transition(.opacity)
                if accountStore.accounts.isEmpty {
                    NavigationLink(value: WatchLibraryDestination.accounts) {
                        WatchLibraryRow(title: "账户", systemImage: "person.crop.circle")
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
        }
    }

    // MARK: - Actions & Loading

    private func runQuickAction(_ kind: QuickActionKind, operation: @escaping () async -> Void) {
        hapticTrigger += 1
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            quickActionError = nil
            busyQuickAction = kind
        }
        Task {
            defer {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    busyQuickAction = nil
                }
            }
            await operation()
        }
    }

    private func reloadDiscoverContent() async {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            isLoadingContent = true
        }
        defer {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                isLoadingContent = false
            }
        }

        async let historyTask = catalog.fetchRecentHistory(limit: 20)
        async let playlistsTask = try? catalog.fetchPinnedAndLibraryPlaylists()

        let (history, library) = await (historyTask, playlistsTask)
        guard !Task.isCancelled else { return }

        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            recentRecords = history
            if let library {
                totalPlaylistCount = library.allPlaylists.count
                if !library.pinnedPlaylists.isEmpty {
                    pinnedPlaylists = Array(library.pinnedPlaylists.prefix(4))
                } else {
                    pinnedPlaylists = Array(library.likedPlaylists.prefix(2))
                }
            } else {
                totalPlaylistCount = 0
                pinnedPlaylists = []
            }
        }
    }
}
