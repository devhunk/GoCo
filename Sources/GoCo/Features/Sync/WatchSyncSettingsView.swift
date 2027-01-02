#if os(iOS)
import GoCoMusicKit
import SwiftUI

struct WatchSyncSettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var bridge = WatchCompanionBridge.shared
    @ObservedObject private var cloud = CloudSyncEngine.shared
    @ObservedObject private var account = AccountStore.shared
    @ObservedObject private var aggregate = AggregateMode.shared
    @ObservedObject private var manager = MusicAccountManager.shared
    @ObservedObject private var sponsor = SponsorEntitlementManager.shared

    @State private var isSyncingAccounts = false
    @State private var errorMessage: String?

    private var availablePlaylists: [(provider: MusicProvider, playlist: PlaylistSummary)] {
        var result: [(MusicProvider, PlaylistSummary)] = []
        var seen: Set<Int> = []
        for provider in aggregate.order {
            let lists: [PlaylistSummary] = provider == account.provider
                ? account.userPlaylists
                : aggregate.playlists(of: provider)
            for playlist in lists where !playlist.isLikedSongsList && seen.insert(playlist.id).inserted {
                result.append((provider, playlist))
            }
        }
        return result
    }

    private var hasFailedTransfers: Bool {
        bridge.transfers.contains { failureReason(for: $0) != nil }
    }

    private var hasInFlightTransfers: Bool {
        bridge.transfers.contains { !$0.isFinished }
    }

    /// The "失败" badge needs the reason too: the bridge's transfer list is
    /// trimmed, but the per-track failure outlives it.
    private func failureReason(for item: WatchOfflineTransferStatus) -> String? {
        item.errorMessage ?? bridge.watchFailures[item.trackID]
    }

    var body: some View {
        Form {
            connectionSection
            accountSyncSection
            offlineSelectionSection
            storageAndQualitySection
            if !bridge.transfers.isEmpty {
                transfersSection
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: bridge.transfers.isEmpty)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: bridge.transfers.map(\.id))
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: hasFailedTransfers)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: hasInFlightTransfers)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: cloud.isEnabled)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sponsor.canUseICloudSync)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sponsor.canSyncWatchOnlineAccounts)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sponsor.canTransferLocalToWatch)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: bridge.lastSyncError)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: availablePlaylists.isEmpty)
        .navigationTitle("Apple Watch 同步")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            bridge.activate()
            if cloud.isEnabled && sponsor.canUseICloudSync {
                Task { _ = await cloud.checkAvailability() }
            }
        }
        .alert("无法同步", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Sections

    private var connectionSection: some View {
        Section("连接状态") {
            statusRow(title: "配对状态", value: bridge.isPaired ? "已配对" : "未配对", active: bridge.isPaired)
            statusRow(title: "手表应用", value: bridge.isWatchAppInstalled ? "已安装" : "未安装", active: bridge.isWatchAppInstalled)
            statusRow(title: "实时连接", value: bridge.isReachable ? "已连接" : "后台待机", active: bridge.isReachable)
            if cloud.isEnabled {
                statusRow(title: "iCloud 云同步", value: cloud.isCloudAvailable ? "可用" : "未就绪", active: cloud.isCloudAvailable)
            }
            if let lastSync = bridge.lastAccountSyncDate ?? cloud.lastSyncDate {
                LabeledContent("上次同步") {
                    Text(lastSync, style: .relative)
                        .foregroundStyle(.secondary)
                }
            }
            if let syncError = bridge.lastSyncError, !syncError.isEmpty {
                Text(syncError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .transition(.opacity)
            }
        }
    }

    private var accountSyncSection: some View {
                Section {
                    if cloud.isEnabled {
                        if sponsor.canUseICloudSync {
                            Toggle(isOn: Binding(
                                get: { bridge.syncConfig.iCloudAutoSyncEnabled },
                                set: { enabled in
                                    AppHaptics.selection()
                                    bridge.updateSyncConfig { $0.iCloudAutoSyncEnabled = enabled }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("iCloud 自动同步")
                                    Text("通过 iCloud 同步账户、平台顺序与播放进度")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            SponsorLockedCard(
                                reason: .iCloudSync,
                                title: "iCloud 自动同步已锁定",
                                subtitle: "启用赞助权益后可通过 iCloud 自动同步账户、平台顺序与播放进度。已有云端数据不会被删除。",
                                compact: true
                            )
                            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                        }
                    } else if sponsor.canSyncWatchOnlineAccounts {
                        Text("通过 WatchConnectivity 将账户凭据与插件目录同步至 Apple Watch。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if !sponsor.canSyncWatchOnlineAccounts {
                        SponsorLockedCard(
                            reason: .watchAccountSync,
                            title: "在线账户与插件目录同步已锁定",
                            subtitle: sponsor.canTransferLocalToWatch
                                ? "将本地音乐传输至 Apple Watch 仍可免费使用；同步在线账户与插件目录需启用赞助权益。"
                                : "同步在线账户、插件目录及传输歌曲均需启用赞助权益。",
                            compact: true
                        )
                        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                    } else if !manager.accounts.isEmpty {
                        Button {
                            AppHaptics.lightImpact()
                            Task { await triggerManualAccountSync() }
                        } label: {
                            HStack {
                                Label(isSyncingAccounts ? "正在同步账户…" : "将账户同步至 Apple Watch", systemImage: "applewatch")
                                    .contentTransition(reduceMotion ? .identity : .opacity)
                                Spacer()
                                if isSyncingAccounts {
                                    ProgressView()
                                        .transition(.opacity)
                                }
                            }
                            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: isSyncingAccounts)
                        }
                        .disabled(isSyncingAccounts || manager.isSwitching)
                    }
                } header: {
                    Text("账户与插件")
                } footer: {
                    if sponsor.canTransferLocalToWatch {
                        Text("将本地导入音乐传输至 Apple Watch 免费。在线账户凭据（不含 QQ 音乐刷新令牌）与插件目录同步至 Apple Watch 需启用赞助权益。")
                    } else {
                        Text("当前云控策略暂需启用赞助权益后同步账户、插件目录及传输歌曲。手表端已有曲目不会被删除。")
                    }
                }
    }

    private var offlineSelectionSection: some View {
        Section {
            if sponsor.canUsePlugins {
                Toggle("同步“喜爱歌曲”", isOn: Binding(
                    get: { bridge.syncConfig.pinList.includeLiked },
                    set: { enabled in
                        AppHaptics.selection()
                        bridge.updateSyncConfig { $0.pinList.includeLiked = enabled }
                    }
                ))

                Toggle("同步“最近常听 Top 30”", isOn: Binding(
                    get: { bridge.syncConfig.pinList.includeRecentTop30 },
                    set: { enabled in
                        AppHaptics.selection()
                        bridge.updateSyncConfig { $0.pinList.includeRecentTop30 = enabled }
                    }
                ))

                if availablePlaylists.isEmpty {
                    Text("无可选播放列表。登录音乐账户后将在此显示。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(availablePlaylists, id: \.playlist.id) { entry in
                        let isSelected = bridge.syncConfig.pinList.pinnedPlaylists.contains {
                            $0.rawPlaylistID == Int64(entry.playlist.id)
                        }
                        Button {
                            AppHaptics.selection()
                            withAnimation(reduceMotion ? nil : AppAnimation.snappy) {
                                togglePinnedPlaylist(entry.playlist, provider: entry.provider)
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.playlist.name)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("\(entry.provider.name) · \(entry.playlist.trackCount) 首")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                SelectionCheckmarkIcon(isSelected: isSelected, size: 20)
                            }
                        }
                    }
                }
            } else {
                Text(sponsor.canTransferLocalToWatch
                     ? "在线歌单自动同步需启用赞助权益；本地导入的音乐仍可免费传输至 Apple Watch。"
                     : "在线歌单自动同步与歌曲传输当前需启用赞助权益。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if sponsor.canTransferLocalToWatch {
                Button {
                    AppHaptics.lightImpact()
                    bridge.startOfflineSyncPush()
                    ToastCenter.shared.show("已开始向 Apple Watch 传输离线歌曲")
                } label: {
                    HStack {
                        Label(bridge.isPushingOfflineTracks ? "正在准备离线歌曲…" : "立即传输离线歌曲至 Apple Watch",
                              systemImage: "arrow.down.circle")
                            .contentTransition(reduceMotion ? .identity : .opacity)
                        Spacer()
                        if bridge.isPushingOfflineTracks {
                            ProgressView()
                                .transition(.opacity)
                        }
                    }
                    .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: bridge.isPushingOfflineTracks)
                }
                .disabled(bridge.isPushingOfflineTracks || !bridge.isPaired || !bridge.isWatchAppInstalled)
            } else {
                Button {
                    AppHaptics.lightImpact()
                    sponsor.requestGateUI(.watchLocalTransfer)
                } label: {
                    Label("解锁手表歌曲传输", systemImage: "lock.fill")
                        .foregroundStyle(Theme.accent)
                }
            }
        } header: {
            Text("离线音乐同步")
        } footer: {
            if sponsor.canTransferLocalToWatch {
                Text("本地导入音乐传输至 Apple Watch 免费。默认优先使用更节省空间的音质，通过 WatchConnectivity 传输音频与歌词。")
            } else {
                Text("当前云控策略暂需启用赞助权益后传输音乐至 Apple Watch，已有手表曲目不会被删除。")
            }
        }
    }

    private var storageAndQualitySection: some View {
        Section("存储与播放策略") {
            Picker("手表离线缓存上限", selection: Binding(
                get: { bridge.syncConfig.storageLimit },
                set: { limit in
                    AppHaptics.selection()
                    bridge.updateSyncConfig { $0.storageLimit = limit }
                }
            )) {
                ForEach(WatchStorageLimit.allCases) { limit in
                    Text(limit.displayName).tag(limit)
                }
            }

            Picker("离线同步音质", selection: Binding(
                get: { bridge.syncConfig.qualityPolicy.offlineDownloadQuality },
                set: { quality in
                    AppHaptics.selection()
                    bridge.updateSyncConfig { $0.qualityPolicy.offlineDownloadQuality = quality }
                }
            )) {
                Text("标准（省空间）").tag(AudioQuality.standard)
                Text("较高（均衡）").tag(AudioQuality.higher)
                Text("极高").tag(AudioQuality.exhigh)
            }

            Picker("传输音频格式", selection: Binding(
                get: { bridge.syncConfig.qualityPolicy.transferEncoding },
                set: { encoding in
                    AppHaptics.selection()
                    bridge.updateSyncConfig { $0.qualityPolicy.transferEncoding = encoding }
                }
            )) {
                ForEach(WatchTransferEncoding.allCases) { encoding in
                    Text(encoding.displayName).tag(encoding)
                }
            }
            Text("默认在 iPhone 上转换为 AAC 并附带 300×300 封面，以缩短蓝牙传输时间并降低手表功耗；原文件直传会保留 FLAC 等原始编码。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("手表播放模式", selection: Binding(
                get: { bridge.syncConfig.playbackMode },
                set: { mode in
                    AppHaptics.selection()
                    bridge.updateSyncConfig { $0.playbackMode = mode }
                }
            )) {
                ForEach(WatchPlaybackMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
        }
    }

    private var transfersSection: some View {
        Section {
            ForEach(bridge.transfers) { item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.trackTitle)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(item.artist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if let err = failureReason(for: item) {
                            Text("失败")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .help(err)
                                .transition(.opacity)
                        } else if item.isFinished {
                            // Only a receipt from the watch may read as done.
                            let symbol = item.isStored ? "checkmark.circle.fill" : "clock.badge.checkmark"
                            Image(systemName: symbol)
                                .foregroundStyle(item.isStored ? .green : .secondary)
                                .modifier(PlayerSymbolTransition(symbol: symbol))
                        } else {
                            Button(role: .destructive) {
                                AppHaptics.lightImpact()
                                bridge.cancelTransfer(id: item.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .transition(.opacity)
                        }
                    }

                    if !item.isFinished {
                        ProgressView(value: item.progress)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: item.progress)
                    } else if let err = failureReason(for: item) {
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    } else if !item.isStored {
                        Text("已发送，等待 Apple Watch 确认")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .animation(reduceMotion ? nil : AppAnimation.standard, value: item.isFinished)
                .animation(reduceMotion ? nil : AppAnimation.standard, value: item.isStored)
                .animation(reduceMotion ? nil : AppAnimation.standard, value: failureReason(for: item))
                .padding(.vertical, 2)
            }

            if hasFailedTransfers {
                Button("重试失败的传输", systemImage: "arrow.clockwise") {
                    AppHaptics.lightImpact()
                    bridge.retryFailedTransfers()
                }
            }
            if hasInFlightTransfers {
                Button("取消全部传输", systemImage: "xmark.circle", role: .destructive) {
                    AppHaptics.lightImpact()
                    bridge.cancelAllTransfers()
                }
            }
        } header: {
            Text("传输队列")
        }
    }

    // MARK: - Helpers

    private func statusRow(title: String, value: String, active: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            HStack(spacing: 6) {
                Circle()
                    .fill(active ? Color.green : Color.secondary.opacity(0.45))
                    .frame(width: 8, height: 8)
                Text(value)
                    .foregroundStyle(.secondary)
                    .contentTransition(reduceMotion ? .identity : .opacity)
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.standard, value: active)
    }

    private func togglePinnedPlaylist(_ playlist: PlaylistSummary, provider: MusicProvider) {
        bridge.updateSyncConfig { config in
            if let existing = config.pinList.pinnedPlaylists.firstIndex(where: { $0.rawPlaylistID == Int64(playlist.id) }) {
                config.pinList.pinnedPlaylists.remove(at: existing)
            } else {
                config.pinList.pinnedPlaylists.append(WatchPinnedPlaylist(
                    id: playlist.id,
                    provider: provider,
                    name: playlist.name,
                    trackCount: playlist.trackCount,
                    coverURL: playlist.coverURL
                ))
            }
            config.pinList.updatedAt = Date()
        }
    }

    @MainActor
    private func triggerManualAccountSync() async {
        guard sponsor.canSyncWatchOnlineAccounts else {
            sponsor.requestGateUI(.watchAccountSync)
            return
        }
        guard !isSyncingAccounts else { return }
        isSyncingAccounts = true
        defer { isSyncingAccounts = false }
        do {
            let result = try await bridge.syncAccountsToWatch()
            ToastCenter.shared.show(result.confirmed ? "Apple Watch 已保存 \(result.count) 个平台账户" : "已排队同步 \(result.count) 个平台账户，等待 Apple Watch 接收")
        } catch {
            AppHaptics.notification(.error)
            errorMessage = error.localizedDescription
        }
    }
}
#endif
