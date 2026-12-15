import GoCoMusicKit
import SwiftUI
import UniformTypeIdentifiers

struct RunLogView: View {
    @StateObject private var model = RunLogModel()
    @State private var category: GoCoLogCategory?
    @State private var problemsOnly = false
    @State private var exportDocument: RunLogExportDocument?
    @State private var confirmsClear = false

    private static let shownLimit = 1500

    private var matching: [GoCoRunLogEntry] {
        model.entries.filter { entry in
            (category == nil || entry.category == category?.rawValue)
                && (!problemsOnly || entry.isProblem)
        }
    }

    var body: some View {
        Form {
            Section {
                Button {
                    Task { await copy() }
                } label: {
                    Label("复制到剪贴板", systemImage: "doc.on.doc")
                }
                Button {
                    Task { await export() }
                } label: {
                    Label("导出到文件…", systemImage: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    confirmsClear = true
                } label: {
                    Label("清空日志", systemImage: "trash")
                        .foregroundStyle(.red)
                }
                .disabled(model.entries.isEmpty)
            } footer: {
                Text("记录播放、导入、传表、回执、库存和手表状态。日志只保存在本机，不记录 Cookie、令牌、搜索词、带参数的音频地址或本地路径。")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("分类", selection: $category) {
                    Text("全部").tag(GoCoLogCategory?.none)
                    ForEach(GoCoLogCategory.allCases) { value in
                        Text(value.rawValue).tag(Optional(value))
                    }
                }
                Toggle("仅显示警告与错误", isOn: $problemsOnly)
            }

            Section {
                if model.isLoading && model.entries.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                } else if matching.isEmpty {
                    Text("暂无记录")
                        .foregroundStyle(.secondary)
                } else {
                    let shown = Array(matching.suffix(Self.shownLimit).reversed())
                    ForEach(shown) { entry in
                        RunLogRow(entry: entry)
                    }
                }
            } header: {
                HStack {
                    Text(matching.count > Self.shownLimit
                         ? "最近 \(Self.shownLimit) 条（共 \(matching.count) 条）"
                         : "共 \(matching.count) 条")
                    Spacer()
                    Button {
                        Task { await model.reload() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("刷新")
                }
            }
        }
        .pageFormRows()
        .pageFormStyle()
        .navigationTitle("运行日志")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await model.reload() }
        .refreshable { await model.reload() }
        .confirmationDialog("清空运行日志？", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                Task { await model.clear() }
            }
        } message: {
            Text("已记录的内容将被删除，无法恢复。")
        }
        .fileExporter(
            isPresented: Binding(
                get: { exportDocument != nil },
                set: { if !$0 { exportDocument = nil } }
            ),
            document: exportDocument,
            contentType: .plainText,
            defaultFilename: GoCoRunLog.exportFileName
        ) { result in
            switch result {
            case .success(let url):
                GoCoRunLog.info(.app, "已导出运行日志：\(url.lastPathComponent)")
                ToastCenter.shared.show("运行日志已导出")
            case .failure(let error):
                if (error as NSError).code == NSUserCancelledError { return }
                GoCoRunLog.error(.app, "导出运行日志失败：\(GoCoRunLog.describe(error))")
                ToastCenter.shared.show("导出失败：\(error.localizedDescription)")
            }
        }
    }

    private func copy() async {
        let text = GoCoRunLog.exportText(await GoCoRunLog.read())
        Platform.copyToPasteboard(string: text)
        GoCoRunLog.info(
            .app,
            "已复制运行日志（\(ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file))）"
        )
        ToastCenter.shared.show("运行日志已复制到剪贴板")
    }

    private func export() async {
        exportDocument = RunLogExportDocument(
            text: GoCoRunLog.exportText(await GoCoRunLog.read())
        )
    }
}

private struct RunLogRow: View {
    let entry: GoCoRunLogEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if !entry.timestamp.isEmpty {
                    Text(entry.timestamp)
                        .monospacedDigit()
                }
                if !entry.category.isEmpty {
                    Text(entry.category)
                        .padding(.horizontal, 5)
                        .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
                }
                if entry.isProblem {
                    Text(entry.level.rawValue)
                        .foregroundStyle(entry.level == .error ? Color.red : Color.orange)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            Text(entry.message)
                .font(.system(.caption, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
        }
        .textSelection(.enabled)
        .padding(.vertical, 1)
    }
}

@MainActor
private final class RunLogModel: ObservableObject {
    @Published private(set) var entries: [GoCoRunLogEntry] = []
    @Published private(set) var isLoading = false

    func reload() async {
        isLoading = true
        defer { isLoading = false }
        let text = await GoCoRunLog.read()
        entries = await Task.detached(priority: .userInitiated) {
            GoCoRunLog.parse(text)
        }.value
    }

    func clear() async {
        await GoCoRunLog.clear()
        await reload()
    }
}

private struct RunLogExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
