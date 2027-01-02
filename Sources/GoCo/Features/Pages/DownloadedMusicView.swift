#if os(iOS)
import GoCoMusicKit
import SwiftUI

/// A music-library page, sharing the liked songs panel on iPad.
/// Only explicitly retained downloads belong here; automatic caches stay private.
struct DownloadedMusicView: View {
    @State private var refreshGate = PanelRefreshGate()
    var collectionID: String?
    @ObservedObject private var downloads = DownloadManager.shared
    @ObservedObject private var sponsor = SponsorEntitlementManager.shared
    private let player = PlayerService.shared
    @Environment(\.openDestination) private var openDestination
    private var trackLayout = MusicLibraryTrackLayout()
    @State private var filter = ""
    @State private var sort: MusicLibrarySort = .original
    @State private var isSelecting = false
    @State private var selectedIDs: Set<Int> = []
    @State private var confirmRemoval = false
    @State private var pendingRemoval: Set<Int> = []
    @State private var isRemoving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(collectionID: String? = nil) {
        self.collectionID = collectionID
    }

    private var collection: DownloadCollection? { downloads.collections.first { $0.id == collectionID } }
    private var tracks: [Track] { downloads.downloadedSongs(in: collectionID) }
    private var pendingCount: Int { downloads.pendingJobs.count }

    private func hasLockedPluginTracks(in items: [Track]) -> Bool {
        !sponsor.canPlayDownloadedPluginTracks && items.contains { !$0.isGoCoLocal }
    }

    private func playTracks(_ items: [Track]) {
        if sponsor.canPlayDownloadedPluginTracks {
            player.play(tracks: items, source: .none)
            return
        }
        let localOnly = items.filter(\.isGoCoLocal)
        if localOnly.isEmpty && !items.isEmpty {
            sponsor.requestGateUI(.downloadedTrack)
        } else {
            player.play(tracks: localOnly, source: .none)
        }
    }

    var body: some View {
        let displayed = trackLayout.usesPanel ? sort.tracks(tracks, matching: filter) : tracks
        let visible = !downloads.isReady && downloads.errorMessage == nil ? [] : displayed
        TrackListScrollView(trackIDs: visible.map(\.id)) {
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                if !downloads.isReady && downloads.errorMessage == nil {
                    MusicLibraryHeaderSkeleton(showsSaveButton: false)
                } else if isSelecting {
                    selectionHeader(tracks: displayed)
                } else if trackLayout.usesPanel {
                    MusicLibraryHeader(title: collection?.name ?? String(localized: "已下载"),
                                       icon: "arrow.down.circle.fill", tracks: tracks,
                                       filter: $filter, sort: $sort, selectDownloads: {
                                           withAnimation(reduceMotion ? nil : AppAnimation.standard) {
                                               selectedIDs = []
                                               isSelecting = true
                                           }
                                       }, downloadTaskCount: pendingCount, openDownloadTasks: {
                                           openDestination(.downloadTasks)
                                       }) {
                        playTracks(displayed)
                    }
                } else { header(tracks: displayed) }

                if hasLockedPluginTracks(in: displayed) {
                    SponsorLockedCard(
                        reason: .downloadedTrack,
                        compact: true
                    )
                    .padding(.horizontal, Theme.Layout.contentInset)
                    .transition(.opacity)
                }

                if !downloads.isReady, downloads.errorMessage == nil {
                    MusicLibraryLoadingView()
                        .transition(.opacity)
                } else if let error = downloads.errorMessage, displayed.isEmpty {
                    EmptyStateView(icon: "exclamationmark.triangle", title: "无法读取下载", subtitle: LocalizedStringKey(error))
                        .frame(minHeight: 300)
                        .transition(.opacity)
                } else if displayed.isEmpty {
                    EmptyStateView(icon: "arrow.down.circle", title: "尚无已下载的歌曲")
                        .frame(minHeight: 300)
                        .transition(.opacity)
                }
            }
        } rows: { layout in
            TrackListView(tracks: visible, style: trackLayout.usesPanel ? .likedMusic : .full,
                          showsLikeButton: !trackLayout.usesPanel, showsAlbumSubtitle: trackLayout.usesPanel,
                          columns: trackLayout.columns, source: .none, selection: isSelecting ? $selectedIDs : nil,
                          layout: layout)
                .disabled(isRemoving)
                .musicLibraryTrackPanel(trackLayout.usesPanel)
        } footer: {
            PlayerClearanceSpacer()
        }
        .loadingCrossfade(!downloads.isReady && downloads.errorMessage == nil)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: isSelecting)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sponsor.canPlayDownloadedPluginTracks)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: displayed.isEmpty)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: downloads.errorMessage != nil)
        .animation(reduceMotion ? nil : AppAnimation.quick, value: isRemoving)
        .phoneCoverFlow(title: collection?.name ?? String(localized: "已下载"), tracks: displayed, isLoading: !downloads.isReady && downloads.errorMessage == nil,
                        cover: nil, source: .none, context: nil)
        // NavigationStack keeps its previous page behind this destination.
        // Give the music page a surface so transparent scroll content cannot
        // show the previous list through a saved-collection page.
        .musicLibraryArtworkBackground(tracks.first?.album.picUrl)
        .musicLibraryNavigationTitle(collection?.name ?? String(localized: "已下载"), enabled: trackLayout.usesPanel)
        #if os(iOS)
        .navigationBarTitleDisplayMode(trackLayout.usesPanel || collectionID != nil ? .inline : .large)
        #endif
        .panelRefresh(key: "downloads") { force in
            await downloads.start()
            guard let ticket = refreshGate.begin(key: "downloads", lifetime: 60, force: force) else { return }
            await downloads.refreshLibrary()
            refreshGate.finish(ticket, success: true)
        }
        .toolbar {
            if !trackLayout.usesPanel || isSelecting {
                ToolbarItem(placement: .primaryAction) {
                    Button(isSelecting ? String(localized: "完成") : String(localized: "选择")) {
                        withAnimation(reduceMotion ? nil : AppAnimation.standard) {
                            selectedIDs = []
                            isSelecting.toggle()
                        }
                        AppHaptics.selection()
                    }
                    .disabled(isRemoving || (!isSelecting && displayed.isEmpty))
                    .accessibilityIdentifier("select-downloads")
                }
            }
        }
        .onChange(of: displayed.map(\.id)) { ids in
            selectedIDs.formIntersection(ids)
            if ids.isEmpty {
                withAnimation(reduceMotion ? nil : AppAnimation.standard) { isSelecting = false }
            }
        }
        .alert("要移除所选的 \(pendingRemoval.count) 首已下载歌曲吗？", isPresented: $confirmRemoval) {
            Button("移除下载", role: .destructive) { removeSelection() }
            Button("取消", role: .cancel) {}
        } message: { Text("歌曲仍会保留在播放列表中。") }
    }

    private func selectionHeader(tracks: [Track]) -> some View {
        HStack(spacing: Theme.Spacing.control) {
            Text("已选择 \(selectedIDs.count) 首")
                .font(Theme.Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : AppAnimation.quick, value: selectedIDs.count)
            Spacer(minLength: 8)
            let ids = Set(tracks.map(\.id))
            let allSelected = !ids.isEmpty && ids.isSubset(of: selectedIDs)
            Button(allSelected ? String(localized: "取消全选") : String(localized: "全选")) {
                let updated = allSelected ? Set<Int>() : ids
                guard updated != selectedIDs else { return }
                selectedIDs = updated
                AppHaptics.selection()
            }
            .keyboardShortcut("a", modifiers: .command)
            .accessibilityIdentifier("select-all-downloads")
            Button("移除下载", role: .destructive) {
                pendingRemoval = selectedIDs.intersection(ids)
                confirmRemoval = true
            }
            .disabled(selectedIDs.isEmpty)
            .accessibilityIdentifier("remove-selected-downloads")
        }
        .font(Theme.Typography.body.weight(.medium))
        .buttonStyle(.borderless)
        .disabled(isRemoving)
        .padding(.horizontal, Theme.Layout.contentInset)
        .pageHeaderTopPadding(Theme.Spacing.control)
    }

    private func removeSelection() {
        let ids = pendingRemoval
        guard !ids.isEmpty else { return }
        AppHaptics.lightImpact()
        isRemoving = true
        Task {
            defer { isRemoving = false }
            let succeeded = await downloads.deleteLocalAudio(trackIDs: ids)
            await MainActor.run { AppHaptics.notification(succeeded ? .success : .error) }
            selectedIDs.subtract(ids)
            pendingRemoval = []
            if !succeeded { ToastCenter.shared.show(String(localized: "部分已下载歌曲未能移除，请重试")) }
        }
    }

    private func header(tracks: [Track]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Spacing.small) {
                songCount(tracks: tracks)
                Spacer(minLength: 12)
                actionRow(tracks: tracks)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.control) {
                songCount(tracks: tracks)
                ViewThatFits(in: .horizontal) {
                    actionRow(tracks: tracks)
                    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                        downloadQueueButton
                        playAllButton(tracks: tracks)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Theme.Layout.contentInset)
        .pageHeaderTopPadding(Theme.Spacing.control)
    }

    private func songCount(tracks: [Track]) -> some View {
        Text("已下载 \(tracks.count) 首")
            .font(Theme.Typography.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText())
            .animation(reduceMotion ? nil : AppAnimation.quick, value: tracks.count)
    }

    private func actionRow(tracks: [Track]) -> some View {
        HStack(spacing: Theme.Spacing.small) {
            if pendingCount > 0 {
                downloadQueueButton
                    .transition(.opacity)
            }
            playAllButton(tracks: tracks)
        }
        .fixedSize(horizontal: true, vertical: false)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: pendingCount > 0)
    }

    private var downloadQueueButton: some View {
        DownloadTasksButton(count: pendingCount, compact: true) { openDestination(.downloadTasks) }
    }

    private func playAllButton(tracks: [Track]) -> some View {
        Button {
            playTracks(tracks)
        } label: {
            Label("播放全部", systemImage: "play.fill")
                .font(Theme.Typography.body.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.white)
                .padding(.horizontal, Theme.Spacing.component)
                .padding(.vertical, Theme.Spacing.small)
                .background(Theme.accentGradient, in: Capsule())
        }
        .buttonStyle(.pressable)
        .disabled(tracks.isEmpty)
    }
}

/// Secondary download controls follow the music pages' spacing and row styling.
struct DownloadTasksView: View {
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var confirmCancelAll = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var displayedJobs: [DownloadJob] {
        let jobs = downloads.pendingJobs
        return jobs.filter { $0.status.isWorking } + jobs.filter { !$0.status.isWorking }
    }

    var body: some View {
        ScenePreservingScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.component) {
                HStack(spacing: Theme.Spacing.small) {
                    Text("\(downloads.pendingJobs.count) 个任务")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : AppAnimation.quick, value: downloads.pendingJobs.count)
                    Spacer()
                    taskButton("全部暂停", icon: "pause.fill", enabled: downloads.pendingJobs.contains { [.queued, .resolving, .downloading, .waitingNetwork].contains($0.status) }) {
                        AppHaptics.lightImpact()
                        Task { await downloads.pauseAll() }
                    }
                    taskButton("取消未完成", icon: "xmark", enabled: !downloads.pendingJobs.isEmpty) {
                        confirmCancelAll = true
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
                .pageHeaderTopPadding(Theme.Spacing.control)

                if downloads.pendingJobs.isEmpty {
                    EmptyStateView(icon: "arrow.down.circle", title: "无下载任务")
                        .frame(minHeight: 300)
                        .transition(.opacity)
                } else {
                    LazyVStack(spacing: Theme.Spacing.small) {
                        ForEach(displayedJobs) { job in
                            DownloadTaskRow(job: job, manager: downloads, progress: downloads.progress)
                                .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, Theme.Layout.trackListInset)
                    .transition(.opacity)
                }
                PlayerClearanceSpacer()
            }
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: downloads.pendingJobs.isEmpty)
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: displayedJobs.map(\.id))
        }
        .navigationTitle("下载任务")
        .task { await downloads.start() }
        .alert("要取消未完成的下载吗？", isPresented: $confirmCancelAll) {
            Button("取消下载", role: .destructive) {
                AppHaptics.lightImpact()
                Task { await downloads.cancelAll() }
            }
            Button("保留任务", role: .cancel) {}
        } message: { Text("已完成的下载会保留。") }
    }

    private func taskButton(_ title: LocalizedStringKey, icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(Theme.Typography.body.weight(.medium))
                .padding(.horizontal, Theme.Spacing.component).padding(.vertical, Theme.Spacing.small)
                .background(.primary.opacity(0.06), in: Capsule())
        }
        .buttonStyle(.pressable)
        .disabled(!enabled)
        .animation(reduceMotion ? nil : AppAnimation.quick, value: enabled)
    }
}

private struct DownloadTaskRow: View {
    let job: DownloadJob
    @ObservedObject var manager: DownloadManager
    @ObservedObject var progress: DownloadProgress
    @State private var isHovering = false
    @ScaledMetric(relativeTo: .body) private var artworkSize: CGFloat = 42
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var waitsForWiFi: Bool {
        job.status == .waitingNetwork && manager.network.connected && !manager.network.permits(job)
    }

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.control) {
            CachedAsyncImage(url: job.track.album.picUrl?.resizedImageURL(160), animated: false)
                .frame(width: artworkSize, height: artworkSize)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                HStack(spacing: Theme.Spacing.small) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.micro) {
                        Text(job.track.name).font(Theme.Typography.body.weight(.medium)).lineLimit(1)
                        Text(job.track.artistNames).font(Theme.Typography.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if [.queued, .resolving, .downloading].contains(job.status) {
                        control("pause.fill", title: "暂停下载") {
                            AppHaptics.lightImpact()
                            Task { await manager.pause(job.id) }
                        }
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
                    }
                    control("xmark", title: "取消下载") {
                        AppHaptics.lightImpact()
                        Task { await manager.cancel(job.id) }
                    }
                }
                let value = progress.values[job.id]
                let received = value?.received ?? job.receivedBytes
                let expected = value?.expected ?? job.expectedBytes
                if [.downloading, .waitingNetwork, .paused].contains(job.status), expected > 0 {
                    ProgressView(value: min(1.0, Double(received) / Double(max(1, expected))))
                        .tint(Theme.accent).controlSize(.small)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: received)
                        .transition(.opacity)
                }
                HStack {
                    Text(job.errorMessage ?? (waitsForWiFi ? String(localized: "等待 Wi-Fi") : job.status.label))
                        .contentTransition(reduceMotion ? .identity : .opacity)
                        .animation(reduceMotion ? nil : AppAnimation.quick, value: waitsForWiFi)
                    Spacer(minLength: 8)
                    if expected > 0 {
                        Text("\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: expected, countStyle: .file))")
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: received)
                    }
                }.font(Theme.Typography.caption).foregroundStyle(.secondary)
            }
        }
        .padding(Theme.Spacing.control)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
            .fill(isHovering ? Color.primary.opacity(0.06) : .clear))
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : AppAnimation.quick) { isHovering = hovering }
        }
        .animation(reduceMotion ? AppAnimation.quick : .easeInOut(duration: 0.2), value: job.status)
        .accessibilityElement(children: .contain)
    }

    private func control(_ icon: String, title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.callout.weight(.medium))
                #if os(macOS)
                .frame(width: 28, height: 28)
                #else
                .frame(width: 44, height: 44)
                #endif
        }
        .buttonStyle(.pressable)
        .foregroundStyle(.secondary)
        .accessibilityLabel(title)
    }
}

struct TrackDownloadActions: View {
    let track: Track
    var showsIcons = false
    @ObservedObject private var downloads = DownloadManager.shared

    private var job: DownloadJob? { downloads.jobsByTrackID[track.id] }

    var body: some View {
        if track.platformSong?.kugouCloud == nil { downloadBody }
    }

    @ViewBuilder private var downloadBody: some View {
        if let job, job.status == .complete {
            Button(role: .destructive) { removeDownload(trackID: track.id) } label: {
                actionLabel("移除下载", systemImage: "trash")
            }
        } else if let job {
            if [.queued, .resolving, .downloading, .waitingNetwork].contains(job.status) {
                Button {
                    AppHaptics.lightImpact()
                    Task { await downloads.pause(job.id) }
                } label: { actionLabel("暂停下载", systemImage: "pause") }
            }
            Button(role: .destructive) {
                AppHaptics.lightImpact()
                Task { await downloads.cancel(job.id) }
            } label: {
                actionLabel("取消下载", systemImage: "xmark")
            }
        } else if downloads.downloadedTrackIDs.contains(track.id) {
            Button(role: .destructive) { removeDownload(trackID: track.id) } label: {
                actionLabel("移除下载", systemImage: "trash")
            }
        }
    }

    private func removeDownload(trackID: Int) {
        AppHaptics.lightImpact()
        Task {
            let succeeded = await downloads.deleteLocalAudio(trackIDs: [trackID])
            await MainActor.run { AppHaptics.notification(succeeded ? .success : .error) }
        }
    }

    @ViewBuilder
    private func actionLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        if showsIcons { Label(title, systemImage: systemImage) }
        else { Text(title) }
    }
}

struct DownloadCollectionButton: View {
    let tracks: [Track]
    let owner: String
    let name: String
    var enabled = true
    var compact = false
    var menuPresentation = false
    @ObservedObject private var downloads = DownloadManager.shared
    @ObservedObject private var progress = DownloadManager.shared.progress
    @EnvironmentObject private var settings: SettingsManager
    @State private var isSubmitting = false
    @State private var confirmRemoval = false
    @State private var pendingRemoval: Set<Int> = []
    @State private var isRemoving = false

    private var collectionJobs: [DownloadJob] { downloads.jobs.filter { $0.owners.contains(owner) } }
    private var downloadedIDs: Set<Int> {
        downloads.downloadedTrackIDs.intersection(tracks.map(\.id))
    }
    private var isComplete: Bool {
        !tracks.isEmpty && Set(tracks.map(\.id)).count == downloadedIDs.count
    }
    private var removalTitle: String {
        owner.hasPrefix("album:") ? String(localized: "要移除此专辑的所有下载内容吗？") : String(localized: "要移除此播放列表的所有下载内容吗？")
    }
    private var removalAction: String {
        owner.hasPrefix("album:") ? String(localized: "移除专辑下载") : String(localized: "移除播放列表下载")
    }
    private var isActive: Bool { collectionJobs.contains { $0.status.isInProgress } }
    private var canResume: Bool { collectionJobs.contains { $0.status.canResume && $0.status != .waitingNetwork } }
    private var fraction: Double? {
        let ids = Set(tracks.map(\.id))
        guard !ids.isEmpty else { return nil }
        let jobs = Dictionary(collectionJobs.map { ($0.track.id, $0) }, uniquingKeysWith: { first, _ in first })
        let saved = downloadedIDs
        let total = ids.reduce(0.0) { sum, id in
            sum + (jobs[id].flatMap { progress.fraction(for: $0) } ?? (saved.contains(id) ? 1 : 0))
        }
        return total > 0 ? total / Double(ids.count) : nil
    }
    private var title: String {
        if isActive || isSubmitting { return String(localized: "停止下载") }
        if !collectionJobs.isEmpty { return String(localized: "取消下载") }
        return removalAction
    }

    var body: some View {
        if !tracks.contains(where: { $0.platformSong?.kugouCloud != nil }),
           !downloadedIDs.isEmpty || isActive || !collectionJobs.isEmpty {
            downloadBody
        }
    }

    @ViewBuilder private var downloadBody: some View {
        Group {
            actionButton
            if menuPresentation { auxiliaryActions }
        }
    }

    private var actionButton: some View {
        Button(action: activate) {
            if menuPresentation {
                Label(title, systemImage: isActive || !collectionJobs.isEmpty ? "stop.circle" : "checkmark.circle")
            } else {
                DownloadButtonIcon(isActive: isActive || isSubmitting, isComplete: isComplete && !canResume && !isActive,
                                   progress: fraction, size: compact ? 21 : 19, symbolSize: compact ? 16 : 14,
                                   completedSymbol: "checkmark")
                    .foregroundStyle(Theme.accent)
                    .frame(width: compact ? 38 : 34, height: compact ? 38 : 34)
                    .background(.primary.opacity(0.06), in: Circle())
                    .contentShape(Circle())
            }
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(title)
        .accessibilityIdentifier("collection-download-\(owner)")
        .help(title)
        .disabled(isSubmitting || isRemoving)
        .alert(removalTitle, isPresented: $confirmRemoval) {
            Button("移除下载", role: .destructive) { removeDownloads() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("其他播放列表中的相同歌曲也会一并移除下载。")
        }
        .contextMenu {
            if !menuPresentation { auxiliaryActions }
        }
    }

    @ViewBuilder
    private var auxiliaryActions: some View {
        if collectionJobs.contains(where: { [.queued, .resolving, .downloading, .waitingNetwork].contains($0.status) }) {
            Button("暂停下载") {
                AppHaptics.lightImpact()
                Task { await downloads.pauseCollection(owner) }
            }
        }
        if !collectionJobs.isEmpty && !menuPresentation {
            Button("停止下载") {
                AppHaptics.lightImpact()
                Task { await downloads.cancelCollection(owner) }
            }
        }
        if !downloadedIDs.isEmpty && (!menuPresentation || !collectionJobs.isEmpty) {
            Button(removalAction, role: .destructive) { requestRemoval() }
        }
    }

    private func activate() {
        guard !isSubmitting, !isRemoving else { return }
        if !collectionJobs.isEmpty || isActive {
            AppHaptics.lightImpact()
            isSubmitting = true
            Task {
                defer { isSubmitting = false }
                await downloads.cancelCollection(owner)
            }
            return
        }
        if !downloadedIDs.isEmpty { requestRemoval() }
    }

    private func requestRemoval() {
        pendingRemoval = downloadedIDs
        guard !pendingRemoval.isEmpty else { return }
        confirmRemoval = true
    }

    private func removeDownloads() {
        let ids = pendingRemoval
        guard !ids.isEmpty, !isRemoving else { return }
        AppHaptics.lightImpact()
        isRemoving = true
        Task {
            defer { isRemoving = false }
            let succeeded = await downloads.deleteLocalAudio(trackIDs: ids)
            await MainActor.run { AppHaptics.notification(succeeded ? .success : .error) }
            pendingRemoval = []
            if !succeeded { ToastCenter.shared.show(String(localized: "部分已下载歌曲未能移除，请重试")) }
        }
    }
}
#endif
