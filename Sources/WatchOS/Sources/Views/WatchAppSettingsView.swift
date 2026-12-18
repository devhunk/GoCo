import GoCoMusicKit
import SwiftUI

/// The app's own settings, on the last page of the front screen: which
/// platform accounts the watch holds, how it syncs, and how much storage it
/// may use. What plays next and where it plays stays on the player's own page.
struct WatchAppSettingsView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var accountStore: WatchAccountStore
    @EnvironmentObject private var companionClient: WatchCompanionClient
    @EnvironmentObject private var offlineManager: WatchOfflineManager

    @State private var isSyncingIPhone = false
    @State private var showRemoveConfirm = false
    @State private var accountError: String?
    @State private var hapticTrigger = 0
    /// The five platform rows are detail, not a landing row: they stay folded
    /// until the user opens them.
    @State private var isAccountsExpanded = false

    private var quotaFraction: Double? {
        guard let maxBytes = offlineManager.config.storageLimit.maxBytes, maxBytes > 0 else { return nil }
        return min(max(Double(offlineManager.usedBytes) / Double(maxBytes), 0), 1)
    }

    var body: some View {
        List {
            accountsSection
            syncSection
            storageSection
        }
        .watchLibraryBackground()
        .navigationTitle("设置")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
        .onAppear {
            companionClient.refreshSessionState()
        }
        .confirmationDialog("移除手表上的全部账号？", isPresented: $showRemoveConfirm, titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                hapticTrigger += 1
                do {
                    try accountStore.removeAllAccounts()
                    coordinator.stop()
                    accountError = nil
                } catch {
                    accountError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Platform Accounts

    private var accountsSection: some View {
        Section {
            Button {
                hapticTrigger += 1
                isAccountsExpanded.toggle()
            } label: {
                HStack {
                    Label {
                        Text("平台账号")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    } icon: {
                        Image(systemName: "person.crop.circle")
                            .foregroundStyle(WatchTheme.accent)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 4)
                    Text("\(accountStore.signedInProviders.count)/\(max(accountStore.providerOrder.count, 1))")
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: isAccountsExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(WatchTheme.secondaryText)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("平台账号，已登录 \(accountStore.signedInProviders.count) 个")
            .accessibilityValue(isAccountsExpanded ? "已展开" : "已折叠")
            .accessibilityHint("在 iPhone 的 GoCo 设置中登录和管理平台账号")

            if isAccountsExpanded {
                ForEach(accountStore.providerOrder) { provider in
                    let account = accountStore.accounts.first(where: { $0.provider == provider })
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(provider.name)
                                .font(.subheadline.weight(.semibold))
                            Text(account?.nickname ?? "未登录")
                                .font(.caption2)
                                .foregroundStyle(account != nil ? WatchTheme.accent : WatchTheme.secondaryText)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                        Image(systemName: account != nil ? "checkmark.circle.fill" : "circle")
                            .font(.caption)
                            .foregroundStyle(account != nil ? WatchTheme.connected : WatchTheme.secondaryText.opacity(0.50))
                            .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(provider.name)，\(account.map { "已登录 \($0.nickname)" } ?? "未登录")")
                }

                if !accountStore.accounts.isEmpty {
                    Button("移除手表全部账号", role: .destructive) {
                        showRemoveConfirm = true
                    }
                }
            }
        }
    }

    // MARK: - Sync

    private var syncSection: some View {
        Section("同步") {
            HStack {
                Label(
                    "iPhone",
                    systemImage: companionClient.isReachable
                        ? "iphone.radiowaves.left.and.right"
                        : "iphone.slash"
                )
                Spacer()
                Text(companionClient.isReachable ? "已连接" : (companionClient.isActivated ? "待机" : "未激活"))
                    .font(.caption2)
                    .foregroundStyle(companionClient.isReachable ? WatchTheme.connected : WatchTheme.secondaryText)
            }
            .accessibilityElement(children: .combine)

            Button {
                hapticTrigger += 1
                isSyncingIPhone = true
                Task {
                    defer { isSyncingIPhone = false }
                    await companionClient.requestAccountSync()
                }
            } label: {
                HStack {
                    Label("从 iPhone 同步账号", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    if isSyncingIPhone { ProgressView() }
                }
            }
            .disabled(isSyncingIPhone)
            .accessibilityHint("通过 WatchConnectivity 从 iPhone 拉取全部平台账号")

            if CloudSyncEngine.shared.isEnabled && offlineManager.config.iCloudAutoSyncEnabled {
                Button {
                    hapticTrigger += 1
                    Task { await accountStore.syncFromCloud() }
                } label: {
                    HStack {
                        Label("从 iCloud 同步", systemImage: "icloud.and.arrow.down")
                        Spacer()
                        if accountStore.isSyncing { ProgressView() }
                    }
                }
                .disabled(accountStore.isSyncing)
            }

            if let message = accountError ?? companionClient.lastAccountSyncError ?? accountStore.statusMessage {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
        }
    }

    // MARK: - Offline Storage

    private var storageSection: some View {
        Section("离线存储") {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("已用空间")
                        .font(.caption)
                    Spacer()
                    Text(WatchFormatters.byteCount(offlineManager.usedBytes))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(WatchTheme.accent)
                }

                if let quotaFraction {
                    ProgressView(value: quotaFraction)
                        .tint(WatchTheme.accent)
                }

                Text("共 \(offlineManager.items.count) 首 · 上限 \(offlineManager.config.storageLimit.displayName)")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("离线存储已用 \(WatchFormatters.byteCount(offlineManager.usedBytes))，共 \(offlineManager.items.count) 首，配额上限 \(offlineManager.config.storageLimit.displayName)")

            Picker(
                "存储上限",
                selection: Binding(
                    get: { offlineManager.config.storageLimit },
                    set: { newLimit in
                        hapticTrigger += 1
                        Task { await offlineManager.updateStorageLimit(newLimit) }
                    }
                )
            ) {
                ForEach(WatchStorageLimit.allCases) { limit in
                    Text(limit.displayName).tag(limit)
                }
            }
            .pickerStyle(.navigationLink)
            .accessibilityLabel("存储配额上限")
            .accessibilityValue(offlineManager.config.storageLimit.displayName)
        }
    }
}
