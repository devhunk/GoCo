#if os(iOS)
import GoCoMusicKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct LocalMusicView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum SortOrder: String, CaseIterable, Identifiable {
        case recent
        case title
        case artist

        var id: String { rawValue }

        var label: String {
            switch self {
            case .recent: String(localized: "最近添加")
            case .title: String(localized: "歌曲名称")
            case .artist: String(localized: "艺人")
            }
        }
    }

    @State private var records: [LocalTrackRecord] = []
    @State private var searchText = ""
    @State private var sortOrder: SortOrder = .recent
    @State private var isImporting = false
    @State private var importStatus: String?
    @State private var importError: String?
    @StateObject private var fileImporter = FilePicker()
    private let importer = LocalAudioImporter()

    private var filteredRecords: [LocalTrackRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching: [LocalTrackRecord]
        if query.isEmpty {
            matching = records
        } else {
            matching = records.filter { record in
                record.track.name.localizedCaseInsensitiveContains(query)
                    || record.track.artistNames.localizedCaseInsensitiveContains(query)
                    || record.track.album.name.localizedCaseInsensitiveContains(query)
            }
        }
        switch sortOrder {
        case .recent:
            return matching.sorted { $0.addedAt > $1.addedAt }
        case .title:
            return matching.sorted {
                $0.track.name.localizedStandardCompare($1.track.name) == .orderedAscending
            }
        case .artist:
            return matching.sorted {
                let cmp = $0.track.artistNames.localizedStandardCompare($1.track.artistNames)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return $0.track.name.localizedStandardCompare($1.track.name) == .orderedAscending
            }
        }
    }

    private var totalBytes: Int64 {
        records.reduce(Int64(0)) { $0 + $1.byteCount }
    }

    var body: some View {
        List {
            if let importStatus {
                HStack(spacing: Theme.Spacing.small) {
                    ProgressView()
                    Text(importStatus)
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.secondary)
                }
                .listRowSeparator(.hidden)
                .transition(.opacity)
            }

            if records.isEmpty {
                emptyState
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .transition(.opacity)
            } else if filteredRecords.isEmpty {
                VStack(spacing: Theme.Spacing.small) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("没有结果")
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .transition(.opacity)
            } else {
                headerRow
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                ForEach(filteredRecords) { record in
                    trackRow(record)
                }

                PlayerClearanceSpacer()
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: importStatus != nil)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: records.isEmpty)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: filteredRecords.isEmpty)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: filteredRecords.map(\.id))
        .navigationTitle("本地音乐")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索歌曲、艺人或专辑")
        .refreshable { await reload() }
        .task { await reload() }
        .filePickerHost(fileImporter)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Picker("排序方式", selection: $sortOrder) {
                        ForEach(SortOrder.allCases) { order in
                            Text(order.label).tag(order)
                        }
                    }
                    .onChange(of: sortOrder) { _ in AppHaptics.selection() }
                    if !records.isEmpty {
                        Divider()
                        Button {
                            AppHaptics.lightImpact()
                            let tracks = records.map(\.track)
                            Task {
                                await WatchCompanionBridge.shared.enqueueTracksForWatch(tracks)
                                ToastCenter.shared.show(String(localized: "已将 \(tracks.count) 首本地歌曲加入 Apple Watch 传输队列"))
                            }
                        } label: {
                            Label("全部传输至 Apple Watch", systemImage: "applewatch.and.arrow.forward")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("更多")

                Button(action: presentImport) {
                    Image(systemName: "plus")
                }
                .disabled(isImporting)
                .accessibilityLabel("导入本地音乐")
                .accessibilityIdentifier("localMusic.import")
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
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Spacing.control) {
            Image(systemName: "music.note.house")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
            Text("无本地音乐")
                .font(Theme.Typography.cardTitle)
            Text("支持导入 MP3、M4A 或 FLAC 文件，无需账户即可播放并传输至 Apple Watch。")
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.Spacing.group)
            Button(action: presentImport) {
                Label("导入本地音乐", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .padding(.top, Theme.Spacing.tight)
            .disabled(isImporting)
            .accessibilityIdentifier("localMusic.emptyImport")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
    }

    private var headerRow: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            HStack(spacing: Theme.Spacing.control) {
                Button {
                    AppHaptics.lightImpact()
                    PlayerService.shared.play(tracks: filteredRecords.map(\.track), source: .none)
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .clipShape(Capsule())

                Button {
                    AppHaptics.lightImpact()
                    PlayerService.shared.play(tracks: filteredRecords.map(\.track).shuffled(), source: .none)
                } label: {
                    Label("随机播放", systemImage: "shuffle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(Theme.accent)
                .clipShape(Capsule())
            }

            Text("\(filteredRecords.count) 首歌曲 · \(formatBytes(totalBytes))")
                .font(Theme.Typography.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : AppAnimation.quick, value: filteredRecords.count)
                .animation(reduceMotion ? nil : AppAnimation.quick, value: totalBytes)
                .padding(.top, 2)
        }
        .padding(.vertical, Theme.Spacing.tight)
    }

    private func trackRow(_ record: LocalTrackRecord) -> some View {
        HStack(spacing: Theme.Spacing.control) {
            Button {
                AppHaptics.lightImpact()
                PlayerService.shared.play(tracks: filteredRecords.map(\.track), source: .none, startAt: record.track)
            } label: {
                HStack(spacing: Theme.Spacing.control) {
                    GoCoCover(url: record.artworkURL(in: LocalTrackLibrary.shared.directory))
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(record.track.name)
                            .font(Theme.Typography.trackTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(record.track.artistNames) · \(record.format.rawValue.uppercased()) · \(formatBytes(record.byteCount))")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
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
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", role: .destructive) {
                Task { await deleteTrack(record) }
            }
        }
        .contextMenu {
            Button {
                AppHaptics.lightImpact()
                PlayerService.shared.play(tracks: filteredRecords.map(\.track), source: .none, startAt: record.track)
            } label: {
                Label("播放", systemImage: "play.fill")
            }
            Button {
                AppHaptics.lightImpact()
                Task {
                    await WatchCompanionBridge.shared.enqueueTracksForWatch([record.track])
                    ToastCenter.shared.show(String(localized: "已将“\(record.track.name)”加入 Apple Watch 传输队列"))
                }
            } label: {
                Label("传输至 Apple Watch", systemImage: "applewatch.and.arrow.forward")
            }
            Divider()
            Button(role: .destructive) {
                Task { await deleteTrack(record) }
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func reload() async {
        let loaded = await LocalTrackLibrary.shared.all()
        withAnimation(reduceMotion ? nil : AppAnimation.standard) {
            records = loaded
        }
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
        await reload()
        AppHaptics.importCompleted(imported: importedCount, total: urls.count)
        if importedCount > 0 {
            ToastCenter.shared.show(String(localized: "已导入 \(importedCount) 首本地音乐"))
        }
        if !failures.isEmpty {
            importError = failures.joined(separator: "\n")
        }
    }

    private func deleteTrack(_ record: LocalTrackRecord) async {
        AppHaptics.lightImpact()
        do {
            try await LocalTrackLibrary.shared.remove(trackID: record.track.id)
            WatchCompanionBridge.shared.cancelQueuedTransfers(trackIDs: [record.track.id])
            await reload()
            AppHaptics.notification(.success)
        } catch {
            AppHaptics.notification(.error)
            importError = error.localizedDescription
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
#endif
