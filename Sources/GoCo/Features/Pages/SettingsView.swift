#if os(iOS)
import GoCoMusicKit
import SwiftUI

struct SettingsView: View {
    var usesSharedDestinations: Bool = false
    @EnvironmentObject private var settings: SettingsManager
    @AppStorage(HapticFeedbackPreference.key) private var hapticsEnabled = true
    @EnvironmentObject private var account: AccountStore
    @StateObject private var accountsPresentation = MusicAccountsPresentation()
    @Environment(\.openDestination) private var openDestination
    @Environment(\.openGuideTab) private var openGuideTab
    @Environment(\.openGuideDestination) private var openGuideDestination
    @StateObject private var storageModel = StorageSpaceModel()
    private enum ActiveSheet: Identifiable {
        case guide
        case update(AppReleaseInfo)

        var id: String {
            switch self {
            case .guide: return "guide"
            case .update(let release): return "update-\(release.version)"
            }
        }
    }
    @State private var activeSheet: ActiveSheet?
    @State private var pendingGuideAction: (() -> Void)?
    @State private var scrollToAccountsTrigger = 0
    @State private var didDeferLaunchUpdate = false
    @StateObject private var fileImporter = FilePicker()
    /// Edit mode for the whole Form; used by the accounts section to reorder.
    @State private var editMode: EditMode = .inactive

    /// iPhone presents settings in a sheet with its own stack; Mac and iPad
    /// show them in the main content column and push shared destinations.
    private enum SettingsPage: Hashable {
        case licenses
        case about
        case runLog
        case feedback
        #if os(iOS)
        case storageSpace
        case watchSync
        case sponsor
        #endif
    }

    private var usesMainColumn: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        true
        #endif
    }

    private enum ScrollAnchor {
        static let top = "settings.top"
    }

    @ObservedObject private var updateManager = AppUpdateManager.shared
    @ObservedObject private var sponsor = SponsorEntitlementManager.shared
    @State private var manualCheckMessage: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Login sheets hang off this plain container, not the Form:
        // a sheet on the Form is rebuilt when iOS snapshots the app on the way to
        // the background, which reset a QR login the user was scanning elsewhere.
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                settingsForm
                    .accessibilityIdentifier("settingsForm")
            }
            .onChange(of: scrollToAccountsTrigger) { _ in
                withAnimation(reduceMotion ? nil : AppAnimation.standard) {
                    proxy.scrollTo(ScrollAnchor.top, anchor: .top)
                }
            }
        }
        .modifier(MusicAccountsPresenter(presentation: accountsPresentation))
    }

    private var settingsForm: some View {
        Form {
            Group {
                if let reminder = sponsor.reminderMessage {
                    Section {
                        NavigationLink(value: SettingsPage.sponsor) {
                            SponsorReminderBanner(
                                message: reminder,
                                isWarning: sponsor.clockTampered || sponsor.status == .offlineExpired
                            )
                        }
                        .pageFormNavigationRow()
                        .accessibilityIdentifier("settings.sponsorReminder")
                    }
                    .transition(.opacity)
                }

                MusicAccountsSection(presentation: accountsPresentation)
                    .id(ScrollAnchor.top)

                Section("通用") {
                    Picker("外观", selection: $settings.appearance) {
                        ForEach(AppAppearance.allCases) { appearance in
                            Text(appearance.displayName).tag(appearance)
                        }
                    }
                    .onChange(of: settings.appearance) { _ in AppHaptics.selection() }
                    if UIDevice.current.userInterfaceIdiom == .phone {
                        Toggle("触感反馈", isOn: $hapticsEnabled)
                            .accessibilityIdentifier("settings.haptics")
                            .onChange(of: hapticsEnabled) { _ in AppHaptics.selection() }
                    }
                    Toggle(isOn: $settings.keepNowPlayingAwake) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            Text("播放页常亮")
                            Text("停留在播放页时屏幕不会自动锁定")
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("播放页常亮")
                    .accessibilityHint("防止屏幕在播放页自动锁定")
                    .onChange(of: settings.keepNowPlayingAwake) { _ in AppHaptics.selection() }
                    Toggle(isOn: $settings.mixWithOtherApps) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            Text("允许与其他应用同时播放")
                            Text("锁定屏幕、控制中心和车载系统将不显示当前歌曲")
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("允许与其他应用同时播放")
                    .accessibilityHint("允许与其他 App 同时播放音频")
                    .onChange(of: settings.mixWithOtherApps) { _ in AppHaptics.selection() }
                }

                Section("音乐与同步") {
                    NavigationLink {
                        PluginsView()
                    } label: {
                        PluginSettingsLabel()
                    }
                    .accessibilityIdentifier("settings.plugins")

                    if UIDevice.current.userInterfaceIdiom == .phone {
                        if usesSharedDestinations {
                            NavigationLink(value: Destination.watchSync) {
                                Label("Apple Watch 同步", systemImage: "applewatch")
                            }
                            .pageFormNavigationRow()
                        } else {
                            NavigationLink(value: SettingsPage.watchSync) {
                                Label("Apple Watch 同步", systemImage: "applewatch")
                            }
                            .pageFormNavigationRow()
                        }
                    }
                }

                if account.provider.isBuiltInNetease {
                    SyncSettingsSection()
                }

                Section("存储与诊断") {
                    if usesMainColumn || usesSharedDestinations {
                        NavigationLink(value: Destination.storageSpace) {
                            storageNavigationLabel
                        }
                        .pageFormNavigationRow()
                        .accessibilityIdentifier("settingsStorageLink")
                    } else {
                        NavigationLink(value: SettingsPage.storageSpace) {
                            storageNavigationLabel
                        }
                        .pageFormNavigationRow()
                        .accessibilityIdentifier("settingsStorageLink")
                    }
                    if usesSharedDestinations {
                        NavigationLink(value: Destination.runLog) {
                            Label("运行日志", systemImage: "doc.text.magnifyingglass")
                        }
                        .pageFormNavigationRow()
                    } else {
                        NavigationLink(value: SettingsPage.runLog) {
                            Label("运行日志", systemImage: "doc.text.magnifyingglass")
                        }
                        .pageFormNavigationRow()
                    }
                }

                Section("支持") {
                    NavigationLink(value: SettingsPage.sponsor) {
                        HStack(spacing: 12) {
                            Label("赞助权益", systemImage: "checkmark.seal")
                            Spacer(minLength: 8)
                            Text(SponsorStatusPresentation.label(
                                for: sponsor.status,
                                daysRemaining: sponsor.daysRemaining,
                                trialDays: max(1, sponsor.config.newUserTrialDays),
                                clockTampered: sponsor.clockTampered
                            ))
                            .font(.subheadline)
                            .foregroundStyle(SponsorStatusPresentation.color(for: sponsor.status, clockTampered: sponsor.clockTampered))
                        }
                    }
                    .pageFormNavigationRow()
                    .accessibilityIdentifier("settings.sponsor")

                    if usesSharedDestinations {
                        NavigationLink(value: Destination.feedback) {
                            Label("问题反馈", systemImage: "exclamationmark.bubble")
                        }
                        .pageFormNavigationRow()
                        .accessibilityIdentifier("settings.feedback")
                    } else {
                        NavigationLink(value: SettingsPage.feedback) {
                            Label("问题反馈", systemImage: "exclamationmark.bubble")
                        }
                        .pageFormNavigationRow()
                        .accessibilityIdentifier("settings.feedback")
                    }

                    Button {
                        AppHaptics.lightImpact()
                        manualCheckMessage = nil
                        Task {
                            let outcome = await updateManager.checkManually()
                            switch outcome {
                            case .updateAvailable(let release):
                                manualCheckMessage = nil
                                activeSheet = .update(release)
                            case .upToDate:
                                manualCheckMessage = String(localized: "当前已是最新版本（\(info.version)）")
                            case .failed(let message):
                                manualCheckMessage = message
                            }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if updateManager.isChecking {
                                ProgressView()
                                    .controlSize(.small)
                                    .transition(.opacity)
                            } else if let update = updateManager.availableUpdate {
                                Text("新版本 \(update.version)")
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.accent)
                                    .monospacedDigit()
                                    .transition(.opacity)
                            }
                        }
                        .contentShape(Rectangle())
                        .animation(reduceMotion ? nil : AppAnimation.quick, value: updateManager.isChecking)
                        .animation(reduceMotion ? nil : AppAnimation.quick, value: updateManager.availableUpdate?.version)
                    }
                    .disabled(updateManager.isChecking)
                    .accessibilityIdentifier("about.checkUpdates")

                    if updateManager.isChecking || manualCheckMessage != nil {
                        HStack(spacing: 6) {
                            if updateManager.isChecking {
                                ProgressView()
                                    .controlSize(.small)
                                    .transition(.opacity)
                            }
                            Text(updateManager.isChecking ? "正在检查更新…" : (manualCheckMessage ?? ""))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .contentTransition(reduceMotion ? .identity : .opacity)
                        }
                        .accessibilityIdentifier("about.updateStatus")
                        .transition(.opacity)
                    }

                    Button {
                        AppHaptics.lightImpact()
                        activeSheet = .guide
                    } label: {
                        Label("使用指南", systemImage: "sparkles.rectangle.stack")
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("about.guide")

                    if usesSharedDestinations {
                        NavigationLink(value: Destination.about) {
                            aboutLabel
                        }
                        .pageFormNavigationRow()
                    } else {
                        NavigationLink(value: SettingsPage.about) {
                            aboutLabel
                        }
                        .pageFormNavigationRow()
                    }
                }
            }
            .pageFormRows()
        }
        .animation(reduceMotion ? nil : AppAnimation.standard, value: account.provider.isBuiltInNetease)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: sponsor.reminderMessage)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: sponsor.status)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: updateManager.isChecking)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: manualCheckMessage)
        .pageFormStyle()
        .nativeTabBarScrolling()
        .filePickerHost(fileImporter)
        #if os(iOS)
        // Only while reordering accounts: native grips, as in the play queue.
        .environment(\.editMode, $editMode)
        #endif
        // Leaving settings ends any reordering; the edit mode above resets with the page.
        .onDisappear {
            SettingsReordering.shared.target = nil
            if didDeferLaunchUpdate {
                didDeferLaunchUpdate = false
                AppUpdateManager.shared.endDeferringLaunchPrompt()
            }
        }
        .task { await storageModel.reload() }
        .onAppear {
            if !didDeferLaunchUpdate {
                didDeferLaunchUpdate = true
                AppUpdateManager.shared.beginDeferringLaunchPrompt()
            }
            if usesMainColumn, storageModel.snapshot != nil, !storageModel.isLoading, !storageModel.isClearing {
                Task { await storageModel.reload() }
            }
        }
        .sheet(item: $activeSheet, onDismiss: {
            let action = pendingGuideAction
            pendingGuideAction = nil
            action?()
        }) { sheet in
            switch sheet {
            case .guide:
                OnboardingView(
                    mode: .review,
                    onFinish: { activeSheet = nil },
                    onOpenTab: { tab in
                        pendingGuideAction = { openGuideTab(tab) }
                    },
                    onOpenDestination: { destination in
                        pendingGuideAction = { openGuideDestination(destination) }
                    },
                    onRequestSignIn: {
                        pendingGuideAction = { scrollToAccountsTrigger += 1 }
                    }
                )
            case .update(let release):
                AppUpdateSheetView(
                    release: release,
                    currentVersion: AppUpdateManager.shared.currentVersion,
                    distributionChannel: AppUpdateManager.shared.distributionChannel,
                    onPostpone: { activeSheet = nil },
                    onSkip: {
                        AppUpdateManager.shared.skipVersion(release.version)
                        activeSheet = nil
                    }
                )
            }
        }
        .navigationDestination(for: SettingsPage.self) { page in
            switch page {
            case .licenses:
                OpenSourceLicensesView()
            case .about:
                AboutDetailView(licensesRoute: SettingsPage.licenses)
            case .runLog:
                RunLogView()
            case .feedback:
                GoCoFeedbackView()
            #if os(iOS)
            case .storageSpace:
                StorageSpaceContent(model: storageModel)
            case .watchSync:
                WatchSyncSettingsView()
            case .sponsor:
                SponsorEntitlementView()
            #endif
            }
        }
    }

    private let info = AppAboutInfo()

    private var aboutLabel: some View {
        HStack {
            Label("关于 GoCo", systemImage: "info.circle")
            Spacer(minLength: 8)
            Text(updateManager.availableUpdate.map { "新版本 \($0.version)" } ?? info.version)
                .font(.subheadline)
                .foregroundStyle(updateManager.availableUpdate != nil ? Theme.accent : Color.secondary)
                .contentTransition(reduceMotion ? .identity : .opacity)
                .animation(reduceMotion ? nil : AppAnimation.quick, value: updateManager.availableUpdate?.version)
        }
    }

    #if os(iOS)
    private var storageNavigationLabel: some View {
        HStack {
            Label("存储空间", systemImage: "internaldrive")
            Spacer()
            if let snapshot = storageModel.snapshot {
                Text(ByteCountFormatter.string(fromByteCount: snapshot.appBytes, countStyle: .file))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .transition(.opacity)
            } else if storageModel.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.smooth, value: storageModel.snapshot?.appBytes)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: storageModel.isLoading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: storageModel.snapshot != nil)
    }
    #endif

}

struct PluginSettingsLabel: View {
    @ObservedObject private var manager = PluginManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack {
            Label("插件", systemImage: "puzzlepiece.extension")
            Spacer()
            if !manager.updates.isEmpty {
                Text("\(manager.updates.count) 个可更新")
                    .foregroundStyle(.secondary)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .transition(.opacity)
            } else if !manager.plugins.isEmpty {
                Text("\(manager.plugins.count) 个")
                    .foregroundStyle(.secondary)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: manager.updates.count)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: manager.plugins.count)
    }
}

#endif
