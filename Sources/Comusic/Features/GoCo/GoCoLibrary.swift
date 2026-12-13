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

                watchBadge(record)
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

    @ViewBuilder
    private func watchBadge(_ record: LocalTrackRecord) -> some View {
        let failure = bridge.watchFailures[record.id]
        let stored = bridge.isStoredOnWatch(trackID: record.id, assetHash: record.assetHash)
        let pending = bridge.transfers.first { $0.trackID == record.id }
        if let failure {
            Label(failure, systemImage: "exclamationmark.triangle")
                .font(.caption2)
                .foregroundStyle(.orange)
        } else if stored {
            Label("已在手表", systemImage: "applewatch")
                .font(.caption2)
                .foregroundStyle(.green)
        } else if let pending, !pending.isFinished {
            HStack(spacing: 6) {
                ProgressView(value: pending.progress)
                    .frame(width: 46)
                Text("传表中 \(Int(pending.progress * 100))%")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        } else {
            Button {
                bridge.pushLocalTracksToWatch(trackIDs: [record.id])
            } label: {
                Label("传到手表", systemImage: "applewatch.radiowaves.left.and.right")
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
public struct GoCoHomeView: View {
    @ObservedObject private var bridge = WatchCompanionBridge.shared
    @ObservedObject private var model = SharedLibrarySignal.shared
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            header
            watchStatusCard
            libraryCard
            Spacer(minLength: 0)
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
                statusRow("手表已存", "\(inventory.storedHashes.count) 首", active: true)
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
