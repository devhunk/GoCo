#if os(iOS)
import GoCoMusicKit
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let gocoLocalLibraryDidChange = Notification.Name("goco.localLibrary.didChange")
}

@MainActor
struct WatchTransferTabView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var bridge = WatchCompanionBridge.shared
    @StateObject private var fileImporter = FilePicker()
    @State private var localRecords: [LocalTrackRecord] = []
    @State private var watchPlaylists: [GoCoPlaylist] = []
    @State private var isImporting = false
    @State private var importStatus: String?
    @State private var importError: String?
    @State private var showPlaylistDeleteError = false
    @State private var showSyncSettings = false
    @State private var isCleaningWatchCache = false
    @State private var pushingPlaylistIDs: Set<Int> = []
    private let importer = LocalAudioImporter()

    private var storedRows: [WatchStoredTrackSummary] {
        // Display summaries can be truncated or older than the latest receipts.
        // Each confirmed ID gets exactly one row, from the first matching source.
        var remaining = bridge.watchStoredTrackIDs
        guard !remaining.isEmpty else { return [] }
        var rows: [WatchStoredTrackSummary] = []
        rows.reserveCapacity(remaining.count)
        for summary in bridge.watchInventory?.storedTracks ?? [] where remaining.remove(summary.trackID) != nil {
            rows.append(summary)
        }
        if !remaining.isEmpty {
            for record in localRecords where remaining.remove(record.id) != nil {
                rows.append(WatchStoredTrackSummary(
                    trackID: record.id,
                    title: record.track.name,
                    artist: record.track.artistNames,
                    sourceName: String(localized: "本地"),
                    byteCount: record.byteCount
                ))
            }
        }
        for playlist in watchPlaylists {
            guard !remaining.isEmpty else { break }
            for member in playlist.members where remaining.remove(member.trackID) != nil {
                rows.append(WatchStoredTrackSummary(
                    trackID: member.trackID,
                    title: member.title,
                    artist: member.artistNames,
                    sourceName: member.provider?.name ?? String(localized: "本地"),
                    byteCount: 0
                ))
            }
        }
        if !remaining.isEmpty {
            for transfer in bridge.transfers where remaining.remove(transfer.trackID) != nil {
                rows.append(WatchStoredTrackSummary(
                    trackID: transfer.trackID,
                    title: transfer.trackTitle,
                    artist: transfer.artist,
                    sourceName: "Apple Watch",
                    byteCount: 0
                ))
            }
        }
        for trackID in remaining {
            rows.append(WatchStoredTrackSummary(
                trackID: trackID,
                title: String(localized: "未知歌曲"),
                artist: "",
                sourceName: "Apple Watch · ID \(trackID)",
                byteCount: 0
            ))
        }
        rows.sort {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.trackID < $1.trackID : order == .orderedAscending
        }
        return rows
    }

    private var activeOrQueuedTransfers: [WatchOfflineTransferStatus] {
        bridge.transfers.filter { !$0.isStored && $0.errorMessage == nil && bridge.watchFailures[$0.trackID] == nil }
    }

    var body: some View {
        let rows = storedRows
        List {
            if bridge.hasLegacyDecodeError {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("旧版同步记录格式异常，已暂停自动清理。", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                        Button("重置并恢复同步") {
                            bridge.clearLegacyDecodeGuardAndResync()
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                    }
                    .padding(.vertical, 4)
                }
            }

            if let importStatus {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(importStatus)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            connectionAndStorageSection
            transfersAndQueueSection
            failuresSection
            localMusicSection
            watchPlaylistsSection
            storedTracksSection(rows)

            Section {
                PlayerClearanceSpacer()
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: bridge.hasLegacyDecodeError)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: importStatus != nil)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: activeOrQueuedTransfers.map(\.id))
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: bridge.transferTasks.ordered.map(\.id))
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: bridge.transferTasks.failures.map(\.id))
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: localRecords.map(\.id))
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: watchPlaylists.map(\.id))
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: rows.map(\.id))
        .navigationTitle("传输")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 12) {
                    Button(action: presentImport) {
                        Image(systemName: "plus")
                    }
                    .disabled(isImporting)
                    .accessibilityLabel("导入本地音乐")
                    .accessibilityIdentifier("goco.transfer.import")

                    Button {
                        showSyncSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("传输设置")
                    .accessibilityIdentifier("goco.transfer.settings")
                }
            }
        }
        .sheet(isPresented: $showSyncSettings) {
            NavigationStack {
                WatchSyncSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showSyncSettings = false }
                        }
                    }
            }
        }
        .alert("无法导入", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("好", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
        .alert("无法删除播放列表", isPresented: $showPlaylistDeleteError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请稍后重试。")
        }
        .filePickerHost(fileImporter)
        .task {
            bridge.activate()
            await reloadData()
        }
        .onAppear {
            Task { localRecords = await LocalTrackLibrary.shared.all() }
        }
        .refreshable {
            await bridge.syncDirtyPlaylists()
            await reloadData()
        }
        .onReceive(NotificationCenter.default.publisher(for: .gocoPlaylistsDidChange).receive(on: DispatchQueue.main)) { _ in
            Task { await reloadData() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gocoLocalLibraryDidChange).receive(on: DispatchQueue.main)) { _ in
            Task { localRecords = await LocalTrackLibrary.shared.all() }
        }
    }

    // MARK: - Sections

    private var connectionAndStorageSection: some View {
        Section("Apple Watch 连接与空间") {
            statusRow("配对状态", value: bridge.isPaired ? "已配对" : "未配对", active: bridge.isPaired)
            statusRow("手表应用", value: bridge.isWatchAppInstalled ? "已安装" : "未安装", active: bridge.isWatchAppInstalled)
            statusRow("即时连接", value: bridge.isReachable ? "已连接" : "后台队列", active: bridge.isReachable)

            let storedCount = bridge.watchStoredTrackIDs.count
            if bridge.watchInventory != nil || storedCount > 0 {
                LabeledContent("已存歌曲") {
                    Text("\(storedCount) 首")
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : AppAnimation.smooth, value: storedCount)
                }
            }
            if let inventory = bridge.watchInventory {
                LabeledContent("手表已用") {
                    Text(formatBytes(inventory.usedBytes))
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : AppAnimation.smooth, value: inventory.usedBytes)
                }
                if let available = inventory.availableBytes {
                    LabeledContent("手表剩余") {
                        Text(formatBytes(available))
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .foregroundStyle(available <= WatchCapacityPrecheck.reserveBytes ? .orange : .secondary)
                            .animation(reduceMotion ? nil : AppAnimation.smooth, value: available)
                    }
                }
            } else {
                Text("正在等待 Apple Watch 同步容量与资料库状态…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }

            if bridge.isPaired && bridge.isWatchAppInstalled {
                Button {
                    guard !isCleaningWatchCache else { return }
                    AppHaptics.lightImpact()
                    isCleaningWatchCache = true
                    Task {
                        defer { isCleaningWatchCache = false }
                        await bridge.requestWatchCleanup()
                    }
                } label: {
                    HStack {
                        Label("清理手表可回收缓存", systemImage: "trash.slash")
                        Spacer()
                        if isCleaningWatchCache {
                            ProgressView()
                                .controlSize(.small)
                                .transition(.opacity)
                        }
                    }
                    .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: isCleaningWatchCache)
                }
                .disabled(isCleaningWatchCache)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: bridge.watchInventory != nil)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: bridge.isPaired && bridge.isWatchAppInstalled)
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
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(item.isFinished ? "等待 Apple Watch 确认" : "\(Int(item.progress * 100))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Theme.accent)
                                .contentTransition(reduceMotion ? .identity : .numericText())
                                .animation(reduceMotion ? nil : AppAnimation.quick, value: Int(item.progress * 100))
                            Button {
                                AppHaptics.lightImpact()
                                bridge.cancelTransfer(id: item.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.pressable)
                            .accessibilityLabel("取消传输“\(item.trackTitle)”")
                        }
                        if !item.isFinished {
                            ProgressView(value: item.progress)
                                .tint(Theme.accent)
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: item.progress)
                        }
                    }
                    .animation(reduceMotion ? nil : AppAnimation.standard, value: item.isFinished)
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
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text("排队中")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button {
                            AppHaptics.lightImpact()
                            bridge.cancelQueuedTransfers(trackIDs: [task.trackID])
                        } label: {
                            Image(systemName: "xmark.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.pressable)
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
                            AppHaptics.lightImpact()
                            bridge.retryFailedTransfers(trackIDs: [failure.trackID])
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 2)
                }

                Button {
                    AppHaptics.lightImpact()
                    bridge.retryFailedTransfers()
                } label: {
                    Label("全部重试（\(failures.count) 首）", systemImage: "arrow.clockwise")
                        .foregroundStyle(Theme.accent)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                }
            } header: {
                Text("失败与重试")
            }
        }
    }

    private var localMusicSection: some View {
        Section {
            if localRecords.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("尚未导入本地音频")
                        .font(.subheadline.weight(.medium))
                    Text("支持 MP3、M4A 或 FLAC 文件，无需账户即可播放并传输至 Apple Watch 离线收听。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(action: presentImport) {
                        Label("导入本地音频", systemImage: "square.and.arrow.down")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .padding(.top, 2)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(localRecords) { record in
                    HStack(spacing: 12) {
                        Button {
                            AppHaptics.lightImpact()
                            let tracks = localRecords.map(\.track)
                            PlayerService.shared.play(tracks: tracks, source: .none, startAt: record.track)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.track.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text("\(record.track.artistNames) · \(formatBytes(record.byteCount))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.rowPress)

                        Button {
                            AppHaptics.lightImpact()
                            Task {
                                await WatchCompanionBridge.shared.enqueueTracksForWatch([record.track])
                                ToastCenter.shared.show(String(localized: "已将“\(record.track.name)”加入 Apple Watch 传输队列"))
                            }
                        } label: {
                            Image(systemName: "applewatch.and.arrow.forward")
                                .font(.body)
                                .foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("传输至 Apple Watch：\(record.track.name)")
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("删除", role: .destructive) {
                            Task { await deleteLocalTrack(record) }
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text(localRecords.isEmpty ? "本地音乐" : "本地音乐（\(localRecords.count) 首）")
                    .contentTransition(reduceMotion ? .identity : .numericText())
                Spacer()
                if !localRecords.isEmpty {
                    Button("全部传输") {
                        AppHaptics.lightImpact()
                        let tracks = localRecords.map(\.track)
                        Task {
                            await WatchCompanionBridge.shared.enqueueTracksForWatch(tracks)
                            ToastCenter.shared.show(String(localized: "已将 \(tracks.count) 首本地歌曲加入 Apple Watch 传输队列"))
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .textCase(nil)
                    .foregroundStyle(Theme.accent)
                }
            }
        }
    }

    @ViewBuilder
    private var watchPlaylistsSection: some View {
        if !watchPlaylists.isEmpty {
            Section {
                ForEach(watchPlaylists) { playlist in
                    let readyCount = bridge.playlistStatuses[playlist.id]?.readyCount
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(playlist.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            if let readyCount {
                                Text("已同步 \(readyCount)/\(playlist.members.count) 首")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .contentTransition(reduceMotion ? .identity : .numericText())
                                    .animation(reduceMotion ? nil : AppAnimation.quick, value: readyCount)
                            } else {
                                Text("\(playlist.members.count) 首歌曲 · 等待 Apple Watch 确认")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            guard pushingPlaylistIDs.insert(playlist.id).inserted else { return }
                            AppHaptics.lightImpact()
                            Task {
                                defer { pushingPlaylistIDs.remove(playlist.id) }
                                await WatchCompanionBridge.shared.pushPlaylistToWatch(playlist, includeAudio: true)
                                ToastCenter.shared.show(String(localized: "已传输播放列表“\(playlist.name)”"))
                            }
                        } label: {
                            Image(systemName: "arrow.up.circle")
                                .foregroundStyle(Theme.accent)
                        }
                        .disabled(pushingPlaylistIDs.contains(playlist.id))
                        .buttonStyle(.borderless)
                        .accessibilityLabel("传输至 Apple Watch：\(playlist.name)")
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("删除", role: .destructive) {
                            Task { await deleteWatchPlaylist(playlist) }
                        }
                    }
                }
            } header: {
                Text("Apple Watch 播放列表（\(watchPlaylists.count)）")
                    .contentTransition(reduceMotion ? .identity : .numericText())
            }
        }
    }

    private func storedTracksSection(_ storedRows: [WatchStoredTrackSummary]) -> some View {
        Section {
            if storedRows.isEmpty {
                Text("Apple Watch 上尚无已确认同步的歌曲。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            } else {
                ForEach(storedRows) { row in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(row.artist.isEmpty ? row.sourceName : "\(row.artist) · \(row.sourceName)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if row.byteCount > 0 {
                            Text(formatBytes(row.byteCount))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("手表已存歌曲（\(storedRows.count) 首）")
                .contentTransition(reduceMotion ? .identity : .numericText())
        }
    }

    // MARK: - Helpers

    private func statusRow(_ title: String, value: String, active: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            Circle()
                .fill(active ? Theme.accent : .secondary.opacity(0.4))
                .frame(width: 8, height: 8)
            Text(value)
                .foregroundStyle(.secondary)
                .contentTransition(reduceMotion ? .identity : .opacity)
        }
        .animation(reduceMotion ? nil : AppAnimation.standard, value: active)
    }

    private func presentImport() {
        let types = [UTType.mp3, .mpeg4Audio] + [UTType(filenameExtension: "flac")].compactMap { $0 }
        fileImporter.present(types, asCopy: true, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task { await importFiles(urls) }
            case .failure(let error):
                importError = error.localizedDescription
            }
        }
    }

    private func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        isImporting = true
        importStatus = "正在导入 \(urls.count) 个文件…"
        defer {
            isImporting = false
            importStatus = nil
        }
        var failures: [String] = []
        var importedCount = 0
        for url in urls {
            guard let format = LocalAudioImporter.format(for: url) else {
                failures.append("\(url.lastPathComponent)：不支持的格式")
                continue
            }
            do {
                let imported = try await importer.importFile(at: url)
                await LocalTrackLibrary.shared.recordImport(imported, format: format)
                importedCount += 1
                GoCoRunLog.info(.importing, "已导入本地音频 trackID=\(imported.track.id) format=\(format.rawValue)")
            } catch {
                GoCoRunLog.error(.importing, "导入本地音频失败 reason=\(GoCoRunLog.describe(error))")
                failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        await reloadData()
        AppHaptics.importCompleted(imported: importedCount, total: urls.count)
        if importedCount > 0 {
            NotificationCenter.default.post(name: .gocoLocalLibraryDidChange, object: nil)
            ToastCenter.shared.show(String(localized: "已导入 \(importedCount) 首本地音乐"))
        }
        if !failures.isEmpty {
            importError = failures.joined(separator: "\n")
        }
    }

    private func deleteLocalTrack(_ record: LocalTrackRecord) async {
        AppHaptics.lightImpact()
        do {
            try await LocalTrackLibrary.shared.remove(trackID: record.track.id)
            WatchCompanionBridge.shared.cancelQueuedTransfers(trackIDs: [record.track.id])
            NotificationCenter.default.post(name: .gocoLocalLibraryDidChange, object: nil)
            await reloadData()
            AppHaptics.notification(.success)
        } catch {
            AppHaptics.notification(.error)
            importError = error.localizedDescription
        }
    }

    private func deleteWatchPlaylist(_ playlist: GoCoPlaylist) async {
        AppHaptics.lightImpact()
        guard await GoCoPlaylistStore.shared.delete(id: playlist.id) else {
            AppHaptics.notification(.error)
            showPlaylistDeleteError = true
            return
        }
        WatchCompanionBridge.shared.cancelQueuedTransfers(playlistID: playlist.id)
        WatchCompanionBridge.shared.sendPlaylistDeletion(playlistID: playlist.id)
        await reloadData()
        AppHaptics.notification(.success)
    }

    private func reloadData() async {
        let loadedRecords = await LocalTrackLibrary.shared.all()
        let loadedPlaylists = await GoCoPlaylistStore.shared.all()
        withAnimation(reduceMotion ? nil : AppAnimation.standard) {
            localRecords = loadedRecords
            watchPlaylists = loadedPlaylists
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
#endif
