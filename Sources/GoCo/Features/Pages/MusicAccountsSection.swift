import SwiftUI

/// Presentation state for the account section. Sheets, alerts and dialogs are
/// hosted on the settings Form (see `MusicAccountsPresenter`): on iOS a
/// presentation attached to a Section/row is torn down when the List re-renders.
@MainActor
final class MusicAccountsPresentation: ObservableObject {
    @Published var addingProvider: MusicProvider?
    @Published var errorMessage: String?
    @Published var pendingRemoval: MusicAccount?
}

/// Which settings section is being reordered. On iOS both sections share the
/// settings Form's edit mode, so each one shows its grips only while it owns it.
@MainActor
final class SettingsReordering: ObservableObject {
    enum Target { case accounts, customSources }
    static let shared = SettingsReordering()
    @Published var target: Target?
}

struct MusicAccountsSection: View {
    @ObservedObject private var manager = MusicAccountManager.shared
    @ObservedObject private var aggregate = AggregateMode.shared
    @ObservedObject var presentation: MusicAccountsPresentation
    @ObservedObject private var reordering = SettingsReordering.shared
    #if os(iOS)
    /// The settings Form's edit mode: while active, List shows its native reorder grips.
    @Environment(\.editMode) private var editMode
    private var isReordering: Bool { editMode?.wrappedValue.isEditing == true && reordering.target == .accounts }
    /// iOS reorders in place: holding a card lifts it (and shows its menu), dragging moves it.
    /// Only while another section owns the edit mode are the cards held still.
    private var canMoveCards: Bool { editMode?.wrappedValue.isEditing != true }
    #else
    private var isReordering: Bool { reordering.target == .accounts }
    private var canMoveCards: Bool { isReordering }
    #endif
    #if os(iOS)
    @State private var isSyncingWatchAccounts = false
    @State private var watchAccountSyncStatus: String?
    #endif
    @State private var dragging: String?
    /// The card's index when the current drag began.
    @State private var dragStart: Int?

    /// One card plus the gap below it: how far a drag moves a card one place.
    private static let rowStep: CGFloat = 70

    var body: some View {
        cardsSection
        // The actions get their own grouped block, so it has rounded corners on
        // every side instead of starting flush under the last row.
        if !isReordering || manager.isSwitching { actionsSection }
    }

    private var cardsSection: some View {
        Section {
            if AccountCardEntry.all.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("尚未安装音乐平台插件，所有账号均通过插件管理。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    NavigationLink {
                        PluginsView()
                    } label: {
                        Label("前往插件管理", systemImage: "puzzlepiece.extension")
                    }
                }
                .padding(.vertical, 4)
            } else {
                ForEach(AccountCardEntry.all) { entry in
                    card(entry)
                        .moveDisabled(!canMoveCards)
                        .deleteDisabled(true)
                        .disabled(manager.isSwitching)
                }
                #if os(iOS)
                .onMove { offsets, destination in
                    var entries = AccountCardEntry.all
                    entries.move(fromOffsets: offsets, toOffset: destination)
                    aggregate.setOrder(Self.platformOrder(of: entries))
                    Task { await aggregate.adoptBase() }
                }
                #endif
            }
        } header: {
            HStack {
                Text("账号管理")
                Spacer()
                #if os(macOS)
                Button(isReordering ? "完成" : "排序") { setReordering(!isReordering) }
                    .font(Theme.Typography.caption.weight(.semibold))
                    .textCase(nil)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("musicAccountsReorder")
                #endif
            }
        } footer: {
            if isReordering { Text("拖动调整平台顺序，同一平台的账号一起移动。") }
        }
        .task(id: "\(manager.currentID ?? "guest")|\(manager.accounts.map { "\($0.id):\($0.credentials.hashValue)" }.sorted().joined(separator: "|"))") {
            do { try manager.rememberCurrent() } catch { presentation.errorMessage = error.localizedDescription }
            await manager.refreshMemberships()
        }
    }

    private var actionsSection: some View {
        Section {
            if !isReordering {
                if aggregate.order.contains(where: { $0.supports(.login) }) {
                    Button {
                        // Scanning adds the account to the list; the enabled ones stay as they are.
                        // The sheet switches platforms itself; start on the first one not signed in yet.
                        let signedIn = Set(manager.accounts.map(\.provider))
                        let loginProviders = aggregate.order.filter { $0.supports(.login) }
                        presentation.addingProvider = loginProviders.first { !signedIn.contains($0) } ?? loginProviders.first
                    } label: {
                        actionLabel("登录账号", systemImage: "person.badge.plus")
                    }
                    .modifier(AccountActionStyle())
                    .disabled(manager.isSwitching)
                }
                #if os(iOS)
                if UIDevice.current.userInterfaceIdiom == .phone,
                   manager.accounts.contains(where: { $0.provider.isBuiltIn }) {
                    Button {
                        Task { await syncAccountsToWatch() }
                    } label: {
                        actionLabel(isSyncingWatchAccounts ? "正在同步…" : "同步到 Apple Watch", systemImage: "applewatch")
                    }
                    .modifier(AccountActionStyle())
                    .disabled(manager.isSwitching || isSyncingWatchAccounts)
                    .onAppear { WatchCompanionBridge.shared.activate() }

                    if let watchAccountSyncStatus {
                        Text(watchAccountSyncStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                #endif
                Button {
                    do {
                        Platform.copyToPasteboard(string: try manager.exportLoginData())
                        ToastCenter.shared.show("登录数据已复制到剪贴板")
                    } catch { presentation.errorMessage = error.localizedDescription }
                } label: {
                    actionLabel("导出登录数据到剪贴板", systemImage: "square.and.arrow.up")
                }
                .modifier(AccountActionStyle())
                .disabled(manager.isSwitching)
                Button {
                    do {
                        let count = try manager.importLoginData(Platform.pasteboardString ?? "")
                        Task {
                            if !AccountStore.shared.hasAuthCookie { await aggregate.adoptBase() }
                            await aggregate.refresh(force: true)
                        }
                        ToastCenter.shared.show(count > 0 ? "已导入 \(count) 个账号，可在列表中启用" : "当前账号已登录，无需重复导入")
                    } catch { presentation.errorMessage = error.localizedDescription }
                } label: {
                    actionLabel("从剪贴板导入登录数据", systemImage: "square.and.arrow.down")
                }
                .modifier(AccountActionStyle())
                .disabled(manager.isSwitching)
            }
            if manager.isSwitching { ProgressView("正在更新账号…") }
        } footer: {
            Text("轻点启用或关闭平台：已登录的平台聚合歌单与首页推荐，未登录的平台以游客身份聚合推荐与探索；搜索始终包含全部平台，无需登录。平台顺序决定首页和音乐库歌单的顺序；播放歌曲时优先使用排在前面、有这首歌的平台。\(Self.reorderHint)每个平台同时启用一个账号，\(Self.menuHint)可移除账号。")
        }
    }

    #if os(iOS)
    private func syncAccountsToWatch() async {
        guard !isSyncingWatchAccounts else { return }
        isSyncingWatchAccounts = true
        watchAccountSyncStatus = nil
        defer { isSyncingWatchAccounts = false }
        do {
            let result = try await WatchCompanionBridge.shared.syncAccountsToWatch(transfer: manager.watchAccountTransfer())
            watchAccountSyncStatus = result.confirmed
                ? "Apple Watch 已保存 \(result.count) 个平台账号"
                : "已排队同步 \(result.count) 个平台账号，等待手表接收"
        } catch {
            presentation.errorMessage = error.localizedDescription
        }
    }
    #endif

    #if os(iOS)
    private static let reorderHint = "按住拖动可调整顺序。"
    private static let menuHint = "长按或左滑"
    #else
    private static let reorderHint = "轻点「排序」调整。"
    private static let menuHint = "右键点按"
    #endif

    private func setReordering(_ on: Bool) {
        withAnimation {
            reordering.target = on ? .accounts : nil
            #if os(iOS)
            editMode?.wrappedValue = on ? .active : .inactive
            #endif
        }
        if !on { Task { await aggregate.adoptBase() } }
    }

    /// A platform's accounts move together: each platform takes the place of its first card.
    static func platformOrder(of entries: [AccountCardEntry]) -> [MusicProvider] {
        var order: [MusicProvider] = []
        for provider in entries.map(\.provider) where !order.contains(provider) { order.append(provider) }
        return order
    }

    @ViewBuilder
    private func card(_ entry: AccountCardEntry) -> some View {
        switch entry {
        case .account(let item): accountCard(item, entry: entry)
        case .guest(let provider): guestCard(provider, entry: entry)
        }
    }

    private func accountCard(_ item: MusicAccount, entry: AccountCardEntry) -> some View {
        let isOn = aggregate.isUsing(item)
        let identity = AccountCardIdentity(item)
        return cardButton(identity, isOn: isOn, entry: entry) { toggle(item) }
            #if os(iOS)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if !isReordering {
                    Button("移除", role: .destructive) { presentation.pendingRemoval = item }
                }
            }
            #endif
            .contextMenu(isReordering ? nil : ContextMenu {
                Button(isOn ? "关闭账号" : "启用账号", systemImage: isOn ? "minus" : "checkmark") { toggle(item) }
                moveButtons(item.provider)
                Button("移除账号", systemImage: "minus.circle", role: .destructive) { presentation.pendingRemoval = item }
            })
            .accessibilityValue(isOn ? "已启用" : "已关闭")
            .accessibilityHint(isReordering ? "使用操作调整顺序" : isOn ? "轻点关闭此账号" : "轻点启用此账号")
            .accessibilityAction(named: "移除账号") { presentation.pendingRemoval = item }
    }

    /// A card for a platform with no account: tapping it switches guest browsing on or off.
    private func guestCard(_ provider: MusicProvider, entry: AccountCardEntry) -> some View {
        let isOn = aggregate.isUsingGuest(provider)
        return cardButton(.guest(provider), isOn: isOn, entry: entry) { aggregate.toggleGuest(provider) }
            .contextMenu(isReordering ? nil : ContextMenu {
                Button(isOn ? "关闭平台" : "启用平台", systemImage: isOn ? "minus" : "checkmark") { aggregate.toggleGuest(provider) }
                if provider.supports(.login) {
                    Button("登录\(provider.name)", systemImage: "person.badge.plus") { presentation.addingProvider = provider }
                }
                moveButtons(provider)
            })
            .accessibilityValue(isOn ? "已启用" : "已关闭")
            .accessibilityHint(isReordering ? "使用操作调整顺序" : isOn ? "轻点关闭此平台" : "轻点以游客身份启用此平台")
            .accessibilityActions {
                if provider.supports(.login) { Button("登录\(provider.name)") { presentation.addingProvider = provider } }
            }
    }

    /// While reordering, a tap does nothing and a drag anywhere on the row moves it.
    private func cardButton(_ identity: AccountCardIdentity, isOn: Bool, entry: AccountCardEntry,
                            action: @escaping () -> Void) -> some View {
        Button { if !isReordering { action() } } label: {
            AccountSettingsRow(identity: identity, isOn: isOn, isReordering: showsOwnGrip)
        }
        .buttonStyle(.plain)
        .opacity(dragging == entry.id ? 0.7 : 1)
        .zIndex(dragging == entry.id ? 1 : 0)
        #if os(macOS)
        .highPriorityGesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in reorder(entry, by: value.translation.height) }
                .onEnded { _ in
                    dragging = nil
                    dragStart = nil
                },
            including: isReordering ? .all : .subviews
        )
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(identity.accessibilityText)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction(named: "上移") { move(entry.provider, by: -1) }
        .accessibilityAction(named: "下移") { move(entry.provider, by: 1) }
    }

    @ViewBuilder
    private func moveButtons(_ provider: MusicProvider) -> some View {
        if let index = aggregate.order.firstIndex(of: provider) {
            if index > 0 {
                Button("上移", systemImage: "arrow.up") { move(provider, by: -1) }
            }
            if index < aggregate.order.count - 1 {
                Button("下移", systemImage: "arrow.down") { move(provider, by: 1) }
            }
        }
    }

    private func move(_ provider: MusicProvider, by offset: Int) {
        guard let index = aggregate.order.firstIndex(of: provider) else { return }
        let target = min(max(index + offset, 0), aggregate.order.count - 1)
        guard target != index else { return }
        var order = aggregate.order
        order.swapAt(index, target)
        withAnimation(.easeInOut(duration: 0.2)) { aggregate.setOrder(order) }
        if !isReordering { Task { await aggregate.adoptBase() } }
    }

    /// Moves the card one place per card height dragged, counted from where
    /// the drag began; a platform's accounts move together.
    private func reorder(_ entry: AccountCardEntry, by translation: CGFloat) {
        var entries = AccountCardEntry.all
        guard let current = entries.firstIndex(of: entry) else { return }
        if dragging != entry.id || dragStart == nil {
            dragging = entry.id
            dragStart = current
        }
        guard let start = dragStart else { return }
        let target = min(max(start + Int((translation / Self.rowStep).rounded()), 0), entries.count - 1)
        guard target != current else { return }
        let moved = entries.remove(at: current)
        entries.insert(moved, at: target)
        withAnimation(.easeInOut(duration: 0.15)) { aggregate.setOrder(Self.platformOrder(of: entries)) }
    }

    /// macOS has no List edit mode: the card shows its own grip and the whole card drags.
    private var showsOwnGrip: Bool {
        #if os(macOS)
        isReordering
        #else
        false
        #endif
    }

    private func toggle(_ item: MusicAccount) {
        Task { await perform { try await aggregate.toggle(item) } }
    }

    /// The label spans the row so the whole row, not just its text, is tappable.
    private func actionLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }

    private func perform(_ action: () async throws -> Void) async {
        do { try await action() } catch { presentation.errorMessage = error.localizedDescription }
    }
}

/// Clean grouped-list row for a saved account or signed-out platform in Settings.
private struct AccountSettingsRow: View {
    let identity: AccountCardIdentity
    let isOn: Bool
    var isReordering = false

    private static let avatarSize: CGFloat = 38

    var body: some View {
        HStack(spacing: 12) {
            avatar
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(identity.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(isOn ? .primary : .secondary)
                        .lineLimit(1)
                    if !identity.isGuest {
                        AccountValidityBadge(status: identity.validity)
                    }
                }
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if isReordering {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(isOn ? Theme.accent : Color.secondary.opacity(0.35))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        if identity.isGuest { return String(localized: "未登录") }
        return [identity.nickname, identity.membership].compactMap { $0 }.joined(separator: " · ")
    }

    private var avatar: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if identity.isGuest {
                    ZStack {
                        Circle().fill(Color.secondary.opacity(0.12))
                        Image(systemName: "person.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    CachedAsyncImage(url: identity.avatarURL.flatMap { $0.isEmpty ? nil : URL(string: $0) }) {
                        ZStack {
                            Circle().fill(platformTint.opacity(0.16))
                            Text(String(identity.nickname.prefix(1)))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(platformTint)
                        }
                    }
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                }
            }
            .frame(width: Self.avatarSize, height: Self.avatarSize)

            PlatformMark(provider: identity.provider, size: 10)
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(platformTint, in: Circle())
                .overlay(Circle().strokeBorder(badgeBorderColor, lineWidth: 1.5))
                .offset(x: 2, y: 2)
        }
        .opacity(isOn ? 1 : 0.65)
    }

    private var platformTint: Color {
        identity.provider.palette.first ?? Theme.accent
    }

    private var badgeBorderColor: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }
}

/// Whether the saved login still works on its platform: green valid, red expired,
/// gray while checking or when the platform cannot tell.
struct AccountValidityBadge: View {
    let status: MusicAccountValidity

    var body: some View {
        StatusDot(color: color, isChecking: status == .checking, help: status.rawValue,
                  accessibilityLabel: "登录状态：\(status.rawValue)")
    }

    private var color: Color {
        switch status {
        case .valid: return .green
        case .invalid: return .red
        case .checking, .unknown: return .gray
        }
    }
}

/// An 8 pt status dot that breathes while a check runs.
struct StatusDot: View {
    let color: Color
    var isChecking = false
    let help: String
    let accessibilityLabel: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The timeline is paused unless the dot is breathing.
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isPulsing)) { context in
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .opacity(opacity(at: context.date))
        }
        .frame(width: 8, height: 8)
        .animation(.easeInOut(duration: 0.25), value: color)
        .animation(.easeInOut(duration: 0.25), value: isChecking)
        .help(help)
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
    }

    private var isPulsing: Bool { isChecking && !reduceMotion }

    private func opacity(at date: Date) -> Double {
        guard isChecking else { return 1 }
        guard isPulsing else { return 0.5 }
        let phase = (sin(date.timeIntervalSinceReferenceDate * .pi / 0.75) + 1) / 2
        return 0.25 + 0.55 * phase
    }
}

/// macOS Forms draw Buttons bordered with their own icon metrics; render all account actions through one button style
/// and one label layout so icons share a column and titles line up.
struct AccountActionStyle: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content
        .buttonStyle(.plain)
        .labelStyle(AccountActionLabelStyle())
        .foregroundStyle(Theme.accent)
        .tint(Theme.accent)
        #else
        content
        #endif
    }
}

#if os(macOS)
private struct AccountActionLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
                .frame(width: 20, alignment: .center)
            configuration.title
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}
#endif

/// Apply to the settings Form, not to a Section, so presentations survive List updates.
struct MusicAccountsPresenter: ViewModifier {
    @ObservedObject var presentation: MusicAccountsPresentation
    @ObservedObject private var manager = MusicAccountManager.shared

    func body(content: Content) -> some View {
        content
            .sheet(item: $presentation.addingProvider) { LoginSheet(addingProvider: $0) }
            .alert("账号操作失败", isPresented: Binding(get: { presentation.errorMessage != nil }, set: { if !$0 { presentation.errorMessage = nil } })) {
                Button("好", role: .cancel) { presentation.errorMessage = nil }
            } message: { Text(presentation.errorMessage ?? "") }
            .confirmationDialog("移除此账号？", isPresented: Binding(get: { presentation.pendingRemoval != nil }, set: { if !$0 { presentation.pendingRemoval = nil } }), titleVisibility: .visible) {
                if let item = presentation.pendingRemoval {
                    Button("移除账号", role: .destructive) {
                        Task {
                            do { try await manager.remove(item) } catch { presentation.errorMessage = error.localizedDescription }
                            presentation.pendingRemoval = nil
                        }
                    }
                }
                Button("取消", role: .cancel) { presentation.pendingRemoval = nil }
            } message: { Text("移除本机保存的登录凭证，之后可以重新登录。") }
    }
}

/// One QR login for every platform: a switcher on top, the selected platform's code below.
struct LoginSheet: View {
    /// Set when adding an account from account management: scan for this platform without switching to it.
    var addingProvider: MusicProvider? = nil
    @EnvironmentObject private var account: AccountStore
    // Shared instance: the macOS Settings scene presents this sheet outside the main window's environment.
    @ObservedObject private var toasts = ToastCenter.shared
    @Environment(\.dismiss) private var dismiss
    @State private var isBusy = false

    private var addsAccount: Bool { addingProvider != nil }

    var body: some View {
        VStack(spacing: Theme.Spacing.section) {
            Text(addsAccount ? "添加音乐平台账号" : "登录音乐平台")
                .font(Theme.Typography.sectionTitle)
                .padding(.top, Theme.Spacing.section)
            PlatformLoginPanel(initialProvider: addingProvider ?? account.provider, addsAccount: addsAccount, isBusy: $isBusy)
            Button("取消") { dismiss() }
                .buttonStyle(.plain).font(Theme.Typography.caption).foregroundStyle(.secondary)
                .padding(.bottom, Theme.Spacing.section).disabled(isBusy)
        }
        .frame(width: 340)
        .interactiveDismissDisabled(isBusy)
        .overlay(alignment: .top) {
            if let toast = toasts.current { ToastView(toast: toast).padding(.top, Theme.Spacing.small) }
        }
    }
}

/// The platform switcher and the selected platform's QR, shared by the login sheet and onboarding.
struct PlatformLoginPanel: View {
    let initialProvider: MusicProvider
    var addsAccount: Bool
    @Binding var isBusy: Bool
    /// Called once the account is saved; nil dismisses the presenting sheet.
    var onDone: (() -> Void)? = nil
    @State private var selection: MusicProvider?

    private var provider: MusicProvider { selection ?? initialProvider }

    var body: some View {
        let loginProviders = MusicProvider.allCases.filter { $0.supports(.login) }
        VStack(spacing: Theme.Spacing.section) {
            if loginProviders.isEmpty {
                EmptyStateView(
                    icon: "puzzlepiece.extension",
                    title: "暂无支持登录的插件",
                    subtitle: "所有音乐平台账号均通过插件管理，请先在「设置 › 插件」安装插件。"
                )
                .padding(.horizontal)
            } else {
                switcher
                Group {
                    if !provider.isBuiltIn {
                        PluginLoginSheet(provider: provider, addsAccount: addsAccount, isBusy: $isBusy, onDone: onDone)
                    } else if provider == .netease {
                        NeteaseLoginSheet(addsAccount: addsAccount, isBusy: $isBusy, onDone: onDone)
                    } else {
                        PlatformLoginSheet(provider: provider, addsAccount: addsAccount, isBusy: $isBusy, onDone: onDone)
                    }
                }
                // A fresh view per platform, so leaving one cancels its QR and polling.
                .id(provider)
            }
        }
    }

    private var switcher: some View {
        HStack(spacing: 4) {
            ForEach(MusicProvider.allCases.filter { $0.supports(.login) }) { item in
                let selected = item == provider
                Button {
                    guard item != provider else { return }
                    isBusy = false
                    selection = item
                } label: {
                    VStack(spacing: 4) {
                        PlatformMark(provider: item, size: 22)
                        Text(Self.shortName(item)).font(.caption2.weight(selected ? .semibold : .regular)).lineLimit(1)
                    }
                    .foregroundStyle(selected ? Theme.accent : .secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? Theme.accent.opacity(0.12) : .clear))
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal)
        .disabled(isBusy)
    }

    private static func shortName(_ provider: MusicProvider) -> String {
        switch provider {
        case .netease: return "网易云"
        case .qq: return "QQ 音乐"
        case .kugou: return "酷狗"
        case .qishui: return "汽水"
        case .bilibili: return "B站"
        case .bodian: return "波点"
        default: return PluginSourceDirectory.shared.descriptor(for: provider)?.shortName ?? provider.name
        }
    }
}
