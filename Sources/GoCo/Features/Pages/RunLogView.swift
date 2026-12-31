#if os(iOS)
import GoCoMusicKit
import SwiftUI
import UniformTypeIdentifiers

private enum RunLogLevelFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case problems = "仅警告与错误"
    case errors = "仅错误"
    case debug = "仅调试"

    var id: String { rawValue }

    func matches(_ entry: GoCoRunLogEntry) -> Bool {
        switch self {
        case .all: return true
        case .problems: return entry.isProblem
        case .errors: return entry.level == .error
        case .debug: return entry.level == .debug
        }
    }
}

struct RunLogView: View {
    @ObservedObject private var telemetry = TelemetryManager.shared
    @StateObject private var model = RunLogModel()
    @State private var category: GoCoLogCategory?
    @State private var levelFilter: RunLogLevelFilter = .all
    @State private var searchText = ""
    @State private var verboseLogging = GoCoRunLog.isVerboseEnabled
    @State private var exportDocument: RunLogExportDocument?
    @State private var confirmsClear = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let shownLimit = 1500

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasActiveFilter: Bool {
        category != nil || levelFilter != .all || !trimmedSearch.isEmpty
    }

    private var matching: [GoCoRunLogEntry] {
        let query = trimmedSearch
        return model.entries.filter { entry in
            guard category == nil || entry.category == category?.rawValue else { return false }
            guard levelFilter.matches(entry) else { return false }
            if query.isEmpty { return true }
            return entry.message.localizedCaseInsensitiveContains(query)
                || entry.category.localizedCaseInsensitiveContains(query)
                || entry.level.rawValue.localizedCaseInsensitiveContains(query)
                || entry.timestamp.localizedCaseInsensitiveContains(query)
        }
    }

    private var sizeSummary: String {
        let current = ByteCountFormatter.string(fromByteCount: Int64(model.fileSizeBytes), countStyle: .file)
        let limit = ByteCountFormatter.string(fromByteCount: Int64(model.maximumBytes), countStyle: .file)
        return "\(current) / \(limit)"
    }

    var body: some View {
        Form {
            Section {
                Toggle("详细日志（调试）", isOn: $verboseLogging)
                    .onChange(of: verboseLogging) { newValue in
                        GoCoRunLog.isVerboseEnabled = newValue
                        Task { await model.reload() }
                    }
                Button {
                    Task { await copyAll() }
                } label: {
                    Label("拷贝全部", systemImage: "doc.on.doc")
                }
                if hasActiveFilter && !matching.isEmpty {
                    Button {
                        copyFiltered()
                    } label: {
                        Label("拷贝筛选结果（\(matching.count) 条）", systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .transition(.opacity)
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
                Text("开启后将记录播放、替代音源匹配、歌词、网络、同步与 Apple Watch 传输的详细调试信息，本地保留上限提升至 8 MB。系统仍会自动脱敏 Cookie、令牌、搜索词、带参数的音频地址和本地路径。")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle(
                    "共享匿名使用统计",
                    isOn: Binding(
                        get: { telemetry.isEnabled },
                        set: { newValue in
                            telemetry.setEnabled(newValue)
                            WatchCompanionBridge.shared.updateSyncConfig {
                                $0.telemetryEnabled = newValue
                            }
                        }
                    )
                )
                .accessibilityIdentifier("settings.telemetry.enabled")

                #if DEBUG
                Toggle(
                    "调试上报",
                    isOn: Binding(
                        get: { telemetry.isDebugUploadEnabled },
                        set: { telemetry.setDebugUploadEnabled($0) }
                    )
                )
                .accessibilityIdentifier("settings.telemetry.debugUpload")

                Button("立即发送测试事件") {
                    Task { await telemetry.flushNow() }
                }
                .accessibilityIdentifier("settings.telemetry.flushNow")
                #endif
            } header: {
                Text("使用统计")
            } footer: {
                Text(TelemetryManager.privacyNoticeSummary)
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
                Picker("级别", selection: $levelFilter) {
                    ForEach(RunLogLevelFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
            }

            Section {
                Group {
                if model.isLoading && model.entries.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                        .transition(.opacity)
                } else if matching.isEmpty {
                    Text("无记录")
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                } else {
                    let shown = Array(matching.suffix(Self.shownLimit).reversed())
                    ForEach(shown) { entry in
                        RunLogRow(entry: entry)
                    }
                }
                }
                .animation(reduceMotion ? AppAnimation.quick : .easeInOut(duration: 0.2), value: model.isLoading && model.entries.isEmpty)
                .animation(reduceMotion ? AppAnimation.quick : .easeInOut(duration: 0.2), value: matching.isEmpty)
            } header: {
                HStack {
                    Text(matching.count > Self.shownLimit
                         ? "最近 \(Self.shownLimit) 条（共 \(matching.count) 条）· \(sizeSummary)"
                         : "共 \(matching.count) 条 · \(sizeSummary)")
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : AppAnimation.quick, value: matching.count)
                    Spacer()
                    Button {
                        Task { await model.reload() }
                    } label: {
                        ZStack {
                            Image(systemName: "arrow.clockwise")
                                .opacity(model.isLoading ? 0 : 1)
                            if model.isLoading {
                                ProgressView()
                                    .controlSize(.small)
                                    .transition(.opacity)
                            }
                        }
                        .frame(width: 22, height: 22)
                        .animation(reduceMotion ? AppAnimation.quick : .easeInOut(duration: 0.2), value: model.isLoading)
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isLoading)
                    .accessibilityLabel("刷新")
                }
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.standard, value: hasActiveFilter && !matching.isEmpty)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: matching.isEmpty)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: model.isLoading && model.entries.isEmpty)
        .pageFormRows()
        .pageFormStyle()
        .searchable(text: $searchText, prompt: "搜索关键词")
        .navigationTitle("运行日志")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await model.reload() }
        .refreshable { await model.reload() }
        .confirmationDialog("要清空运行日志吗？", isPresented: $confirmsClear, titleVisibility: .visible) {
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

    private func copyAll() async {
        let text = GoCoRunLog.exportText(await GoCoRunLog.read())
        Platform.copyToPasteboard(string: text)
        GoCoRunLog.info(
            .app,
            "已拷贝运行日志（\(ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file))）"
        )
        ToastCenter.shared.show("已拷贝运行日志")
    }

    private func copyFiltered() {
        let body = matching.map(Self.formattedLine).joined(separator: "\n")
        let text = GoCoRunLog.exportText(body)
        Platform.copyToPasteboard(string: text)
        GoCoRunLog.info(.app, "已拷贝筛选后的运行日志（\(matching.count) 条）")
        ToastCenter.shared.show("已拷贝 \(matching.count) 条日志")
    }

    private static func formattedLine(_ entry: GoCoRunLogEntry) -> String {
        guard !entry.timestamp.isEmpty || !entry.category.isEmpty else { return entry.message }
        return "\(entry.timestamp) [\(entry.category)][\(entry.level.rawValue)] \(entry.message)"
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
                if entry.level != .info {
                    Text(entry.level.rawValue)
                        .foregroundStyle(levelColor)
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

    private var levelColor: Color {
        switch entry.level {
        case .error: return .red
        case .warning: return .orange
        case .debug: return .blue
        case .info: return .secondary
        }
    }
}

@MainActor
private final class RunLogModel: ObservableObject {
    @Published private(set) var entries: [GoCoRunLogEntry] = []
    @Published private(set) var fileSizeBytes = 0
    @Published private(set) var maximumBytes = GoCoRunLog.maximumBytes
    @Published private(set) var isLoading = false

    func reload() async {
        isLoading = true
        defer { isLoading = false }
        let text = await GoCoRunLog.read()
        fileSizeBytes = await GoCoRunLog.fileSizeBytes()
        maximumBytes = GoCoRunLog.maximumBytes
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
#endif
