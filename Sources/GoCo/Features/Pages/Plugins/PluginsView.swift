#if os(iOS)
import GoCoMusicKit
import SwiftUI

@MainActor
final class PluginInstallFlow: ObservableObject {
    @Published var staged: StagedPlugin?
    @Published var isWorking = false
    @Published var error: String?
    private var installError: String?

    func stage(_ operation: @escaping @MainActor () async throws -> StagedPlugin) {
        guard !isWorking, staged == nil else {
            ToastCenter.shared.show("正在处理插件，请稍候…")
            return
        }
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            do { staged = try await operation() }
            catch {
                self.error = error.localizedDescription
                GoCoRunLog.warning(.app, "插件安装失败：\(error.localizedDescription)")
            }
        }
    }

    func advance() {
        if let installError {
            error = installError
            self.installError = nil
        }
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
            ToastCenter.shared.show("已安装“\(installed.manifest.name.localized)”")
        } catch {
            PluginManager.shared.discard(staged)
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
    @ObservedObject private var sponsor = SponsorEntitlementManager.shared
    @StateObject private var flow = PluginInstallFlow()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            if !sponsor.canUsePlugins {
                Section {
                    SponsorLockedCard(reason: .plugins, compact: false)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                .transition(.opacity)

                if !manager.plugins.isEmpty {
                    Section {
                        ForEach(manager.plugins) { plugin in
                            NavigationLink {
                                PluginDetailView(pluginID: plugin.id)
                            } label: {
                                PluginRow(plugin: plugin)
                            }
                        }
                    } header: {
                        Text("已安装（只读）")
                    } footer: {
                        Text("已安装插件已安全保留，不会被删除；启用权益后可恢复使用。")
                    }
                    .transition(.opacity)
                }
            } else {
                if !manager.crashedPlugins.isEmpty {
                    Section {
                        Label("上次启动插件时 App 意外退出，已暂停以下插件：\(manager.crashedPlugins.compactMap { manager.plugin($0)?.manifest.name.localized }.joined(separator: "、"))",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    .transition(.opacity)
                }

                Section("已安装") {
                    if manager.plugins.isEmpty {
                        Text("尚未安装插件")
                            .foregroundStyle(.secondary)
                            .transition(.opacity)
                    }
                    ForEach(manager.plugins) { plugin in
                        NavigationLink {
                            PluginDetailView(pluginID: plugin.id)
                        } label: {
                            PluginRow(plugin: plugin)
                        }
                    }
                }

                builtInFeedSection

                if CloudSyncEngine.shared.isEnabled && sponsor.canUseICloudSync {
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
                                Button("更新") { flow.install(entry, from: manager.builtInIndex) }
                                    .buttonStyle(.borderless)
                                    .disabled(flow.isWorking)
                            }
                        }
                    }
                    .transition(.opacity)
                }
            }
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sponsor.canUsePlugins)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: manager.crashedPlugins.sorted())
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: manager.plugins.map(\.id))
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: CloudSyncEngine.shared.isEnabled)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: manager.updates.count)
        .navigationTitle("插件")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .modifier(PluginInstallPresenter(flow: flow))
        .refreshable {
            guard sponsor.canUsePlugins else { return }
            await manager.refreshIndexes()
        }
        .task {
            await PluginManager.shared.bootstrap()
            guard sponsor.canUsePlugins else { return }
            await manager.refreshIndexes()
            await manager.checkUpdateURLs()
        }
        .onChange(of: sponsor.canUsePlugins) { unlocked in
            guard unlocked else { return }
            Task {
                await PluginManager.shared.bootstrap()
                await manager.refreshIndexes()
                await manager.checkUpdateURLs()
            }
        }
    }

    private var builtInFeedSection: some View {
        let index = manager.builtInIndex
        return Section {
            if manager.isRefreshingIndex && index.entries.isEmpty {
                ProgressView("正在加载插件源…")
                    .transition(.opacity)
            } else if let error = manager.indexError, index.entries.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("无法载入插件源").foregroundStyle(.secondary)
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
                .transition(.opacity)
            } else if index.entries.isEmpty {
                Text("插件源无可用插件").foregroundStyle(.secondary)
                    .transition(.opacity)
            } else {
                ForEach(index.entries) { entry in
                    entryRow(entry, index: index)
                }
            }
            if let error = manager.indexError, !index.entries.isEmpty {
                Text("无法刷新：\(error)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
            if flow.isWorking {
                ProgressView("正在读取插件…")
                    .transition(.opacity)
            }
        } header: {
            HStack {
                Text(index.name)
                Spacer()
                Button {
                    Task { await manager.refreshIndexes() }
                } label: {
                    ZStack {
                        ProgressView().controlSize(.small)
                            .opacity(manager.isRefreshingIndex ? 1 : 0)
                        Text("刷新")
                            .opacity(manager.isRefreshingIndex ? 0 : 1)
                    }
                    .animation(reduceMotion ? AppAnimation.quick : .easeInOut(duration: 0.2), value: manager.isRefreshingIndex)
                }
                .textCase(nil)
                .buttonStyle(.borderless)
                .disabled(manager.isRefreshingIndex || flow.isWorking)
            }
        } footer: {
            Text(PluginIndex.builtInURLString)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .animation(reduceMotion ? AppAnimation.quick : .easeInOut(duration: 0.22), value: index.entries.isEmpty)
        .animation(reduceMotion ? AppAnimation.quick : .easeInOut(duration: 0.22), value: flow.isWorking)
        .animation(reduceMotion ? AppAnimation.quick : .easeInOut(duration: 0.22), value: manager.indexError != nil)
        .animation(reduceMotion ? AppAnimation.quick : .easeInOut(duration: 0.22), value: manager.isRefreshingIndex)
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
            if sameVersion {
                Text(action)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            } else {
                Button(action) { flow.install(entry, from: index) }
                    .buttonStyle(.borderless)
                    .disabled(flow.isWorking || manager.isRefreshingIndex)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? AppAnimation.quick : .easeInOut(duration: 0.2), value: sameVersion)
    }
}

private struct PluginCloudSection: View {
    @ObservedObject var flow: PluginInstallFlow
    @ObservedObject private var sync = PluginCloudSync.shared
    @State private var removal: PluginCloudSync.Pending?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                            .transition(.opacity)
                    } else if let date = sync.lastSync {
                        Text(date, style: .relative)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .transition(.opacity)
                    }
                }
                if let error = sync.error {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                        .transition(.opacity)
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
                    .transition(.opacity)
                }
            }
        } header: {
            Text("iCloud")
        } footer: {
            Text("同步插件包与来源开关。新设备需确认后方可运行。账户、密钥与缓存仅保存在本机。")
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sync.enabled)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sync.syncing)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sync.error)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: sync.pending.map(\.id))
        .confirmationDialog("要卸载插件并清除本机数据吗？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { item in
            Button("卸载“\(item.name)”", role: .destructive) { sync.confirmRemoval(item) }
            Button("取消", role: .cancel) {}
        }
    }
}

struct PluginInstallPresenter: ViewModifier {
    @ObservedObject var flow: PluginInstallFlow

    func body(content: Content) -> some View {
        content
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let status = manager.status(of: plugin.id)
        let (color, hint): (Color, String) = switch status {
        case .running: (.green, "运行中")
        case .starting: (.yellow, "启动中")
        case .failed: (.red, "加载失败")
        case .stopped: (.gray, "未运行")
        }
        let isStarting: Bool = { if case .starting = status { return true } else { return false } }()
        let isPulsing = isStarting && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isPulsing)) { context in
            let phase = (sin(context.date.timeIntervalSinceReferenceDate * .pi / 0.75) + 1) / 2
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .opacity(isPulsing ? 0.35 + 0.65 * phase : 1)
        }
        .frame(width: 8, height: 8)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: color)
        .accessibilityLabel(hint)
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
                Text("已授权读取原有平台登录信息：\(names.joined(separator: "、"))")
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
        guard let signature else { return pinnedKey == nil ? "未签名" : "缺少签名" }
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
                        Text("原有平台数据")
                    } footer: {
                        Text("授权后，第三方插件可读取并使用 GoCo 保存的该平台登录凭据。")
                    }
                }

                Section {
                    if let replacing, replacing.digest != digest, replacing.pinnedKey == nil {
                        Text("旧版本未绑定作者公钥。安装后将清除该插件的登录账户和数据。")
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
    @ObservedObject private var sponsor = SponsorEntitlementManager.shared
    @Environment(\.dismiss) private var dismiss
    private enum DetailConfirmation: String, Identifiable {
        case uninstall
        case clear

        var id: String { rawValue }
    }
    @State private var pendingConfirmation: DetailConfirmation?
    @State private var approval: InstalledPlugin?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                        if plugin.isApproved && sponsor.canUsePlugins {
                            Button("重新启动") { manager.restart(plugin.id) }
                                .buttonStyle(.borderless)
                                .disabled(plugin.manifest.sources.allSatisfy { manager.state(of: $0.id) == .disabled })
                        }
                    }
                    if !plugin.isApproved && sponsor.canUsePlugins {
                        Button { approval = plugin } label: {
                            Label(plugin.approvedDigest == nil ? "确认权限并启用…" : "插件内容已更改，重新确认…",
                                  systemImage: "checkmark.shield")
                        }
                    }
                    if sponsor.canUsePlugins, let update = manager.updates[plugin.id] {
                        Button { flow.install(update, from: nil) } label: {
                            Label("更新到 \(update.version)", systemImage: "arrow.down.circle")
                        }
                        .disabled(flow.isWorking)
                    }
                    if flow.isWorking {
                        ProgressView("正在读取插件…")
                            .transition(.opacity)
                    }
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
                    Button("清除插件数据", role: .destructive) { pendingConfirmation = .clear }
                    if !plugin.isDevelopment {
                        Button("卸载插件", role: .destructive) { pendingConfirmation = .uninstall }
                    }
                }
            } else {
                Text("插件已卸载").foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: plugin?.isApproved)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: plugin.map { manager.updates[$0.id] != nil })
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: flow.isWorking)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: (manager.logs[pluginID] ?? []).isEmpty)
        .navigationTitle(plugin?.manifest.name.localized ?? "插件")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .modifier(PluginInstallPresenter(flow: flow))
        .confirmationDialog(
            pendingConfirmation == .uninstall ? "要卸载此插件吗？" : "要清除插件数据吗？",
            isPresented: Binding(
                get: { pendingConfirmation != nil },
                set: { if !$0 { pendingConfirmation = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingConfirmation
        ) { confirmation in
            switch confirmation {
            case .uninstall:
                Button("卸载", role: .destructive) {
                    manager.uninstall(pluginID)
                    if plugin == nil {
                        GoCoRunLog.info(.app, "已卸载插件 \(pluginID)")
                        dismiss()
                    } else {
                        ToastCenter.shared.show("卸载失败，请查看插件日志")
                    }
                }
            case .clear:
                Button("清除", role: .destructive) {
                    if !manager.clearData(pluginID) { ToastCenter.shared.show("清除失败，请查看插件日志") }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { confirmation in
            switch confirmation {
            case .uninstall:
                Text("将移除插件包、插件数据和该插件的登录账户。内置平台的账户将保留。")
            case .clear:
                Text("将移除插件设置、缓存、Cookie、钥匙串凭据和该插件的登录账户。内置平台的账户将保留。")
            }
        }
        .sheet(item: $approval) { snapshot in
            PluginApprovalView(manifest: snapshot.manifest, digest: snapshot.digest,
                               signature: snapshot.signedBy, pinnedKey: snapshot.pinnedKey,
                               replacing: nil, mode: .enable) { decision in
                approval = nil
                guard case .enable(let legacy) = decision else { return }
                guard manager.plugin(snapshot.id) == snapshot else {
                    ToastCenter.shared.show("插件已更改，请重新确认权限")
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
                .disabled(!plugin.isApproved || !sponsor.canUsePlugins)
            }
        } header: {
            Text("平台与音源")
        } footer: {
            Text("选择“仅用于匹配”后，该来源将不再单独显示为平台，但仍可为其他平台的歌曲匹配音源和歌词。")
        }
    }

    private var logSection: some View {
        Section("日志") {
            let entries = manager.logs[pluginID] ?? []
            if entries.isEmpty { Text("无记录").foregroundStyle(.secondary) }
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

enum PluginDescriptions {
    static func capabilities(_ ids: [String]) -> String {
        let names: [String: String] = [
            "search@1": "搜索", "songs@1": "歌曲详情", "playback.audio@1": "播放音源",
            "lyrics@1": "歌词", "auth@1": "登录", "library@1": "账户播放列表与收藏",
            "catalog@1": "播放列表、专辑与艺人", "recommendations@1": "推荐与每日推荐",
            "explore@1": "浏览", "mutations@1": "收藏与播放列表编辑", "coda.home@1": "主页",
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
#endif
