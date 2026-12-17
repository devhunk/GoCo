import GoCoMusicKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static var gocoPlugin: UTType {
        UTType("com.iodevo.goco.plugin") ?? UTType(filenameExtension: "codaplugin") ?? .zip
    }
}

@MainActor
final class PluginInstallFlow: ObservableObject {
    @Published var staged: StagedPlugin?
    @Published var isWorking = false
    @Published var error: String?
    @Published var showsLinkPrompt = false
    @Published var link = ""
    // The picker imports copies. Read just one package at a time, advancing
    // only after the previous approval sheet has actually left the screen.
    private var pendingFiles: ArraySlice<URL> = []
    private var installError: String?

    static let packageContentTypes: [UTType] = [.item, .data, .gocoPlugin, .zip]

    func stage(_ operation: @escaping @MainActor () async throws -> StagedPlugin) {
        guard !isWorking, staged == nil else {
            ToastCenter.shared.show("正在处理插件，请稍候")
            return
        }
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            do { staged = try await operation() }
            catch {
                pendingFiles = []
                self.error = error.localizedDescription
                GoCoRunLog.warning(.app, "插件安装失败：\(error.localizedDescription)")
            }
        }
    }

    func importFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !isWorking, staged == nil, pendingFiles.isEmpty else {
                ToastCenter.shared.show("正在处理插件，请稍候")
                return
            }
            pendingFiles = urls[...]
            advance()
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError { self.error = error.localizedDescription }
        }
    }

    func advance() {
        if let installError {
            error = installError
            self.installError = nil
            return
        }
        guard let url = pendingFiles.popFirst() else { return }
        stage { try await PluginManager.shared.stage(fileAt: url) }
    }

    func importLink() {
        let address = link
        stage { try await PluginManager.shared.stage(remote: address) }
    }

    func install(_ entry: PluginIndex.Entry, from index: PluginIndex?) {
        stage {
            try await PluginManager.shared.stage(entry: entry, index: index?.name)
        }
    }

    func finish(_ staged: StagedPlugin, enabling: Bool, legacy: [String]) {
        self.staged = nil
        do {
            let installed = try PluginManager.shared.install(staged)
            if enabling { PluginManager.shared.approve(installed.id, legacy: legacy) }
            GoCoRunLog.info(.app, "已安装插件 \(installed.manifest.name.localized) \(installed.manifest.version)")
            ToastCenter.shared.show("已安装「\(installed.manifest.name.localized)」")
        } catch {
            PluginManager.shared.discard(staged)
            pendingFiles = []
            installError = error.localizedDescription
        }
    }

    func cancel(_ staged: StagedPlugin) {
        self.staged = nil
        PluginManager.shared.discard(staged)
    }
}

struct PluginsView: View {
    @ObservedObject private var manager = PluginManager.shared
    @StateObject private var flow = PluginInstallFlow()
    @StateObject private var fileImporter = FilePicker()

    var body: some View {
        Form {
            if !manager.crashedPlugins.isEmpty {
                Section {
                    Label("上次启动插件时应用意外退出，以下插件已暂停：\(manager.crashedPlugins.compactMap { manager.plugin($0)?.manifest.name.localized }.joined(separator: "、"))",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }

            Section("已安装") {
                if manager.plugins.isEmpty {
                    Text("尚未安装插件").foregroundStyle(.secondary)
                }
                ForEach(manager.plugins) { plugin in
                    NavigationLink {
                        PluginDetailView(pluginID: plugin.id)
                    } label: {
                        PluginRow(plugin: plugin)
                    }
                }
            }

            Section("安装插件") {
                Button {
                    fileImporter.present(PluginInstallFlow.packageContentTypes, asCopy: true,
                                         allowsMultipleSelection: true) { [flow] in flow.importFiles($0) }
                } label: {
                    Label("从文件安装…", systemImage: "doc.badge.plus")
                }
                Button {
                    flow.link = ""
                    flow.showsLinkPrompt = true
                } label: {
                    Label("从网址安装…", systemImage: "link.badge.plus")
                }
                NavigationLink {
                    PluginIndexesView()
                } label: {
                    Label("插件源", systemImage: "tray.full")
                }
                if flow.isWorking { ProgressView("正在读取插件…") }
            }
            .disabled(flow.isWorking)

            if CloudSyncEngine.shared.isEnabled {
                PluginCloudSection(flow: flow)
            }

            if !manager.updates.isEmpty {
                Section("可更新") {
                    ForEach(manager.updates.values.sorted { $0.id < $1.id }) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                Text("\(manager.plugin(entry.id)?.manifest.version ?? "") → \(entry.version)")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("更新") { flow.install(entry, from: nil) }
                                .buttonStyle(.borderless)
                                .disabled(flow.isWorking)
                        }
                    }
                }
            }
        }
        .navigationTitle("插件")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .filePickerHost(fileImporter)
        .modifier(PluginInstallPresenter(flow: flow))
        .task {
            await PluginManager.shared.bootstrap()
            await manager.refreshIndexes()
            await manager.checkUpdateURLs()
        }
    }
}

private struct PluginCloudSection: View {
    @ObservedObject var flow: PluginInstallFlow
    @ObservedObject private var sync = PluginCloudSync.shared
    @State private var removal: PluginCloudSync.Pending?

    var body: some View {
        Section {
            Toggle("同步插件", isOn: Binding(get: { sync.enabled }, set: { enabled in
                sync.setEnabled(enabled)
                #if os(iOS)
                if enabled { UIApplication.shared.registerForRemoteNotifications() }
                #endif
            }))
            if sync.enabled {
                HStack {
                    Button("立即同步") { sync.request() }
                        .disabled(sync.syncing)
                    Spacer()
                    if sync.syncing {
                        ProgressView()
                    } else if let date = sync.lastSync {
                        Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let error = sync.error {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                }
                ForEach(sync.pending) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.name)
                        if let version = item.version {
                            Button("查看 iCloud 版本 \(version)") {
                                flow.stage { try await sync.stageUpdate(item) }
                            }
                        } else {
                            Text("其他设备已卸载这个插件。")
                                .font(.footnote).foregroundStyle(.secondary)
                            Button("在本机卸载", role: .destructive) { removal = item }
                        }
                        Button("保留本机版本并同步到 iCloud") { sync.keepLocal(item) }
                    }
                    .buttonStyle(.borderless)
                    .disabled(sync.syncing || flow.isWorking)
                }
            }
        } header: {
            Text("iCloud")
        } footer: {
            Text("同步插件包、来源开关和不含登录信息或查询参数的 HTTPS 插件源地址。新设备需确认后才能运行。账号、密钥与缓存仅保存在本机。")
        }
        .confirmationDialog("卸载插件并清除本机数据？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { item in
            Button("卸载「\(item.name)」", role: .destructive) { sync.confirmRemoval(item) }
            Button("取消", role: .cancel) {}
        }
    }
}

struct PluginInstallPresenter: ViewModifier {
    @ObservedObject var flow: PluginInstallFlow

    func body(content: Content) -> some View {
        content
            .alert("从网址安装插件", isPresented: $flow.showsLinkPrompt) {
                TextField("https://…/plugin.codaplugin", text: $flow.link)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .autocorrectionDisabled()
                Button("取消", role: .cancel) {}
                Button("读取") { flow.importLink() }
            } message: {
                Text("输入 .codaplugin 文件的 https 地址")
            }
            .alert("无法安装插件", isPresented: Binding(get: { flow.error != nil }, set: { if !$0 { flow.error = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(flow.error ?? "")
            }
            .sheet(item: $flow.staged, onDismiss: { flow.advance() }) { staged in
                PluginApprovalView(manifest: staged.manifest, digest: staged.digest,
                                   signature: staged.signature?.publicKey,
                                   pinnedKey: staged.replacing?.pinnedKey,
                                   replacing: staged.replacing, mode: .install(staged.origin)) { decision in
                    switch decision {
                    case .cancel: flow.cancel(staged)
                    case .install: flow.finish(staged, enabling: false, legacy: [])
                    case .enable(let legacy): flow.finish(staged, enabling: true, legacy: legacy)
                    }
                }
                .interactiveDismissDisabled()
            }
    }
}

struct PluginRow: View {
    let plugin: InstalledPlugin
    @ObservedObject private var manager = PluginManager.shared

    var body: some View {
        HStack(spacing: Theme.Spacing.control) {
            PluginStatusDot(plugin: plugin)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(plugin.manifest.name.localized)
                    Text(plugin.manifest.version).font(.footnote).foregroundStyle(.secondary)
                    if plugin.isDevelopment {
                        Text("开发").font(.footnote).foregroundStyle(.orange)
                    }
                }
                Text(summary).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private var summary: String {
        if !plugin.isApproved { return "未启用 · 需确认权限" }
        if case .failed(let message) = manager.status(of: plugin.id) { return "加载失败：\(message)" }
        return plugin.manifest.sources.map { "\($0.name.localized) · \(manager.state(of: $0.id).title)" }.joined(separator: "，")
    }
}

struct PluginStatusDot: View {
    let plugin: InstalledPlugin
    @ObservedObject private var manager = PluginManager.shared

    var body: some View {
        let (color, hint): (Color, String) = switch manager.status(of: plugin.id) {
        case .running: (.green, "运行中")
        case .starting: (.yellow, "启动中")
        case .failed: (.red, "加载失败")
        case .stopped: (.gray, "未运行")
        }
        Circle().fill(color).frame(width: 8, height: 8).accessibilityLabel(hint)
    }
}

private struct PluginPermissionsSection: View {
    let manifest: PluginManifest
    var grants: [String] = []

    var body: some View {
        Section("权限") {
            ForEach(manifest.permissions ?? [], id: \.self) { permission in
                Label(PluginDescriptions.permission(permission),
                      systemImage: PluginDescriptions.permissionIcon(permission))
            }
            if manifest.allows(permission: "net") || manifest.allows(permission: "ui.web") {
                Text(PluginDescriptions.hosts(manifest.hosts ?? []))
                    .font(.footnote)
                    .foregroundStyle((manifest.hosts ?? []).contains("*") ? .orange : .secondary)
            }
            if !grants.isEmpty {
                let names = grants.map { MusicProvider(rawValue: $0)?.name ?? $0 }
                Text("已授权读取旧平台登录：\(names.joined(separator: "、"))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

private struct PluginSignatureRows: View {
    let digest: String
    let signature: String?
    let pinnedKey: String?

    var body: some View {
        LabeledContent("签名", value: summary)
        Text("SHA-256 \(digest)")
            .font(.system(.caption2, design: .monospaced))
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
    }

    private var summary: String {
        guard let signature else { return pinnedKey == nil ? "未签名" : "签名缺失" }
        if let pinnedKey, signature != pinnedKey { return "作者密钥已变化" }
        let status = pinnedKey == nil ? "首次记录作者公钥" : "与已记录的公钥一致"
        return "\(status)（\(signature.prefix(12))…）"
    }
}

struct PluginApprovalView: View {
    enum Mode { case install(InstalledPlugin.Origin), enable }
    enum Decision { case cancel, install, enable(legacy: [String]) }

    let manifest: PluginManifest
    let digest: String
    let signature: String?
    let pinnedKey: String?
    let replacing: InstalledPlugin?
    let mode: Mode
    let decide: (Decision) -> Void
    @State private var legacy: Set<String> = []

    private var title: String {
        if case .enable = mode { return "启用插件" }
        return replacing == nil ? "安装插件" : "更新插件"
    }

    private var primaryTitle: String {
        if case .enable = mode { return "启用" }
        return replacing == nil ? "安装并启用" : "更新并启用"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(manifest.name.localized).font(Theme.Typography.sectionTitle)
                        Text([manifest.version, manifest.author].compactMap { $0 }.joined(separator: " · "))
                            .font(.footnote).foregroundStyle(.secondary)
                        if let description = manifest.description?.localized, !description.isEmpty {
                            Text(description).font(.footnote)
                        }
                    }
                    if let replacing {
                        LabeledContent("更新", value: "\(replacing.manifest.version) → \(manifest.version)")
                    }
                    if case .install(let origin) = mode {
                        Text(origin.title).font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Section("提供") {
                    ForEach(manifest.sources, id: \.id) { source in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(source.name.localized)（\(source.id)）")
                            Text(PluginDescriptions.capabilities(source.requires))
                                .font(.footnote).foregroundStyle(.secondary)
                            if let notice = source.enableNotice?.localized {
                                Text(notice).font(.footnote).foregroundStyle(.orange)
                            }
                        }
                    }
                }

                PluginPermissionsSection(manifest: manifest)

                if let legacyOptions = manifest.legacy, !legacyOptions.isEmpty {
                    Section {
                        ForEach(legacyOptions.keys.sorted(), id: \.self) { key in
                            Toggle("允许读取 \(MusicProvider(rawValue: key)?.name ?? key) 的已保存登录", isOn: Binding(
                                get: { legacy.contains(key) },
                                set: { if $0 { legacy.insert(key) } else { legacy.remove(key) } }
                            ))
                        }
                    } header: {
                        Text("旧平台数据")
                    } footer: {
                        Text("授权后，第三方插件代码可以读取并使用 GoCo 保存的该平台登录凭证。")
                    }
                }

                Section {
                    if let replacing, replacing.digest != digest, replacing.pinnedKey == nil {
                        Text("旧版本没有固定作者公钥。安装后将清除该插件的登录账号和数据。")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    PluginSignatureRows(digest: digest, signature: signature, pinnedKey: pinnedKey)
                } footer: {
                    Text("签名用于核对插件内容和作者公钥。请仅启用你信任的插件。")
                }
            }
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { decide(.cancel) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(primaryTitle) { decide(.enable(legacy: legacy.sorted())) }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if case .install = mode, replacing?.approvedDigest != digest {
                    Button("仅安装，暂不启用") { decide(.install) }
                        .buttonStyle(.borderless)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Theme.Spacing.component)
                        .background(.bar)
                }
            }
            .onAppear {
                guard let replacing, replacing.isApproved,
                      replacing.digest == digest || (signature != nil && signature == pinnedKey) else { return }
                legacy = Set(replacing.legacyGrants.filter {
                    manifest.legacy?[$0] != nil && manifest.legacy?[$0] == replacing.manifest.legacy?[$0]
                })
            }
        }
    }
}

struct PluginDetailView: View {
    let pluginID: String
    @StateObject private var flow = PluginInstallFlow()
    @ObservedObject private var manager = PluginManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsUninstall = false
    @State private var confirmsClear = false
    @State private var approval: InstalledPlugin?

    private var plugin: InstalledPlugin? { manager.plugin(pluginID) }

    var body: some View {
        Form {
            if let plugin {
                Section("插件") {
                    LabeledContent("名称", value: plugin.manifest.name.localized)
                    LabeledContent("版本", value: plugin.manifest.version)
                    if let author = plugin.manifest.author { LabeledContent("作者", value: author) }
                    if let description = plugin.manifest.description?.localized, !description.isEmpty {
                        Text(description).font(.footnote)
                    }
                    HStack {
                        PluginStatusDot(plugin: plugin)
                        Text(plugin.isApproved ? statusTitle(manager.status(of: plugin.id)) : "未启用")
                        Spacer()
                        if plugin.isApproved {
                            Button("重新启动") { manager.restart(plugin.id) }
                                .buttonStyle(.borderless)
                                .disabled(plugin.manifest.sources.allSatisfy { manager.state(of: $0.id) == .disabled })
                        }
                    }
                    if !plugin.isApproved {
                        Button { approval = plugin } label: {
                            Label(plugin.approvedDigest == nil ? "确认权限并启用…" : "插件内容已变化，重新确认…",
                                  systemImage: "checkmark.shield")
                        }
                    }
                    if let update = manager.updates[plugin.id] {
                        Button { flow.install(update, from: nil) } label: {
                            Label("更新到 \(update.version)", systemImage: "arrow.down.circle")
                        }
                        .disabled(flow.isWorking)
                    }
                    if flow.isWorking { ProgressView("正在读取插件…") }
                }

                sourceSection(plugin)
                PluginPermissionsSection(manifest: plugin.manifest, grants: plugin.isApproved ? plugin.legacyGrants : [])
                Section("来源") {
                    Text(plugin.origin.title).font(.footnote)
                    PluginSignatureRows(digest: plugin.digest, signature: plugin.signedBy, pinnedKey: plugin.pinnedKey)
                    if let repository = webURL(plugin.manifest.repository) { Link("项目主页", destination: repository) }
                    if let bugs = webURL(plugin.manifest.bugs) { Link("反馈问题", destination: bugs) }
                }

                logSection
                Section("维护") {
                    Button("清除插件数据", role: .destructive) { confirmsClear = true }
                    if !plugin.isDevelopment {
                        Button("卸载插件", role: .destructive) { confirmsUninstall = true }
                    }
                }
            } else {
                Text("插件已卸载").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(plugin?.manifest.name.localized ?? "插件")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .modifier(PluginInstallPresenter(flow: flow))
        .confirmationDialog("卸载插件？", isPresented: $confirmsUninstall, titleVisibility: .visible) {
            Button("卸载", role: .destructive) {
                manager.uninstall(pluginID)
                if plugin == nil {
                    GoCoRunLog.info(.app, "已卸载插件 \(pluginID)")
                    dismiss()
                } else {
                    ToastCenter.shared.show("卸载失败，请查看插件日志")
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将移除插件包、插件数据和该插件的登录账号。内置平台的账号会保留。")
        }
        .confirmationDialog("清除插件数据？", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("清除", role: .destructive) {
                if !manager.clearData(pluginID) { ToastCenter.shared.show("清除失败，请查看插件日志") }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将移除插件设置、缓存、Cookie、钥匙串凭证和该插件的登录账号。内置平台的账号会保留。")
        }
        .sheet(item: $approval) { snapshot in
            PluginApprovalView(manifest: snapshot.manifest, digest: snapshot.digest,
                               signature: snapshot.signedBy, pinnedKey: snapshot.pinnedKey,
                               replacing: nil, mode: .enable) { decision in
                approval = nil
                guard case .enable(let legacy) = decision else { return }
                guard manager.plugin(snapshot.id) == snapshot else {
                    ToastCenter.shared.show("插件已变化，请重新确认权限")
                    return
                }
                manager.approve(snapshot.id, legacy: legacy)
            }
        }
    }

    private func sourceSection(_ plugin: InstalledPlugin) -> some View {
        Section {
            ForEach(plugin.manifest.sources, id: \.id) { source in
                Picker(selection: Binding(
                    get: { manager.state(of: source.id) },
                    set: { manager.setState($0, for: source.id) }
                )) {
                    ForEach(PluginSourceState.allCases, id: \.self) { state in
                        Text(state.title).tag(state)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.name.localized)
                        Text(PluginDescriptions.capabilities(source.requires))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .disabled(!plugin.isApproved)
            }
        } header: {
            Text("平台与音源")
        } footer: {
            Text("选择「只用于匹配」后，来源不再单独显示为平台，仍可为其他平台的歌曲匹配音源和歌词。")
        }
    }

    private var logSection: some View {
        Section("日志") {
            let entries = manager.logs[pluginID] ?? []
            if entries.isEmpty { Text("暂无记录").foregroundStyle(.secondary) }
            ForEach(entries.suffix(30).reversed()) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(entry.date.formatted(date: .omitted, time: .standard)) \(entry.level.uppercased())")
                        .font(.caption)
                        .foregroundStyle(entry.level == "error" ? Color.red : entry.level == "warn" ? Color.orange : Color.secondary)
                    Text(entry.message)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(6)
                }
            }
        }
    }

    private func webURL(_ address: String?) -> URL? {
        guard let address, let url = URL(string: address),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    private func statusTitle(_ status: PluginManager.Status) -> String {
        switch status {
        case .running: "运行中"
        case .starting: "启动中"
        case .failed(let message): "加载失败：\(message)"
        case .stopped: "未运行"
        }
    }
}

struct PluginIndexesView: View {
    @StateObject private var flow = PluginInstallFlow()
    @ObservedObject private var manager = PluginManager.shared
    @State private var address = ""
    @State private var error: String?
    @State private var isAdding = false
    @State private var showsAdd = false

    var body: some View {
        Form {
            if manager.indexes.isEmpty {
                Section { Text("尚未添加插件源").foregroundStyle(.secondary) }
            }
            ForEach(manager.indexes) { index in
                Section {
                    ForEach(index.entries) { entry in
                        entryRow(entry, index: index)
                    }
                } header: {
                    HStack {
                        Text(index.name)
                        Spacer()
                        Button("移除", role: .destructive) { manager.removeIndex(index.url) }
                            .buttonStyle(.borderless)
                    }
                } footer: {
                    Text(index.url).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Button { showsAdd = true } label: {
                    Label("添加插件源…", systemImage: "plus")
                }
                if isAdding { ProgressView("正在添加插件源…") }
                if flow.isWorking { ProgressView("正在读取插件…") }
            }
            .disabled(isAdding || flow.isWorking)
        }
        .navigationTitle("插件源")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .alert("添加插件源", isPresented: $showsAdd) {
            TextField("https://…/index.json", text: $address)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .autocorrectionDisabled()
            Button("取消", role: .cancel) { address = "" }
            Button("添加") {
                let value = address
                isAdding = true
                Task {
                    defer { isAdding = false }
                    do {
                        try await manager.addIndex(value)
                        address = ""
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }
            .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("无法添加插件源", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        .modifier(PluginInstallPresenter(flow: flow))
        .refreshable { await manager.refreshIndexes() }
    }

    private func entryRow(_ entry: PluginIndex.Entry, index: PluginIndex) -> some View {
        let installed = manager.plugin(entry.id)?.manifest.version
        let sameVersion = installed == entry.version
        let action = installed == nil ? "安装" : sameVersion ? "已安装" : "更新"
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(entry.name) \(entry.version)")
                if let description = entry.description {
                    Text(description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            Button(action) { flow.install(entry, from: index) }
                .buttonStyle(.borderless)
                .disabled(sameVersion || flow.isWorking || isAdding)
        }
    }
}

enum PluginDescriptions {
    static func capabilities(_ ids: [String]) -> String {
        let names: [String: String] = [
            "search@1": "搜索", "songs@1": "歌曲详情", "playback.audio@1": "播放音源",
            "lyrics@1": "歌词", "auth@1": "登录", "library@1": "账号歌单与收藏",
            "catalog@1": "歌单、专辑、歌手", "recommendations@1": "推荐与每日推荐",
            "explore@1": "探索", "mutations@1": "收藏与歌单修改", "coda.home@1": "首页",
            "coda.charts@1": "排行榜", "coda.comments@1": "评论", "coda.cloud@1": "云盘",
            "coda.stats@1": "听歌统计", "reports@1": "播放上报",
            "covers@1": "封面", "coda.browse@1": "浏览", "coda.settingsSync@1": "设置同步",
        ]
        return ids.map { names[$0] ?? $0 }.joined(separator: "、")
    }

    static func permission(_ name: String) -> String {
        switch name {
        case "net": "访问插件声明的网站"
        case "storage": "保存插件设置与缓存"
        case "secrets": "使用插件专用钥匙串"
        case "ui.web": "打开登录网页"
        case "files.pick": "读取用户选择的文件"
        default: name
        }
    }

    static func permissionIcon(_ name: String) -> String {
        switch name {
        case "net": "network"
        case "storage": "internaldrive"
        case "secrets": "key"
        case "ui.web": "safari"
        case "files.pick": "folder"
        default: "lock"
        }
    }

    static func hosts(_ hosts: [String]) -> String {
        if hosts.contains("*") { return "可访问任意网站" }
        if hosts.isEmpty { return "不访问网络" }
        return "可访问：" + hosts.joined(separator: "、")
    }
}
