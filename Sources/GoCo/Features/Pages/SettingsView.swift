#if os(iOS)
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var telemetry = TelemetryManager.shared
    @StateObject private var accountsPresentation = MusicAccountsPresentation()
    @Environment(\.openDestination) private var openDestination
    @StateObject private var storageModel = StorageSpaceModel()
    @State private var showsDisclaimer = false
    @State private var showsSponsor = false
    @State private var manualUpdateRelease: AppReleaseInfo?
    @State private var didDeferLaunchUpdate = false
    @StateObject private var fileImporter = FilePicker()
    /// Edit mode for the whole Form; used by the accounts section to reorder.
    @State private var editMode: EditMode = .inactive

    /// iPhone presents settings in a sheet with its own stack; Mac and iPad
    /// show them in the main content column and push shared destinations.
    private enum SettingsPage: Hashable {
        case licenses
        case runLog
        case feedback
        #if os(iOS)
        case storageSpace
        case watchSync
        #endif
    }

    private var usesMainColumn: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        true
        #endif
    }

    var body: some View {
        // Login sheets hang off this plain container, not the Form:
        // a sheet on the Form is rebuilt when iOS snapshots the app on the way to
        // the background, which reset a QR login the user was scanning elsewhere.
        VStack(spacing: 0) {
            settingsForm
                .accessibilityIdentifier("settingsForm")
        }
        .modifier(MusicAccountsPresenter(presentation: accountsPresentation))
    }

    private var settingsForm: some View {
        Form {
            Group {
                Section("插件") {
                    NavigationLink {
                        PluginsView()
                    } label: {
                        PluginSettingsLabel()
                    }
                }

                MusicAccountsSection(presentation: accountsPresentation)

                Section("杂项") {
                    Picker("主题", selection: $settings.appearance) {
                        ForEach(AppAppearance.allCases) { appearance in
                            Text(appearance.displayName).tag(appearance)
                        }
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
                    .accessibilityHint("停留在播放页时屏幕不会自动锁定")
                    Toggle(isOn: $settings.mixWithOtherApps) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            Text("允许与其他应用同时播放")
                            Text("锁屏、控制中心与车载将不显示播放的歌曲")
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("允许与其他应用同时播放")
                    .accessibilityHint("锁屏、控制中心与车载将不显示播放的歌曲")
                }

                Section("存储") {
                    if usesMainColumn {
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
                }

                if UIDevice.current.userInterfaceIdiom == .phone {
                    Section("Apple Watch") {
                        NavigationLink(value: SettingsPage.watchSync) {
                            Label("Apple Watch 同步", systemImage: "applewatch")
                        }
                        .pageFormNavigationRow()
                    }
                }

                Section {
                    NavigationLink(value: SettingsPage.runLog) {
                        Label("运行日志", systemImage: "doc.text.magnifyingglass")
                    }
                    .pageFormNavigationRow()

                    NavigationLink(value: SettingsPage.feedback) {
                        Label("问题反馈", systemImage: "exclamationmark.bubble")
                    }
                    .pageFormNavigationRow()
                    .accessibilityIdentifier("settings.feedback")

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
                        "Debug 联调上报",
                        isOn: Binding(
                            get: { telemetry.isDebugUploadEnabled },
                            set: { telemetry.setDebugUploadEnabled($0) }
                        )
                    )
                    .accessibilityIdentifier("settings.telemetry.debugUpload")

                    Button("立即上报测试") {
                        Task { await telemetry.flushNow() }
                    }
                    .accessibilityIdentifier("settings.telemetry.flushNow")
                    #endif
                } header: {
                    Text("诊断")
                } footer: {
                    Text(TelemetryManager.privacyNoticeSummary)
                }

                if account.provider.isBuiltInNetease { SyncSettingsSection() }

                if usesMainColumn {
                    AboutSections(
                        licensesRoute: Destination.openSourceLicenses,
                        showsDisclaimer: $showsDisclaimer,
                        showsSponsor: $showsSponsor,
                        manualUpdateRelease: $manualUpdateRelease
                    )
                } else {
                    AboutSections(
                        licensesRoute: SettingsPage.licenses,
                        showsDisclaimer: $showsDisclaimer,
                        showsSponsor: $showsSponsor,
                        manualUpdateRelease: $manualUpdateRelease
                    )
                }
            }
            .pageFormRows()
        }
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
        .sheet(isPresented: $showsDisclaimer) { DisclaimerView() }
        .sheet(isPresented: $showsSponsor) { SponsorView() }
        .sheet(item: $manualUpdateRelease) { release in
            AppUpdateSheetView(
                release: release,
                currentVersion: AppUpdateManager.shared.currentVersion,
                distributionChannel: AppUpdateManager.shared.distributionChannel,
                onPostpone: { manualUpdateRelease = nil },
                onSkip: {
                    AppUpdateManager.shared.skipVersion(release.version)
                    manualUpdateRelease = nil
                }
            )
        }
        .navigationDestination(for: SettingsPage.self) { page in
            switch page {
            case .licenses:
                OpenSourceLicensesView()
            case .runLog:
                RunLogView()
            case .feedback:
                GoCoFeedbackView()
            #if os(iOS)
            case .storageSpace:
                StorageSpaceContent(model: storageModel)
            case .watchSync:
                WatchSyncSettingsView()
            #endif
            }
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
            } else if storageModel.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: storageModel.isLoading)
        .animation(.easeInOut(duration: 0.2), value: storageModel.snapshot != nil)
    }
    #endif

}

struct PluginSettingsLabel: View {
    @ObservedObject private var manager = PluginManager.shared

    var body: some View {
        HStack {
            Label("插件", systemImage: "puzzlepiece.extension")
            Spacer()
            if !manager.updates.isEmpty {
                Text("\(manager.updates.count) 个可更新").foregroundStyle(.secondary)
            } else if !manager.plugins.isEmpty {
                Text("\(manager.plugins.count) 个").foregroundStyle(.secondary)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: manager.updates.count)
        .animation(.easeInOut(duration: 0.2), value: manager.plugins.count)
    }
}

#endif
