#if os(iOS)
import GoCoMusicKit
import SwiftUI

@MainActor
struct GoCoWatchManagementView: View {
    @ObservedObject private var bridge = WatchCompanionBridge.shared
    @State private var localTracksByID: [Int: LocalTrackRecord] = [:]
    @State private var playlistTracksByID: [Int: GoCoPlaylistMember] = [:]

    private var storedRows: [WatchStoredTrackSummary] {
        if let summaries = bridge.watchInventory?.storedTracks, !summaries.isEmpty {
            return summaries.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        let ids = bridge.watchInventory?.storedTrackIDs ?? bridge.watchStoredTrackIDs
        return ids.compactMap { trackID -> WatchStoredTrackSummary? in
            if let record = localTracksByID[trackID] {
                return WatchStoredTrackSummary(
                    trackID: trackID,
                    title: record.track.name,
                    artist: record.track.artistNames,
                    sourceName: String(localized: "本地"),
                    byteCount: record.byteCount
                )
            }
            if let member = playlistTracksByID[trackID] {
                return WatchStoredTrackSummary(
                    trackID: trackID,
                    title: member.title,
                    artist: member.artistNames,
                    sourceName: member.provider?.name ?? String(localized: "本地"),
                    byteCount: 0
                )
            }
            return nil
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private var activeOrQueuedTransfers: [WatchOfflineTransferStatus] {
        bridge.transfers.filter { !$0.isStored && $0.errorMessage == nil && bridge.watchFailures[$0.trackID] == nil }
    }

    var body: some View {
        List {
            if bridge.hasLegacyDecodeError {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("检测到旧版同步记录格式异常，已暂停自动覆盖清理", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                        Button("重置异常状态并恢复同步") {
                            bridge.clearLegacyDecodeGuardAndResync()
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(GoCoShelfStyle.accent)
                    }
                    .padding(.vertical, 4)
                }
            }

            connectionAndStorageSection
            transfersAndQueueSection
            failuresSection
            storedTracksSection
        }
        .scrollContentBackground(.hidden)
        .background(GoCoShelfStyle.background)
        .task {
            bridge.activate()
            await loadFallbackIndex()
        }
        .refreshable {
            await bridge.syncDirtyPlaylists()
            await loadFallbackIndex()
        }
    }

    private var connectionAndStorageSection: some View {
        Section("连接与空间") {
            statusRow("配对状态", value: bridge.isPaired ? "已配对" : "未配对", active: bridge.isPaired)
            statusRow("手表应用", value: bridge.isWatchAppInstalled ? "已安装" : "未安装", active: bridge.isWatchAppInstalled)
            statusRow("即时连接", value: bridge.isReachable ? "已连接" : "后台队列", active: bridge.isReachable)

            if let inventory = bridge.watchInventory {
                let storedCount = max(inventory.storedHashes.count, bridge.watchStoredTrackIDs.count)
                LabeledContent("已存歌曲", value: "\(storedCount) 首")
                LabeledContent("手表已用", value: formatBytes(inventory.usedBytes))
                if let available = inventory.availableBytes {
                    LabeledContent("手表剩余") {
                        Text(formatBytes(available))
                            .foregroundStyle(available <= WatchCapacityPrecheck.reserveBytes ? .orange : .secondary)
                    }
                }
            } else {
                Text("等待 Apple Watch 同步容量与曲库状态。")
                    .font(.caption)
                    .foregroundStyle(GoCoShelfStyle.muted)
            }

            if bridge.isPaired && bridge.isWatchAppInstalled {
                Button {
                    Task { await bridge.requestWatchCleanup() }
                } label: {
                    Label("清理手表可回收缓存", systemImage: "trash.slash")
                }
            }
        }
    }

    @ViewBuilder
    private var transfersAndQueueSection: some View {
        let queued = bridge.transferTasks.ordered
        if !activeOrQueuedTransfers.isEmpty || !queued.isEmpty {
            Section("传输进度") {
                ForEach(activeOrQueuedTransfers) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.trackTitle)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(item.artist)
                                    .font(.caption)
                                    .foregroundStyle(GoCoShelfStyle.muted)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(item.isFinished ? "等待入库确认" : "\(Int(item.progress * 100))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(GoCoShelfStyle.accent)
                            Button {
                                bridge.cancelTransfer(id: item.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(GoCoShelfStyle.muted)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("取消传输\(item.trackTitle)")
                        }
                        if !item.isFinished {
                            ProgressView(value: item.progress)
                                .tint(GoCoShelfStyle.accent)
                        }
                    }
                    .padding(.vertical, 2)
                }

                let activeTrackIDs = Set(activeOrQueuedTransfers.map(\.trackID))
                ForEach(queued.filter { !activeTrackIDs.contains($0.trackID) }) { task in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.track.name)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text(task.playlistName ?? task.track.artistNames)
                                .font(.caption)
                                .foregroundStyle(GoCoShelfStyle.muted)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text("排队中")
                            .font(.caption)
                            .foregroundStyle(GoCoShelfStyle.muted)
                        Button {
                            bridge.cancelQueuedTransfers(trackIDs: [task.trackID])
                        } label: {
                            Image(systemName: "xmark.circle")
                                .foregroundStyle(GoCoShelfStyle.muted)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var failuresSection: some View {
        let failures = bridge.transferTasks.failures
        if !failures.isEmpty {
            Section {
                ForEach(failures) { failure in
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(failure.track.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(failure.failureDetail ?? failure.failureReason?.shortText ?? "传输失败")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("重试") {
                            bridge.retryFailedTransfers(trackIDs: [failure.trackID])
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(GoCoShelfStyle.accent)
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 2)
                }

                Button {
                    bridge.retryFailedTransfers()
                } label: {
                    Label("全部重试（\(failures.count) 首）", systemImage: "arrow.clockwise")
                        .foregroundStyle(GoCoShelfStyle.accent)
                }
            } header: {
                Text("失败与重试")
            }
        }
    }

    private var storedTracksSection: some View {
        Section("已存歌曲（\(storedRows.count) 首）") {
            if storedRows.isEmpty {
                Text("手表上还没有确认入库的歌曲。")
                    .font(.caption)
                    .foregroundStyle(GoCoShelfStyle.muted)
            } else {
                ForEach(storedRows) { row in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(row.artist.isEmpty ? row.sourceName : "\(row.artist) · \(row.sourceName)")
                                .font(.caption)
                                .foregroundStyle(GoCoShelfStyle.muted)
                                .lineLimit(1)
                        }
                        Spacer()
                        if row.byteCount > 0 {
                            Text(formatBytes(row.byteCount))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(GoCoShelfStyle.muted)
                        }
                    }
                }
            }
        }
    }

    private func statusRow(_ title: String, value: String, active: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            Circle()
                .fill(active ? GoCoShelfStyle.accent : GoCoShelfStyle.muted.opacity(0.4))
                .frame(width: 8, height: 8)
            Text(value)
                .foregroundStyle(GoCoShelfStyle.muted)
        }
    }

    private func loadFallbackIndex() async {
        let records = await LocalTrackLibrary.shared.all()
        localTracksByID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let playlists = await GoCoPlaylistStore.shared.all()
        var members: [Int: GoCoPlaylistMember] = [:]
        for playlist in playlists {
            for member in playlist.members where members[member.trackID] == nil {
                members[member.trackID] = member
            }
        }
        playlistTracksByID = members
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
#endif
