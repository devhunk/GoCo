import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var account: AccountStore
    @StateObject private var accountsPresentation = MusicAccountsPresentation()
    @Environment(\.openDestination) private var openDestination
    @StateObject private var storageModel = StorageSpaceModel()
    #if os(macOS)
    @State private var pendingStorageDeletion: StorageItem?
    @State private var automaticCacheLimitMB: Int?
    #endif
    @State private var showsDisclaimer = false
    @State private var showsSponsor = false
    @StateObject private var customSourcesPresentation = CustomSourcesPresentation()
    @StateObject private var fileImporter = FilePicker()
    #if os(iOS)
    /// Edit mode for the whole Form; only the custom-source section turns it on, to reorder.
    @State private var editMode: EditMode = .inactive
    #endif

    /// iPhone presents settings in a sheet with its own stack; Mac and iPad
    /// show them in the main content column and push shared destinations.
    private enum SettingsPage: Hashable {
        case licenses
        case runLog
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
        // Login and custom-source sheets hang off this plain container, not the Form:
        // a sheet on the Form is rebuilt when iOS snapshots the app on the way to
        // the background, which reset a QR login the user was scanning elsewhere.
        VStack(spacing: 0) {
            settingsForm
                .accessibilityIdentifier("settingsForm")
        }
        .modifier(MusicAccountsPresenter(presentation: accountsPresentation))
        .modifier(CustomSourcesPresenter(presentation: customSourcesPresentation))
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
                #if os(macOS)

                AutoMixSettingsSection()
                #endif

                CustomSourcesSection(presentation: customSourcesPresentation)

                #if os(iOS)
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
                    if UIDevice.current.userInterfaceIdiom == .phone {
                        Toggle(isOn: $settings.shakeToRotate) {
                            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                                Text("摇一摇切换横竖屏")
                                Text("开启系统竖排方向锁定时也可切换")
                                    .font(Theme.Typography.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityLabel("摇一摇切换横竖屏")
                        .accessibilityHint("开启系统竖排方向锁定时也可切换")
                    }
                }
                #endif

                #if os(macOS)
                Section("外观") {
                    Picker("主题", selection: $settings.appearance) {
                        ForEach(AppAppearance.allCases) { appearance in
                            Text(appearance.displayName).tag(appearance)
                        }
                    }
                    Toggle("桌面歌词", isOn: $settings.showDesktopLyrics)
                    if settings.showDesktopLyrics {
                        Toggle("桌面歌词水平居中", isOn: $settings.desktopLyricsCentered)
                    }
                    Text("在屏幕上悬浮显示当前歌词，可拖动调整位置")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
                #endif

                #if os(iOS)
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
                #else
                StorageSpaceSections(model: storageModel, pendingDeletion: $pendingStorageDeletion,
                                     automaticLimitMB: automaticCacheLimitMB) {
                    openDestination(.downloaded)
                }
                #endif

                #if os(macOS)
                Section("通用") {
                    NavigationLink(value: Destination.shortcuts) {
                        Label("快捷键", systemImage: "keyboard")
                    }
                    .pageFormNavigationRow()
                }
                #endif

                #if os(iOS)
                if UIDevice.current.userInterfaceIdiom == .phone {
                    Section("Apple Watch") {
                        NavigationLink(value: SettingsPage.watchSync) {
                            Label("Apple Watch 同步", systemImage: "applewatch")
                        }
                        .pageFormNavigationRow()
                    }
                }
                #endif

                Section("诊断") {
                    NavigationLink(value: SettingsPage.runLog) {
                        Label("运行日志", systemImage: "doc.text.magnifyingglass")
                    }
                    .pageFormNavigationRow()
                }

                if account.provider.isBuiltInNetease { SyncSettingsSection() }

                if usesMainColumn {
                    AboutSections(licensesRoute: Destination.openSourceLicenses, showsDisclaimer: $showsDisclaimer, showsSponsor: $showsSponsor)
                } else {
                    AboutSections(licensesRoute: SettingsPage.licenses, showsDisclaimer: $showsDisclaimer, showsSponsor: $showsSponsor)
                }
            }
            .pageFormRows()
        }
        .pageFormStyle()
        .nativeTabBarScrolling()
        .filePickerHost(fileImporter)
        #if os(iOS)
        // Only while reordering accounts or custom sources: native grips, as in the play queue.
        .environment(\.editMode, $editMode)
        #endif
        // Leaving settings ends any reordering; the edit mode above resets with the page.
        .onDisappear { SettingsReordering.shared.target = nil }
        #if os(macOS)
        .storageSpaceHost(model: storageModel, pendingDeletion: $pendingStorageDeletion,
                          automaticLimitMB: $automaticCacheLimitMB)
        #else
        .task { await storageModel.reload() }
        .onAppear {
            if usesMainColumn, storageModel.snapshot != nil, !storageModel.isLoading, !storageModel.isClearing {
                Task { await storageModel.reload() }
            }
        }
        #endif
        .sheet(isPresented: $showsDisclaimer) { DisclaimerView() }
        .sheet(isPresented: $showsSponsor) { SponsorView() }
        .navigationDestination(for: SettingsPage.self) { page in
            switch page {
            case .licenses:
                OpenSourceLicensesView()
            case .runLog:
                RunLogView()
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
            }
        }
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
    }
}
