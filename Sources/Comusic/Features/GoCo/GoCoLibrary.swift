#if os(iOS)
import ComusicMusicKit
import SwiftUI
import UniformTypeIdentifiers

/// GoCo's own imported files: the list, the import progress, and the hand-off
/// to the watch. Nothing here reads a platform account or another product.
@MainActor
final class GoCoLibraryModel: ObservableObject {
    @Published private(set) var records: [LocalTrackRecord] = []
    @Published private(set) var isImporting = false
    @Published private(set) var importProgress: (done: Int, total: Int)?
    /// Files that failed, with the reason shown next to their name.
    @Published private(set) var failures: [String] = []

    private let importer = LocalAudioImporter()
    private let library = LocalTrackLibrary.shared

    func reload() async {
        records = await library.all()
        SharedLibrarySignal.shared.noteLibrary(hasContent: !records.isEmpty)
    }

    func notePickFailure(_ error: Error) {
        failures = ["选择文件失败：\(error.localizedDescription)"]
    }

    /// Imports the picked files one by one, streaming each through SHA-256,
    /// and lists the ones that failed instead of dropping the whole selection.
    func importFiles(_ urls: [URL]) async {
        guard !isImporting else { return }
        isImporting = true
        failures.removeAll()
        importProgress = (0, urls.count)
        defer {
            isImporting = false
            importProgress = nil
        }
        for (index, url) in urls.enumerated() {
            importProgress = (index, urls.count)
            guard let format = LocalAudioImporter.format(for: url) else {
                failures.append("\(url.lastPathComponent)：不支持的格式")
                continue
            }
            do {
                let imported = try await importer.importFile(at: url)
                await library.recordImport(imported, format: format)
            } catch let failure as LocalAudioImporter.Failure {
                failures.append("\(url.lastPathComponent)：\(Self.describe(failure))")
            } catch {
                failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        await reload()
    }

    func remove(_ record: LocalTrackRecord) async {
        try? await library.remove(trackID: record.id)
        await reload()
    }

    /// Removes every selected row. The list reports an offset set; deleting
    /// only its first index would leave the rest on screen after a
    /// multi-row swipe.
    func remove(records: [LocalTrackRecord]) async {
        for record in records {
            try? await library.remove(trackID: record.id)
        }
        await reload()
    }

    private static func describe(_ failure: LocalAudioImporter.Failure) -> String {
        switch failure {
        case .unsupportedFormat(let ext): return "不支持的格式 \(ext)"
        case .unreadable: return "文件无法读取"
        case .emptyFile: return "文件为空"
        case .copyFailed: return "无法保存到资料库"
        }
    }
}

/// A 44pt row thumbnail for an imported file: the image is read and decoded
/// on a background task once, not on every list redraw.
private struct LocalArtworkThumbnail: View {
    let url: URL?
    @State private var image: UIImage?
    @State private var loadedURL: URL?

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.15)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            guard let url, loadedURL != url else { return }
            loadedURL = url
            // Rows are reused by the list; a new artwork URL reloads while the
            // old picture stays until the new one is ready.
            let decoded = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: url.path)
            }.value
            guard !Task.isCancelled, loadedURL == url else { return }
            image = decoded
        }
    }
}

/// The imported library list, with "在 iPhone 播放" and the watch hand-off.
public struct GoCoLibraryView: View {
    @ObservedObject private var bridge = WatchCompanionBridge.shared
    @StateObject private var model = GoCoLibraryModel()
    @StateObject private var filePicker = FilePicker()
    @State private var confirmRemoval: LocalTrackRecord?
    /// The other rows of a multi-row swipe, removed together with
    /// `confirmRemoval`.
    @State private var confirmRemovalBatch: [LocalTrackRecord]?

    public init() {}

    public var body: some View {
        List {
            if model.records.isEmpty {
                emptySection
            } else {
                Section {
                    ForEach(model.records) { record in
                        row(record)
                    }
                    .onDelete(perform: requestRemoval)
                } header: {
                    Text("本地文件 · \(model.records.count)")
                } footer: {
                    Text("导入的文件只在本机与配对的 GoCo 手表之间同步。")
                        .font(.caption)
                }
            }

            if !model.failures.isEmpty {
                Section("导入失败") {
                    ForEach(model.failures, id: \.self) { failure in
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .filePickerHost(filePicker)
        .navigationTitle("资料库")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    pickFiles()
                } label: {
                    Label("导入文件", systemImage: "square.and.arrow.down")
                }
                .disabled(model.isImporting)
            }
        }
        .overlay(alignment: .bottom) {
            if let progress = model.importProgress {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在导入 \(progress.done + 1)/\(progress.total)…")
                        .font(.caption)
                }
                .padding(12)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 24)
            }
        }
        .task { await model.reload() }
        .alert("移出资料库？", isPresented: Binding(
            get: { confirmRemoval != nil },
            set: { if !$0 { confirmRemoval = nil } }
        ), presenting: confirmRemoval) { record in
            Button("移出", role: .destructive) {
                let batch = confirmRemovalBatch ?? [record]
                confirmRemoval = nil
                confirmRemovalBatch = nil
                Task { await model.remove(records: batch) }
            }
            Button("取消", role: .cancel) {
                confirmRemoval = nil
                confirmRemovalBatch = nil
            }
        } message: { record in
            if let confirmRemovalBatch, confirmRemovalBatch.count > 1 {
                Text("将移出 \(confirmRemovalBatch.count) 首歌曲及其封面，手表上已保存的副本不受影响。")
            } else {
                Text("「\(record.track.name)」及它的封面会被删除，手表上已保存的副本不受影响。")
            }
        }
    }

    private var emptySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Label("还没有导入歌曲", systemImage: "music.note")
                    .font(.headline)
                Text("从「文件」App 选择音频文件，GoCo 会在本机计算内容指纹、读取曲名与封面，并保存一份副本。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button {
                    pickFiles()
                } label: {
                    Label("导入文件", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isImporting)
            }
            .padding(.vertical, 8)
        }
    }

    private func row(_ record: LocalTrackRecord) -> some View {
        let track = record.track
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                artwork(record)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(track.artistNames.isEmpty ? "未知歌手" : track.artistNames)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(Self.durationText(record.duration) + " · " + Self.sizeText(record.byteCount))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Button {
                    PlayerService.shared.play(tracks: model.records.map(\.track), source: .none, startAt: track)
                } label: {
                    Label("播放", systemImage: "play.fill")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)

                watchRapidAction(record)
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, 4)
    }

    private func artwork(_ record: LocalTrackRecord) -> some View {
        LocalArtworkThumbnail(url: record.artworkURL(in: LocalTrackLibrary.shared.directory))
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// The hand-off control, explained by the bridge's per-track readiness
    /// rather than by a guess from the transfer rows: ready, transferring
    /// (with progress), failed (with its one next step), or never sent.
    @ViewBuilder
    private func watchRapidAction(_ record: LocalTrackRecord) -> some View {
        let readiness = bridge.watchReadiness(
            trackID: record.id,
            title: record.track.name,
            artist: record.track.artistNames,
            localAssetHash: record.contentHash
        )
        switch readiness.reason {
        case .ready:
            Label("已在手表", systemImage: "applewatch")
                .font(.caption2)
                .foregroundStyle(.green)
        case .transferring:
            HStack(spacing: 6) {
                ProgressView(value: readiness.progress ?? 0)
                    .frame(width: 46)
                Text("传表中 \(Int((readiness.progress ?? 0) * 100))%")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        case .awaitingConfirmation:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("等待手表确认")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        case .insufficientSpace:
            Button {
                Task { await bridge.requestWatchCleanup() }
            } label: {
                Label(readiness.reason.actionText ?? "清理手表", systemImage: "internaldrive")
                    .font(.caption2.weight(.medium))
            }
            .buttonStyle(.bordered)
        default:
            Button {
                bridge.pushLocalTracksToWatch(trackIDs: [record.id])
            } label: {
                Label(readiness.reason.shortText ?? "传到手表",
                      systemImage: "applewatch.radiowaves.left.and.right")
                    .font(.caption2.weight(.medium))
            }
            .buttonStyle(.bordered)
            .disabled(!bridge.isPaired || !bridge.isWatchAppInstalled)
        }
    }

    private func pickFiles() {
        // Only the formats the importer stores are selectable; a wider `.audio`
        // pick would let WAV/AIFF/etc. be chosen and then fail after the pick.
        let accepted = OfflineAudioFormat.allCases.compactMap { UTType(filenameExtension: $0.rawValue) }
        filePicker.present(accepted, asCopy: true, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                guard !urls.isEmpty else { return }
                Task { await model.importFiles(urls) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    model.notePickFailure(error)
                }
            }
        }
    }

    private func requestRemoval(at offsets: IndexSet) {
        let selected = offsets.compactMap { model.records.indices.contains($0) ? model.records[$0] : nil }
        guard let first = selected.first else { return }
        confirmRemoval = first
        confirmRemovalBatch = selected.count > 1 ? selected : nil
    }

    private static func durationText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private static func sizeText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

/// The GoCo root: watch status, the library entry, and the way in.
///
/// The status card is the home screen answering "why is this song not ready
/// on the watch": every local track the user has handed over (queued,
/// transferring, failed, ready) appears with the bridge's own explanation,
/// and a failed one carries its one actionable next step.
public struct GoCoHomeView: View {
    @ObservedObject private var bridge = WatchCompanionBridge.shared
    @ObservedObject private var model = SharedLibrarySignal.shared
    @State private var handoffRows: [HomeReadinessRow] = []
    @State private var isLoadingRows = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                watchStatusCard
                readinessCard
                libraryCard
            }
        }
    }

    /// The library joined with the bridge's readiness, computed off the main
    /// actor's hot path once per appearance and after every bridge update.
    private struct HomeReadinessRow: Identifiable {
        let readiness: WatchTrackReadiness
        var id: Int { readiness.trackID }
    }

    private var readinessCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("传输与未就绪原因", systemImage: "list.bullet.clipboard")
                .font(.headline)
            if isLoadingRows {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在汇总…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if handoffRows.isEmpty {
                Text("还没有要传到手的歌。打开资料库或歌单，选一首歌点「传到手表」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                // Ready rows are folded into the summary: "已就绪 8/10" says
                // it, and only the rows with a reason left need their own line.
                summaryLine
                ForEach(handoffRows.filter { !$0.readiness.reason.isReady }) { row in
                    readinessRow(row)
                }
                if handoffRows.allSatisfy({ $0.readiness.reason == .ready }) {
                    Text("已经传完的 \(handoffRows.count) 首都在手表上，可以离线播放。")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .task(id: refreshToken) {
            await refreshRows()
        }
    }

    /// `ObservableObject` publishes fire for many reasons; only a change in
    /// what the rows read (cluster, failures, inventory) must recompute.
    private var refreshToken: Int {
        var hasher = Hasher()
        for status in bridge.transfers where !status.isStored {
            hasher.combine(status.trackID)
        }
        for task in bridge.transferTasks.tasks {
            hasher.combine(task.trackID)
            hasher.combine(task.assetHash)
        }
        for failure in bridge.transferTasks.failures {
            hasher.combine(failure.trackID)
            hasher.combine(failure.failureReason)
        }
        for (trackID, hash) in bridge.watchInventory?.storedHashes.sorted(by: { $0.key < $1.key }) ?? [] {
            hasher.combine(trackID)
            hasher.combine(hash)
        }
        hasher.combine(bridge.isPushingOfflineTracks)
        return hasher.finalize()
    }

    private var summaryLine: some View {
        let counts = handoffRows.reduce(into: [WatchTrackReadinessReason: Int]()) { $0[$1.readiness.reason, default: 0] += 1 }
        let ready = counts[.ready] ?? 0
        var parts = ["已就绪 \(ready)/\(handoffRows.count)"]
        if let transferring = counts[.transferring] { parts.append("传输中 \(transferring)") }
        if let confirming = counts[.awaitingConfirmation] { parts.append("等待确认 \(confirming)") }
        if let failed = counts[.insufficientSpace] { parts.append("空间不足 \(failed)") }
        let failedTotal = handoffRows.filter { !$0.readiness.reason.isReady && $0.readiness.reason != .transferring && $0.readiness.reason != .awaitingConfirmation && $0.readiness.reason != .insufficientSpace }.count
        if failedTotal > 0 { parts.append("需处理 \(failedTotal)") }
        return Text(parts.joined(separator: " · "))
            .font(.caption)
            .foregroundStyle(ready == handoffRows.count ? .green : .secondary)
            .monospacedDigit()
    }

    @ViewBuilder
    private func readinessRow(_ row: HomeReadinessRow) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: row.readiness.reason.symbolName)
                .font(.caption)
                .foregroundStyle(row.readiness.reason.isReady ? .green : .orange)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.readiness.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(row.readiness.reason.shortText ?? "已就绪")
                        .font(.caption2)
                        .foregroundStyle(row.readiness.reason.isReady ? .green : .orange)
                    if let detail = row.readiness.detail, !detail.isEmpty {
                        Text("· \(detail)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if row.readiness.reason == .transferring {
                    ProgressView(value: row.readiness.progress ?? 0)
                        .frame(maxWidth: 220)
                }
            }
            Spacer(minLength: 0)
            if let action = row.readiness.reason.actionText {
                Button(action) {
                    performAction(for: row)
                }
                .font(.caption2)
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
    }

    private func performAction(for row: HomeReadinessRow) {
        switch row.readiness.reason {
        case .insufficientSpace:
            Task { await bridge.requestWatchCleanup() }
        case .watchUnavailable:
            bridge.activate()
        case .noLocalFile:
            // Nothing to send. The local list already explains that this file
            // has to be re-imported before it can ever reach the watch.
            break
        default:
            bridge.retryFailedTransfers(trackIDs: [row.readiness.trackID])
            if bridge.transferTasks.failures.first(where: { $0.trackID == row.readiness.trackID }) == nil {
                // No stored failure: the row is simply not queued, so retry
                // means "send it now".
                bridge.pushLocalTracksToWatch(trackIDs: [row.readiness.trackID])
            }
        }
    }

    private func refreshRows() async {
        isLoadingRows = true
        defer { isLoadingRows = false }
        let records = await LocalTrackLibrary.shared.all()
        let queuedIDs = Set(bridge.transferTasks.tasks.map(\.trackID))
            .union(bridge.transferTasks.failures.map(\.trackID))
            .union(bridge.transfers.filter { !$0.isStored }.map(\.trackID))
        // Only playlists that were handed over (or have a member already on
        // the watch) belong on this card: an untouched playlist is not
        // "未就绪", it was never sent. The handed-over set survives a relaunch
        // through the persisted watch state, not just this launch's sends.
        let bridge = self.bridge
        let playlists = await GoCoPlaylistStore.shared.all()
        let handedPlaylistIDs = Set(playlists.filter { playlist in
            bridge.sentPlaylistVersions[playlist.id] != nil
                || playlist.members.contains {
                    queuedIDs.contains($0.trackID) || bridge.watchStoredTrackIDs.contains($0.trackID)
                }
        }.map(\.id))
        let playlistMembers = playlists.filter { handedPlaylistIDs.contains($0.id) }.flatMap(\.members)
        let memberIDs = Set(playlistMembers.map(\.trackID))
        let rows: [HomeReadinessRow] = await MainActor.run {
            var result: [HomeReadinessRow] = []
            for record in records {
                // A track the user handed over, or one a playlist names: the
                // library list itself says "传到手表" for anything else, so
                // that is not worth explaining here. "未传到手表" on a playlist
                // member is exactly the reason PLAN asks this card to state.
                guard queuedIDs.contains(record.id) || memberIDs.contains(record.id) else { continue }
                result.append(HomeReadinessRow(readiness: bridge.watchReadiness(
                    trackID: record.id,
                    title: record.track.name,
                    artist: record.track.artistNames,
                    localAssetHash: record.contentHash
                )))
            }
            // A playlist member whose file is not in the library at all: the
            // bridge's verdict for it is `noLocalFile`, which the row shows so
            // every member of a handed-over playlist has a stated reason.
            for member in playlistMembers where !records.contains(where: { $0.id == member.trackID }) {
                result.append(HomeReadinessRow(readiness: bridge.watchReadiness(
                    trackID: member.trackID,
                    title: member.title,
                    artist: member.artistNames,
                    localAssetHash: nil
                )))
            }
            return result
        }
        handoffRows = rows.sorted { lhs, rhs in
            let lhsReady = lhs.readiness.reason.isReady
            let rhsReady = rhs.readiness.reason.isReady
            if lhsReady != rhsReady { return !lhsReady }
            return lhs.readiness.title.localizedStandardCompare(rhs.readiness.title) == .orderedAscending
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("带着手表出门")
                .font(.largeTitle.weight(.bold))
            Text("先在 iPhone 备好歌，再断开网络在手表上按顺序听完。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var watchStatusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Apple Watch", systemImage: "applewatch")
                .font(.headline)
            statusRow("配对状态", bridge.isPaired ? "已配对" : "未配对", active: bridge.isPaired)
            statusRow("手表应用", bridge.isWatchAppInstalled ? "已安装" : "未安装", active: bridge.isWatchAppInstalled)
            statusRow("无线连接", bridge.isReachable ? "已连接" : "后台待机", active: bridge.isReachable)
            if let inventory = bridge.watchInventory {
                // The hash key set misses a file the watch adopted without a
                // receipt; the reported membership is the honest count.
                let count = max(inventory.storedHashes.count, bridge.watchStoredTrackIDs.count)
                statusRow("手表已存", "\(count) 首", active: true)
                if let available = inventory.availableBytes {
                    statusRow("手表剩余", ByteCountFormatter.string(fromByteCount: available, countStyle: .file),
                              active: available > WatchCapacityPrecheck.reserveBytes)
                }
            }
            if !bridge.transferTasks.tasks.isEmpty {
                let queued = bridge.transferTasks.tasks.count
                statusRow("队列中", "\(queued) 首", active: true)
            }
            if (bridge.transferTasks.failures.count) > 0 {
                statusRow("待处理", "\(bridge.transferTasks.failures.count) 首",
                          active: !bridge.transferTasks.failures.contains { $0.failureReason == .insufficientSpace })
            }
            Text(bridge.isPaired
                 ? "GoCo 只通过 WatchConnectivity 与这只手表同步；账号、文件和设置与其他版本互不相通。"
                 : "在 iPhone 的 Watch App 中安装 GoCo 手表应用后，这里会显示配对状态。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear { bridge.activate() }
        // GoCo's playlists follow edits at the next launch or foreground: a
        // change made while the watch app could not be reached is re-sent
        // here, so the watch never keeps a half-remembered order.
        .task { await bridge.syncDirtyPlaylists() }
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            Task { await bridge.syncDirtyPlaylists() }
        }
    }

    private var libraryCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("资料库", systemImage: "music.note.house")
                .font(.headline)
            NavigationLink {
                GoCoLibraryView()
            } label: {
                Text(model.hasLibrary ? "查看本地歌曲" : "导入本地歌曲")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 0.55, green: 0.45, blue: 0.30))

            NavigationLink {
                GoCoPlaylistListView()
            } label: {
                Label("歌单", systemImage: "music.note.list")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.bordered)

            Text(model.hasLibrary
                 ? "导入的歌与自建歌单只在本机和配对的 GoCo 手表上使用。"
                 : "首次启动从空资料库开始，不会读取其他版本的账号、下载或歌单。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func statusRow(_ title: String, _ value: String, active: Bool) -> some View {
        HStack {
            Text(title).font(.subheadline)
            Spacer()
            Circle()
                .fill(active ? Color.green : Color.secondary.opacity(0.45))
                .frame(width: 8, height: 8)
            Text(value).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var cardBackground: Color {
        colorScheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.75)
    }
}

/// Whether the shared library has anything in it, refreshed when the library
/// screen appears and when it changes.
@MainActor
final class SharedLibrarySignal: ObservableObject {
    static let shared = SharedLibrarySignal()
    @Published private(set) var hasLibrary = false

    private init() {
        Task { await refresh() }
    }

    func refresh() async {
        noteLibrary(hasContent: !(await LocalTrackLibrary.shared.all()).isEmpty)
    }

    func noteLibrary(hasContent: Bool) {
        hasLibrary = hasContent
    }
}
#endif
