#if os(iOS)
import GoCoMusicKit
import SwiftUI

@MainActor
struct GoCoAccountsView: View {
    @ObservedObject private var manager = MusicAccountManager.shared
    @ObservedObject private var aggregate = AggregateMode.shared
    @ObservedObject private var bridge = WatchCompanionBridge.shared
    @StateObject private var presentation = MusicAccountsPresentation()
    @State private var editMode: EditMode = .inactive
    @State private var isSyncing = false
    @State private var syncStatus: String?
    @State private var clipboardStatus: String?
    @State private var pendingBuiltInRemoval: MusicProvider?

    private var removedBuiltInProviders: [MusicProvider] {
        let removed = MusicProvider.removedBuiltIn
        return MusicProvider.builtIn.filter { removed.contains($0) }
    }

    var body: some View {
        List {
            Section("音乐平台") {
                ForEach(aggregate.order) { provider in
                    NavigationLink {
                        GoCoProviderAccountsView(provider: provider, presentation: presentation)
                    } label: {
                        HStack(spacing: 12) {
                            PlatformMark(provider: provider, size: 30)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(provider.name)
                                Text(summary(for: provider))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("goco.account.\(provider.rawValue)")
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if provider.isBuiltIn {
                            Button("删除", role: .destructive) {
                                pendingBuiltInRemoval = provider
                            }
                        }
                    }
                }
                .onMove(perform: aggregate.move)

                if !removedBuiltInProviders.isEmpty {
                    Menu {
                        ForEach(removedBuiltInProviders) { provider in
                            Button(provider.name) {
                                aggregate.restoreBuiltIn(provider)
                            }
                        }
                    } label: {
                        Label("添加内置音乐源", systemImage: "plus.circle")
                    }
                    .accessibilityIdentifier("goco.account.restoreBuiltIn")
                }
            }

            Section("Apple Watch") {
                Button {
                    Task { await syncAccounts() }
                } label: {
                    Label(isSyncing ? "正在发送…" : "同步账号到手表", systemImage: "applewatch")
                }
                .disabled(manager.isSwitching || isSyncing)
                if let syncStatus {
                    Text(syncStatus).font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section("账号备份") {
                Menu {
                    Button("导出到剪贴板", systemImage: "square.and.arrow.up", action: exportAccounts)
                    Button("从剪贴板导入", systemImage: "square.and.arrow.down", action: importAccounts)
                } label: {
                    Label("导入或导出登录资料", systemImage: "doc.on.clipboard")
                }
                .disabled(manager.isSwitching)
                if let clipboardStatus {
                    Text(clipboardStatus).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("账号管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(editMode.isEditing ? "完成排序" : "排序") {
                    withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                }
                .disabled(manager.isSwitching)
            }
        }
        .environment(\.editMode, $editMode)
        .modifier(MusicAccountsPresenter(presentation: presentation))
        .confirmationDialog(
            "删除内置音乐源？",
            isPresented: Binding(
                get: { pendingBuiltInRemoval != nil },
                set: { if !$0 { pendingBuiltInRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingBuiltInRemoval
        ) { provider in
            Button("删除「\(provider.name)」", role: .destructive) {
                Task { await aggregate.removeBuiltIn(provider) }
            }
            Button("取消", role: .cancel) {}
        } message: { provider in
            Text("将停用「\(provider.name)」并移除其已保存账号，可在账号管理中随时重新添加。")
        }
        .task {
            bridge.activate()
            do { try manager.rememberCurrent() }
            catch { presentation.errorMessage = error.localizedDescription }
        }
    }

    private func summary(for provider: MusicProvider) -> String {
        let saved = manager.accounts.filter { $0.provider == provider }
        if let active = saved.first(where: aggregate.isUsing) {
            return active.nickname.isEmpty ? "账号已启用" : active.nickname
        }
        if !saved.isEmpty { return "已保存 \(saved.count) 个账号" }
        return aggregate.isUsingGuest(provider) ? "游客浏览已启用" : "未登录"
    }

    private func syncAccounts() async {
        isSyncing = true
        syncStatus = nil
        defer { isSyncing = false }
        do {
            let result = try await bridge.syncAccountsToWatch()
            syncStatus = result.confirmed
                ? "手表已保存 \(result.count) 个平台账号"
                : "已提交 \(result.count) 个平台账号，等待手表接收"
        } catch { presentation.errorMessage = error.localizedDescription }
    }

    private func exportAccounts() {
        clipboardStatus = nil
        do {
            Platform.copyToPasteboard(string: try manager.exportLoginData())
            clipboardStatus = "登录资料已复制"
        } catch { presentation.errorMessage = error.localizedDescription }
    }

    private func importAccounts() {
        clipboardStatus = nil
        do {
            let count = try manager.importLoginData(Platform.pasteboardString ?? "")
            clipboardStatus = count > 0 ? "已导入 \(count) 个账号" : "账号已存在"
            Task {
                if !AccountStore.shared.hasAuthCookie { await aggregate.adoptBase() }
                await aggregate.refresh(force: true)
            }
        } catch { presentation.errorMessage = error.localizedDescription }
    }
}

@MainActor
private struct GoCoProviderAccountsView: View {
    let provider: MusicProvider
    @ObservedObject var presentation: MusicAccountsPresentation
    @ObservedObject private var manager = MusicAccountManager.shared
    @ObservedObject private var aggregate = AggregateMode.shared
    @Environment(\.dismiss) private var dismiss
    @State private var isUpdating = false
    @State private var confirmsRemoval = false

    private var accounts: [MusicAccount] { manager.accounts.filter { $0.provider == provider } }

    var body: some View {
        List {
            Section("登录账号") {
                if accounts.isEmpty {
                    Text("尚未登录").foregroundStyle(.secondary)
                }
                ForEach(accounts) { item in
                    let active = aggregate.isUsing(item)
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.nickname.isEmpty ? item.userID : item.nickname)
                            Text(active ? "当前使用" : "已保存")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        AccountValidityBadge(status: manager.validity(for: item))
                        Spacer(minLength: 0)
                        Menu {
                            Button(active ? "停用此账号" : "使用此账号",
                                   systemImage: active ? "minus.circle" : "checkmark.circle") {
                                Task { await changeAccount(item) }
                            }
                            Button("移除账号", systemImage: "trash", role: .destructive) {
                                presentation.pendingRemoval = item
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title3)
                        }
                        .accessibilityLabel("管理 \(item.nickname.isEmpty ? item.userID : item.nickname)")
                    }
                    .disabled(manager.isSwitching || isUpdating)
                }
                Button {
                    presentation.addingProvider = provider
                } label: {
                    Label(accounts.isEmpty ? "登录\(provider.name)" : "添加账号", systemImage: "person.badge.plus")
                }
                .disabled(manager.isSwitching || isUpdating)
            }

            if accounts.isEmpty {
                Section {
                    Toggle("允许游客浏览", isOn: Binding(
                        get: { aggregate.isUsingGuest(provider) },
                        set: { enabled in
                            if enabled != aggregate.isUsingGuest(provider) { aggregate.toggleGuest(provider) }
                        }
                    ))
                }
            }

            if provider.isBuiltIn {
                Section {
                    Button("删除此内置音乐源", role: .destructive) {
                        confirmsRemoval = true
                    }
                    .disabled(manager.isSwitching || isUpdating)
                } footer: {
                    Text("删除后可在账号管理页面重新添加。")
                }
            }
        }
        .navigationTitle(provider.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("删除内置音乐源？", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("删除「\(provider.name)」", role: .destructive) {
                Task {
                    isUpdating = true
                    await aggregate.removeBuiltIn(provider)
                    isUpdating = false
                    dismiss()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将停用「\(provider.name)」并移除其已保存账号，可在账号管理中随时重新添加。")
        }
        .task(id: accounts.map(\.id)) {
            if !accounts.isEmpty { await manager.refreshMemberships() }
        }
    }

    private func changeAccount(_ item: MusicAccount) async {
        isUpdating = true
        defer { isUpdating = false }
        do { try await aggregate.toggle(item) }
        catch { presentation.errorMessage = error.localizedDescription }
    }
}
#endif
