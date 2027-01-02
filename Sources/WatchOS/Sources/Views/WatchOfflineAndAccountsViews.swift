import GoCoMusicKit
import SwiftUI

// MARK: - Offline Library Management View

struct WatchOfflineManagementView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var router: WatchNavigationRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var hapticTrigger = 0
    @State private var playlistToDelete: Int?
    @State private var showClearUnpinnedConfirm = false

    private struct OfflinePlaylistGroup: Identifiable {
        let id: Int
        let trackCount: Int
        let totalBytes: Int64
    }

    private var playlistGroups: [OfflinePlaylistGroup] {
        var map: [Int: (count: Int, bytes: Int64)] = [:]
        for item in offlineManager.items {
            for pid in item.playlistIDs {
                var entry = map[pid] ?? (0, 0)
                entry.count += 1
                entry.bytes += item.byteCount
                map[pid] = entry
            }
        }
        return map
            .map { OfflinePlaylistGroup(id: $0.key, trackCount: $0.value.count, totalBytes: $0.value.bytes) }
            .sorted { $0.trackCount > $1.trackCount }
    }

    private var quotaFraction: Double? {
        guard let maxBytes = offlineManager.config.storageLimit.maxBytes, maxBytes > 0 else { return nil }
        return min(max(Double(offlineManager.usedBytes) / Double(maxBytes), 0), 1)
    }

    var body: some View {
        List {
            storageOverviewSection

            if !offlineManager.activeDownloads.isEmpty {
                activeDownloadsSection
            }

            if !offlineManager.items.isEmpty {
                Section {
                    Button {
                        hapticTrigger += 1
                        coordinator.playOfflineLibrary()
                        router.openNowPlaying(subPage: .controls)
                    } label: {
                        Label("播放全部（\(offlineManager.items.count)）", systemImage: "play.fill")
                            .foregroundStyle(WatchTheme.accent)
                            .contentTransition(reduceMotion ? .opacity : .numericText())
                    }
                    .accessibilityLabel("播放全部 \(offlineManager.items.count) 首离线歌曲")
                }
            }

            if !playlistGroups.isEmpty {
                offlinePlaylistsSection
            }

            offlineTracksSection

            if offlineManager.items.contains(where: { !$0.isPinned }) {
                Section {
                    Button("清理自动缓存", role: .destructive) {
                        showClearUnpinnedConfirm = true
                    }
                    .accessibilityHint("删除非手动固定的自动缓存曲目")
                }
            }
        }
        .watchLibraryBackground()
        .navigationTitle("已下载")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .watchFeedback(.selection, trigger: hapticTrigger)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: offlineManager.activeDownloads.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: offlineManager.activeDownloads.keys.sorted())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: offlineManager.items.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: offlineManager.items.map(\.id))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: offlineManager.items.contains(where: { !$0.isPinned }))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: playlistGroups.map(\.id))
        .confirmationDialog(
            "要删除此播放列表的已下载内容吗？",
            isPresented: Binding(
                get: { playlistToDelete != nil },
                set: { if !$0 { playlistToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let playlistID = playlistToDelete {
                Button("删除播放列表下载", role: .destructive) {
                    hapticTrigger += 1
                    Task { await offlineManager.removePlaylist(playlistID: playlistID) }
                    playlistToDelete = nil
                }
            }
        }
        .confirmationDialog("要清理全部自动缓存吗？", isPresented: $showClearUnpinnedConfirm, titleVisibility: .visible) {
            Button("清理", role: .destructive) {
                hapticTrigger += 1
                Task { await offlineManager.clearUnpinnedCache() }
            }
        }
        .task {
            await offlineManager.refreshState()
        }
    }

    private var storageOverviewSection: some View {
        Section("存储空间与配额") {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("已用空间")
                        .font(.caption)
                    Spacer()
                    Text(WatchFormatters.byteCount(offlineManager.usedBytes))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(WatchTheme.accent)
                        .contentTransition(reduceMotion ? .opacity : .numericText())
                }

                if let quotaFraction {
                    ProgressView(value: quotaFraction)
                        .tint(WatchTheme.accent)
                        .transition(.opacity)
                }

                Text("共 \(offlineManager.items.count) 首 · 上限 \(offlineManager.config.storageLimit.displayName)")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .opacity : .numericText())
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: offlineManager.usedBytes)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: offlineManager.items.count)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: quotaFraction)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: quotaFraction == nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("已用 \(WatchFormatters.byteCount(offlineManager.usedBytes))，共 \(offlineManager.items.count) 首，上限 \(offlineManager.config.storageLimit.displayName)")

            Picker(
                "存储上限",
                selection: Binding(
                    get: { offlineManager.config.storageLimit },
                    set: { newLimit in
                        Task { await offlineManager.updateStorageLimit(newLimit) }
                    }
                )
            ) {
                ForEach(WatchStorageLimit.allCases) { limit in
                    Text(limit.displayName).tag(limit)
                }
            }
            .pickerStyle(.navigationLink)
            .accessibilityLabel("存储上限")
            .accessibilityValue(offlineManager.config.storageLimit.displayName)
        }
    }

    private var activeDownloadsSection: some View {
        Section("正在下载（\(offlineManager.activeDownloads.count)）") {
            ForEach(offlineManager.activeDownloads.sorted(by: { $0.key < $1.key }), id: \.key) { trackID, progress in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("曲目 #\(trackID)")
                            .font(.caption2)
                            .lineLimit(1)
                        Spacer()
                        Text("\(SafeNumericConversion.nonNegativeInt((progress * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(WatchTheme.accent)
                            .contentTransition(reduceMotion ? .opacity : .numericText())
                            .animation(reduceMotion ? nil : .linear(duration: 0.2), value: SafeNumericConversion.nonNegativeInt((progress * 100).rounded()))
                    }
                    ProgressView(value: progress)
                        .tint(WatchTheme.accent)
                        .animation(reduceMotion ? nil : .linear(duration: 0.2), value: progress)
                }
                .accessibilityElement(children: .combine)
                .transition(.opacity)
            }
        }
    }

    private var offlinePlaylistsSection: some View {
        Section("已下载播放列表") {
                ForEach(playlistGroups) { group in
                    let name = offlineManager.playlists.first { $0.playlistID == group.id }?.name ?? "播放列表 #\(group.id)"
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                            Text(name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text("\(group.trackCount) 首 · \(WatchFormatters.byteCount(group.totalBytes))")
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .opacity : .numericText())
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: group.trackCount)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: group.totalBytes)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        playlistToDelete = group.id
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .accessibilityLabel("删除“\(name)”的已下载内容")
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private var offlineTracksSection: some View {
        Section("已下载歌曲（\(offlineManager.items.count)）") {
            if offlineManager.items.isEmpty {
                Text("尚无已下载歌曲。可在播放列表详情中或按住歌曲后选择“下载至 Apple Watch”，也可在 iPhone 的“设置”中同步。")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            } else {
                ForEach(Array(offlineManager.items.enumerated()), id: \.element.id) { index, item in
                    Button {
                        hapticTrigger += 1
                        coordinator.playOfflineLibrary(startingAt: index)
                        router.openNowPlaying(subPage: .controls)
                    } label: {
                        WatchTrackRowView(
                            track: item.track,
                            isCurrent: coordinator.currentTrack?.id == item.track.id,
                            showsProvider: true,
                            isOffline: true
                        )
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            hapticTrigger += 1
                            Task { await offlineManager.removeTrack(trackID: item.id) }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Accounts & Companion Sync Status View

struct WatchAccountsSyncView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var accountStore: WatchAccountStore
    @EnvironmentObject private var companionClient: WatchCompanionClient
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isSyncingIPhone = false
    @State private var showRemoveConfirm = false
    @State private var removalError: String?
    @State private var hapticTrigger = 0

    var body: some View {
        List {
            Section("同步状态") {
                HStack {
                    Label("iPhone 连接", systemImage: companionClient.isReachable ? "iphone.radiowaves.left.and.right" : "iphone.slash")
                    Spacer()
                    Text(companionClient.isReachable ? "已连接" : (companionClient.isActivated ? "待机" : "未激活"))
                        .font(.caption2)
                        .foregroundStyle(companionClient.isReachable ? WatchTheme.connected : WatchTheme.secondaryText)
                        .contentTransition(.opacity)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: companionClient.isReachable)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: companionClient.isActivated)
                .accessibilityElement(children: .combine)

                Button {
                    hapticTrigger += 1
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        isSyncingIPhone = true
                    }
                    Task {
                        defer {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                isSyncingIPhone = false
                            }
                        }
                        await companionClient.requestAccountSync()
                    }
                } label: {
                    HStack {
                        Label("从 iPhone 同步账户", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if isSyncingIPhone {
                            ProgressView()
                                .transition(.opacity)
                        }
                    }
                }
                .disabled(isSyncingIPhone)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isSyncingIPhone)
                .accessibilityHint("从 iPhone 同步全部平台账户")

                if CloudSyncEngine.shared.isEnabled && offlineManager.config.iCloudAutoSyncEnabled {
                    Button {
                        hapticTrigger += 1
                        Task { await accountStore.syncFromCloud(force: true) }
                    } label: {
                        HStack {
                            Label("从 iCloud 同步", systemImage: "icloud.and.arrow.down")
                            Spacer()
                            if accountStore.isSyncing {
                                ProgressView()
                                    .transition(.opacity)
                            }
                        }
                    }
                    .disabled(accountStore.isSyncing)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: accountStore.isSyncing)
                    .accessibilityHint("通过 iCloud 同步音乐账户")
                    .transition(.opacity)
                }

                if let error = companionClient.lastAccountSyncError ?? accountStore.statusMessage {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: offlineManager.config.iCloudAutoSyncEnabled)

            Section {
                if accountStore.providerOrder.isEmpty {
                    Text("无可用平台。请前往“插件”安装并启用音乐平台插件。")
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                    NavigationLink(value: WatchLibraryDestination.plugins) {
                        Label("打开插件", systemImage: "puzzlepiece.extension")
                    }
                } else {
                    ForEach(accountStore.providerOrder) { provider in
                        let account = accountStore.accounts.first(where: { $0.provider == provider })
                        let pluginSource = companionClient.pluginCatalog.sources.first(where: { $0.id == provider.rawValue })
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(provider.name)
                                    .font(.subheadline.weight(.semibold))
                                if let account {
                                    Text(account.nickname)
                                        .font(.caption2)
                                        .foregroundStyle(WatchTheme.accent)
                                        .lineLimit(1)
                                } else if pluginSource != nil {
                                    Text("由 iPhone 插件托管")
                                        .font(.caption2)
                                        .foregroundStyle(WatchTheme.secondaryText)
                                        .lineLimit(1)
                                } else {
                                    Text("未登录")
                                        .font(.caption2)
                                        .foregroundStyle(WatchTheme.secondaryText)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 2)
                            if account != nil {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(WatchTheme.connected)
                                    .transition(.opacity)
                                    .accessibilityHidden(true)
                            } else if pluginSource != nil {
                                Image(systemName: "puzzlepiece.extension")
                                    .font(.caption)
                                    .foregroundStyle(WatchTheme.secondaryText)
                                    .transition(.opacity)
                                    .accessibilityHidden(true)
                            } else {
                                Image(systemName: "circle")
                                    .font(.caption)
                                    .foregroundStyle(WatchTheme.secondaryText.opacity(0.50))
                                    .transition(.opacity)
                                    .accessibilityHidden(true)
                            }
                        }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: account != nil)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: pluginSource != nil)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            account.map { "\(provider.name)，已登录 \($0.nickname)" }
                                ?? (pluginSource != nil ? "\(provider.name)，由 iPhone 插件托管" : "\(provider.name)，未登录")
                        )
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            if account != nil {
                                Button(role: .destructive) {
                                    hapticTrigger += 1
                                    do {
                                        try accountStore.removeAccount(for: provider)
                                        if accountStore.accounts.isEmpty || coordinator.currentTrack?.provider == provider {
                                            coordinator.stop()
                                        }
                                        removalError = nil
                                    } catch {
                                        removalError = error.localizedDescription
                                    }
                                } label: {
                                    Label("移除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            } header: {
                Text(
                    accountStore.providerOrder.isEmpty
                        ? "平台账户"
                        : "平台账户（\(accountStore.signedInProviders.count)/\(accountStore.providerOrder.count)）"
                )
                .contentTransition(reduceMotion ? .opacity : .numericText())
            } footer: {
                Text(CloudSyncEngine.shared.isEnabled
                     ? "可在 iPhone 的 GoCo 设置中开启 iCloud 自动同步。账户凭据（不含 QQ 音乐刷新令牌）与插件目录将同步至 Apple Watch。"
                     : "在 iPhone 的 GoCo 设置中管理并同步账户。账户凭据（不含 QQ 音乐刷新令牌）与插件目录将同步至 Apple Watch。")
            }

            if !accountStore.accounts.isEmpty {
                Section {
                    Button("移除所有账户", role: .destructive) {
                        showRemoveConfirm = true
                    }
                }
                .transition(.opacity)
            }

            if let removalError {
                Text(removalError)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            }
        }
        .watchLibraryBackground()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: companionClient.lastAccountSyncError ?? accountStore.statusMessage)
        .navigationTitle("账户")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: accountStore.providerOrder)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: accountStore.signedInProviders.count)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: accountStore.accounts.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: removalError)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .onAppear {
            companionClient.refreshSessionState()
        }
        .watchFeedback(.selection, trigger: hapticTrigger)
        .confirmationDialog("要移除 Apple Watch 上的全部账户吗？", isPresented: $showRemoveConfirm, titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                hapticTrigger += 1
                do {
                    try accountStore.removeAllAccounts()
                    coordinator.stop()
                    removalError = nil
                } catch {
                    removalError = error.localizedDescription
                }
            }
        }
    }
}
