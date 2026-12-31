#if os(iOS)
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
    enum Target { case accounts }
    static let shared = SettingsReordering()
    @Published var target: Target?
}

struct MusicAccountsSection: View {
    @ObservedObject private var manager = MusicAccountManager.shared
    @ObservedObject private var aggregate = AggregateMode.shared
    @ObservedObject var presentation: MusicAccountsPresentation
    @ObservedObject private var reordering = SettingsReordering.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                    Text("尚未安装音乐平台插件。所有账户均通过插件管理。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    NavigationLink {
                        PluginsView()
                    } label: {
                        Label("打开插件", systemImage: "puzzlepiece.extension")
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
                Text("账户")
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
            if isReordering { Text("拖动以调整平台顺序，同一平台的账户会一并移动。") }
        }
        .task(id: "\(manager.currentID ?? "guest")|\(manager.accounts.map { "\($0.id):\($0.credentials.hashValue)" }.sorted().joined(separator: "|"))") {
            do { try manager.rememberCurrent() } catch { presentation.errorMessage = error.localizedDescription }
            await manager.refreshMemberships()
        }
        .animation(reduceMotion ? nil : AppAnimation.standard, value: AccountCardEntry.all.map(\.id))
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
                        actionLabel("登录账户", systemImage: "person.badge.plus")
                    }
                    .modifier(AccountActionStyle())
                    .disabled(manager.isSwitching)
                }
                #if os(iOS)
                if UIDevice.current.userInterfaceIdiom == .phone,
                   !manager.accounts.isEmpty {
                    Button {
                        Task { await syncAccountsToWatch() }
                    } label: {
                        HStack {
                            actionLabel(isSyncingWatchAccounts ? "正在同步…" : "同步至 Apple Watch", systemImage: "applewatch")
                            if isSyncingWatchAccounts {
                                ProgressView()
                                    .controlSize(.small)
                                    .transition(.opacity)
                            }
                        }
                        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: isSyncingWatchAccounts)
                    }
                    .modifier(AccountActionStyle())
                    .disabled(manager.isSwitching || isSyncingWatchAccounts)
                    .onAppear { WatchCompanionBridge.shared.activate() }

                    if let watchAccountSyncStatus {
                        Text(watchAccountSyncStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .transition(.opacity)
                    }
                }
                #endif
            }
            if manager.isSwitching {
                ProgressView("正在更新账户…")
                    .transition(.opacity)
            }
        } footer: {
            Text("轻点以启用或停用平台：已登录的平台将汇总播放列表与主页推荐，未登录的平台将以游客身份汇总主页与浏览内容；搜索始终涵盖全部平台，无需登录。平台顺序决定主页与资料库中播放列表的排列顺序；播放时优先使用排名靠前且包含该歌曲的平台。\(Self.reorderHint)每个平台同时仅启用一个账户，\(Self.menuHint)可移除账户。")
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: watchAccountSyncStatus)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: manager.isSwitching)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: isSyncingWatchAccounts)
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
                ? "Apple Watch 已保存 \(result.count) 个平台账户"
                : "已排队同步 \(result.count) 个平台账户，等待 Apple Watch 接收"
        } catch {
            presentation.errorMessage = error.localizedDescription
        }
    }
    #endif

    #if os(iOS)
    private static let reorderHint = "按住拖动可调整顺序。"
    private static let menuHint = "按住或向左轻扫"
    #else
    private static let reorderHint = "点按“排序”以调整。"
    private static let menuHint = "右键点按"
    #endif

    private func setReordering(_ on: Bool) {
        withAnimation(reduceMotion ? nil : AppAnimation.standard) {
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
                Button(isOn ? "停用账户" : "启用账户", systemImage: isOn ? "minus" : "checkmark") { toggle(item) }
                moveButtons(item.provider)
                Button("移除账户", systemImage: "minus.circle", role: .destructive) { presentation.pendingRemoval = item }
            })
            .accessibilityValue(isOn ? "已启用" : "已停用")
            .accessibilityHint(isReordering ? "使用操作调整顺序" : isOn ? "停用此账户" : "启用此账户")
            .accessibilityAction(named: "移除账户") { presentation.pendingRemoval = item }
    }

    /// A card for a platform with no account: tapping it switches guest browsing on or off.
    private func guestCard(_ provider: MusicProvider, entry: AccountCardEntry) -> some View {
        let isOn = aggregate.isUsingGuest(provider)
        return cardButton(.guest(provider), isOn: isOn, entry: entry) { aggregate.toggleGuest(provider) }
            .contextMenu(isReordering ? nil : ContextMenu {
                Button(isOn ? "停用平台" : "启用平台", systemImage: isOn ? "minus" : "checkmark") { aggregate.toggleGuest(provider) }
                if provider.supports(.login) {
                    Button("登录\(provider.name)", systemImage: "person.badge.plus") { presentation.addingProvider = provider }
                }
                moveButtons(provider)
            })
            .accessibilityValue(isOn ? "已启用" : "已停用")
            .accessibilityHint(isReordering ? "使用操作调整顺序" : isOn ? "停用此平台" : "以游客身份启用此平台")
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
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { aggregate.setOrder(order) }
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
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) { aggregate.setOrder(Self.platformOrder(of: entries)) }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let avatarSize: CGFloat = 38

    var body: some View {
        HStack(spacing: 12) {
            avatar
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(identity.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(isOn ? .primary : .secondary)
                        .animation(reduceMotion ? nil : AppAnimation.standard, value: isOn)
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
            ZStack {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .opacity(isReordering ? 1 : 0)
                SelectionCheckmarkIcon(isSelected: isOn, size: 22, unselectedColor: Color.secondary.opacity(0.35))
                    .opacity(isReordering ? 0 : 1)
            }
            .frame(width: 24, height: 24)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isReordering)
            .accessibilityHidden(true)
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
        .animation(reduceMotion ? nil : AppAnimation.standard, value: isOn)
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
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: color)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: isChecking)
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
            .alert("无法完成账户操作", isPresented: Binding(get: { presentation.errorMessage != nil }, set: { if !$0 { presentation.errorMessage = nil } })) {
                Button("好", role: .cancel) { presentation.errorMessage = nil }
            } message: { Text(presentation.errorMessage ?? "") }
            .confirmationDialog("要移除此账户吗？", isPresented: Binding(get: { presentation.pendingRemoval != nil }, set: { if !$0 { presentation.pendingRemoval = nil } }), titleVisibility: .visible) {
                if let item = presentation.pendingRemoval {
                    Button("移除账户", role: .destructive) {
                        Task {
                            do { try await manager.remove(item) } catch { presentation.errorMessage = error.localizedDescription }
                            presentation.pendingRemoval = nil
                        }
                    }
                }
                Button("取消", role: .cancel) { presentation.pendingRemoval = nil }
            } message: { Text("将移除本机保存的登录凭据，之后可重新登录。") }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isBusy = false

    private var addsAccount: Bool { addingProvider != nil }

    var body: some View {
        let preferred = addingProvider ?? account.provider
        let loginProviders = MusicProvider.allCases.filter { $0.supports(.login) }
        let initial = loginProviders.contains(preferred) ? preferred : (loginProviders.first ?? preferred)
        VStack(spacing: Theme.Spacing.section) {
            Text(addsAccount ? "添加音乐平台账户" : "登录音乐平台")
                .font(Theme.Typography.sectionTitle)
                .padding(.top, Theme.Spacing.section)
            PlatformLoginPanel(initialProvider: initial, addsAccount: addsAccount, isBusy: $isBusy)
            Button("取消") { dismiss() }
                .buttonStyle(.pressable).font(Theme.Typography.caption).foregroundStyle(.secondary)
                .padding(.bottom, Theme.Spacing.section).disabled(isBusy)
        }
        .frame(width: 340)
        .interactiveDismissDisabled(isBusy)
        .overlay(alignment: .top) {
            ZStack {
                if let toast = toasts.current {
                    ToastView(toast: toast)
                        .padding(.top, Theme.Spacing.small)
                        .id(toast.id)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.snappy, value: toasts.current?.id)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func resolvedProvider(in loginProviders: [MusicProvider]) -> MusicProvider {
        let candidate = selection ?? initialProvider
        return loginProviders.contains(candidate) ? candidate : (loginProviders.first ?? candidate)
    }

    var body: some View {
        let loginProviders = MusicProvider.allCases.filter { $0.supports(.login) }
        let provider = resolvedProvider(in: loginProviders)
        VStack(spacing: Theme.Spacing.section) {
            if loginProviders.isEmpty {
                EmptyStateView(
                    icon: "puzzlepiece.extension",
                    title: "无支持登录的插件",
                    subtitle: "所有音乐平台账户均通过插件管理。请先在“设置”>“插件”中安装插件。"
                )
                .padding(.horizontal)
            } else {
                switcher(in: loginProviders, selected: provider)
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
                .transition(.opacity)
                .contentCrossfade(on: provider)
            }
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: provider)
    }

    private func switcher(in loginProviders: [MusicProvider], selected provider: MusicProvider) -> some View {
        HStack(spacing: 4) {
            ForEach(loginProviders) { item in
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
                .buttonStyle(.pressable)
                .accessibilityLabel(item.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.snappy, value: provider)
        .padding(.horizontal)
        .disabled(isBusy)
    }

    private static func shortName(_ provider: MusicProvider) -> String {
        switch provider {
        case .netease: return "网易云"
        case .qq: return "QQ 音乐"
        case .kugou: return "酷狗"
        case .qishui: return "汽水"
        case .bilibili: return "B 站"
        case .bodian: return "波点"
        default: return PluginSourceDirectory.shared.descriptor(for: provider)?.shortName ?? provider.name
        }
    }
}
#endif
