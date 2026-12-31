import GoCoMusicKit
import SwiftUI

/// The app's own settings, on the last page of the front screen: which
/// platform accounts the watch holds, how it syncs, and how much storage it
/// may use. What plays next and where it plays stays on the player's own page.
struct WatchAppSettingsView: View {
    @EnvironmentObject private var accountStore: WatchAccountStore
    @EnvironmentObject private var companionClient: WatchCompanionClient
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var offlineManager: WatchOfflineManager

    @State private var isSyncingIPhone = false
    @State private var hapticTrigger = 0
    @State private var presentedManualUpdate: AppReleaseInfo?
    @State private var showsOnboarding = false
    @State private var manualCheckMessage: String?
    @State private var didDeferLaunchUpdate = false
    @ObservedObject private var updateManager = AppUpdateManager.shared
    @ObservedObject private var telemetry = TelemetryManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let aboutInfo = AppAboutInfo()

    private var pluginsBadgeText: String {
        let sources = companionClient.pluginCatalog.sources
        guard !sources.isEmpty else { return "无" }
        let enabledCount = sources.filter { $0.state == "enabled" }.count
        return "\(enabledCount)/\(sources.count)"
    }

    private var quotaFraction: Double? {
        guard let maxBytes = offlineManager.config.storageLimit.maxBytes, maxBytes > 0 else {
            return nil
        }
        return min(max(Double(offlineManager.usedBytes) / Double(maxBytes), 0), 1)
    }

    var body: some View {
        List {
            managementSection
            playbackSection
            syncSection
            storageSection
            privacySection
            supportSection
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
            if !didDeferLaunchUpdate {
                didDeferLaunchUpdate = true
                updateManager.beginDeferringLaunchPrompt()
            }
        }
        .onDisappear {
            if didDeferLaunchUpdate {
                didDeferLaunchUpdate = false
                updateManager.endDeferringLaunchPrompt()
            }
        }
        .sheet(item: $presentedManualUpdate) { release in
            WatchUpdateSheetView(
                release: release,
                currentVersion: updateManager.currentVersion,
                onPostpone: { presentedManualUpdate = nil },
                onSkip: {
                    updateManager.skipVersion(release.version)
                    presentedManualUpdate = nil
                }
            )
        }
        .fullScreenCover(isPresented: $showsOnboarding) {
            WatchOnboardingView(showsCloseButton: true)
        }
    }

    // MARK: - Accounts & Plugins

    private var managementSection: some View {
        Section("账户与插件") {
            NavigationLink(value: WatchLibraryDestination.accounts) {
                WatchLibraryRow(
                    title: "账户",
                    systemImage: "person.crop.circle",
                    detail: accountStore.accountsBadgeText
                )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                accountStore.providerOrder.isEmpty
                    ? "账户，无可用平台"
                    : "账户，已登录 \(accountStore.signedInProviders.count) 个，共 \(accountStore.providerOrder.count) 个平台"
            )
            .accessibilityHint("管理音乐账户")

            NavigationLink(value: WatchLibraryDestination.plugins) {
                WatchLibraryRow(
                    title: "插件",
                    systemImage: "puzzlepiece.extension",
                    detail: pluginsBadgeText
                )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                companionClient.pluginCatalog.sources.isEmpty
                    ? "插件，无可用插件"
                    : "插件，\(companionClient.pluginCatalog.sources.filter { $0.state == "enabled" }.count) 个已启用，共 \(companionClient.pluginCatalog.sources.count) 个"
            )
            .accessibilityHint("管理插件")
        }
    }

    // MARK: - Playback

    private var playbackSection: some View {
        Section {
            Picker(
                "扬声器模式",
                selection: Binding(
                    get: { coordinator.speakerPlaybackMode },
                    set: { mode in
                        hapticTrigger += 1
                        coordinator.speakerPlaybackMode = mode
                    }
                )
            ) {
                ForEach(WatchSpeakerPlaybackMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.navigationLink)
            .accessibilityLabel("扬声器模式")
            .accessibilityValue(coordinator.speakerPlaybackMode.displayName)

            if coordinator.speakerPlaybackMode != .systemOnly {
                Toggle(
                    "息屏保持扬声器播放",
                    isOn: Binding(
                        get: { coordinator.speakerKeepAliveEnabled },
                        set: { enabled in
                            hapticTrigger += 1
                            coordinator.speakerKeepAliveEnabled = enabled
                        }
                    )
                )
                .accessibilityHint("开启后在兼容模式下保持息屏播放，单次最长约 1 小时")
                .transition(.opacity)
            }
        } header: {
            Text("播放")
        } footer: {
            Text(playbackFooter)
                .font(.caption2)
                .foregroundStyle(WatchTheme.secondaryText)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: coordinator.speakerPlaybackMode)
    }

    private var playbackFooter: String {
        if coordinator.speakerPlaybackMode == .systemOnly {
            return coordinator.speakerPlaybackMode.summary
        }
        return "\(coordinator.speakerPlaybackMode.summary) 息屏保持单次最长约 1 小时。"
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
                    .foregroundStyle(
                        companionClient.isReachable ? WatchTheme.connected : WatchTheme.secondaryText
                    )
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: companionClient.isReachable)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: companionClient.isActivated)
            .accessibilityElement(children: .combine)

            Button {
                hapticTrigger += 1
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    isSyncingIPhone = true
                }
                Task {
                    defer {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            isSyncingIPhone = false
                        }
                    }
                    await companionClient.requestAccountSync()
                }
            } label: {
                HStack {
                    Label("从 iPhone 同步账户", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    if isSyncingIPhone {
                        ProgressView()
                            .transition(.opacity)
                    }
                }
            }
            .disabled(isSyncingIPhone)
            .accessibilityHint("从 iPhone 同步全部平台账户")

            if CloudSyncEngine.shared.isEnabled && offlineManager.config.iCloudAutoSyncEnabled {
                Button {
                    hapticTrigger += 1
                    Task { await accountStore.syncFromCloud(force: true) }
                } label: {
                    HStack {
                        Label("从 iCloud 同步", systemImage: "icloud.and.arrow.down")
                        Spacer()
                        if accountStore.isSyncing {
                            ProgressView()
                                .transition(.opacity)
                        }
                    }
                }
                .disabled(accountStore.isSyncing)
                .transition(.opacity)
            }

            if let message = companionClient.lastAccountSyncError ?? accountStore.statusMessage {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: accountStore.isSyncing)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: offlineManager.config.iCloudAutoSyncEnabled)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: companionClient.lastAccountSyncError ?? accountStore.statusMessage)
    }

    // MARK: - Storage

    private var storageSection: some View {
        Section("存储") {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("已用空间")
                        .font(.caption)
                    Spacer()
                    Text(WatchFormatters.byteCount(offlineManager.usedBytes))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(WatchTheme.accent)
                        .contentTransition(reduceMotion ? .opacity : .numericText())
                }

                if let quotaFraction {
                    ProgressView(value: quotaFraction)
                        .tint(WatchTheme.accent)
                        .transition(.opacity)
                }

                Text("共 \(offlineManager.items.count) 首 · 上限 \(offlineManager.config.storageLimit.displayName)")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .opacity : .numericText())
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: offlineManager.usedBytes)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: offlineManager.items.count)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: quotaFraction)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: quotaFraction == nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                "已用 \(WatchFormatters.byteCount(offlineManager.usedBytes))，共 \(offlineManager.items.count) 首，上限 \(offlineManager.config.storageLimit.displayName)"
            )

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
            .accessibilityLabel("存储上限")
            .accessibilityValue(offlineManager.config.storageLimit.displayName)
        }
    }

    // MARK: - Privacy

    private var privacySection: some View {
        Section {
            Toggle(
                "匿名使用统计",
                isOn: Binding(
                    get: { telemetry.isEnabled },
                    set: { enabled in
                        hapticTrigger += 1
                        telemetry.setEnabled(enabled)
                    }
                )
            )
            .accessibilityHint("停止采集并重置匿名标识")
        } header: {
            Text("隐私")
        } footer: {
            Text(TelemetryManager.privacyNoticeSummary)
                .font(.caption2)
                .foregroundStyle(WatchTheme.secondaryText)
        }
    }

    // MARK: - Support

    private var supportSection: some View {
        Section("支持") {
            NavigationLink(value: WatchLibraryDestination.feedback) {
                WatchLibraryRow(
                    title: "问题反馈",
                    systemImage: "exclamationmark.bubble",
                    detail: nil
                )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("问题反馈")
            .accessibilityHint("提交问题或建议")

            Button {
                manualCheckMessage = nil
                Task {
                    let outcome = await updateManager.checkManually()
                    switch outcome {
                    case .updateAvailable(let release):
                        presentedManualUpdate = release
                    case .upToDate:
                        manualCheckMessage = "当前已是最新版本（\(aboutInfo.version)）"
                    case .failed(let message):
                        manualCheckMessage = message
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                    Spacer(minLength: 4)
                    if updateManager.isChecking {
                        ProgressView()
                            .transition(.opacity)
                    } else if let update = updateManager.availableUpdate {
                        Text("v\(update.version)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(WatchTheme.accent)
                            .transition(.opacity)
                    }
                }
            }
            .disabled(updateManager.isChecking)
            .accessibilityIdentifier("watch.settings.checkUpdates")
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: updateManager.isChecking)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: updateManager.availableUpdate?.version)

            if let manualCheckMessage {
                Text(manualCheckMessage)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            }

            Button {
                showsOnboarding = true
            } label: {
                Label("使用指南", systemImage: "sparkles.rectangle.stack")
            }
            .accessibilityIdentifier("watch.settings.about.guide")

            NavigationLink(value: WatchLibraryDestination.about) {
                WatchLibraryRow(
                    title: "关于",
                    systemImage: "info.circle",
                    detail: updateManager.availableUpdate.map { "更新 \($0.version)" } ?? aboutInfo.version
                )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("关于 \(aboutInfo.name)，版本 \(aboutInfo.version)")
            .accessibilityHint("查看版本、项目信息与免责声明")
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: manualCheckMessage)
    }
}

// MARK: - Plugins Management View

struct WatchPluginsManagementView: View {
    @EnvironmentObject private var companionClient: WatchCompanionClient
    @EnvironmentObject private var router: WatchNavigationRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var hapticTrigger = 0
    @State private var statusMessage: String?
    @State private var installingPluginID: String?

    var body: some View {
        List {
            if companionClient.isActivated && !companionClient.isCompanionAppInstalled {
                Section {
                    Text("未检测到 iPhone 上的 GoCo。请确认已安装并打开，然后重试。")
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                    Button {
                        companionClient.refreshSessionState()
                    } label: {
                        Label("重新检测 iPhone", systemImage: "arrow.clockwise")
                    }
                }
            }

            if !companionClient.isReachable || statusMessage != nil {
                Section {
                    if !companionClient.isReachable {
                        connectionStatusRow
                    }
                    if let statusMessage {
                        Text(statusMessage)
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
                    }
                }
            }

            if !companionClient.pluginCatalog.sources.isEmpty {
                ForEach(companionClient.pluginCatalog.sources) { source in
                    Section {
                        HStack(spacing: 6) {
                            if let glyph = source.glyph, !glyph.isEmpty {
                                Text(glyph)
                                    .font(.caption.weight(.semibold))
                                    .frame(width: 18, height: 18)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(source.name)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(source.pluginName)
                                    .font(.caption2)
                                    .foregroundStyle(WatchTheme.secondaryText)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 2)
                            Text(pluginStateTitle(source.state))
                                .font(.caption2)
                                .foregroundStyle(
                                    source.state == "enabled"
                                        ? WatchTheme.connected : WatchTheme.secondaryText)
                        }
                        .accessibilityElement(children: .combine)

                        Picker(
                            "状态",
                            selection: Binding(
                                get: { source.state },
                                set: { state in
                                    hapticTrigger += 1
                                    statusMessage = nil
                                    Task {
                                        let saved = await companionClient.requestPluginState(
                                            sourceID: source.id, state: state)
                                        if !saved {
                                            statusMessage =
                                                companionClient.isReachable
                                                ? "未能更新“\(source.name)”状态，请在 iPhone 上检查。"
                                                : "未连接 iPhone，无法更新插件状态。"
                                        }
                                    }
                                }
                            )
                        ) {
                            Text("启用").tag("enabled")
                            Text("仅用于匹配").tag("matchOnly")
                            Text("停用").tag("disabled")
                        }
                        .pickerStyle(.navigationLink)
                        .accessibilityLabel("\(source.name) 状态")

                        if companionClient.pluginCatalog.allowsSearch(sourceID: source.id) {
                            Button {
                                hapticTrigger += 1
                                router.openSearch(provider: MusicProvider(rawValue: source.id))
                            } label: {
                                Label("搜索此插件来源", systemImage: "magnifyingglass")
                                    .foregroundStyle(WatchTheme.accent)
                            }
                        }
                    }
                }
            }

            builtInFeedSection
        }
        .watchLibraryBackground()
        .navigationTitle("插件")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: companionClient.isReachable)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: companionClient.isActivated)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: companionClient.isCompanionAppInstalled)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: companionClient.pluginCatalog.sources.map { "\($0.id):\($0.state)" })
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: companionClient.isRefreshingPluginFeed)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: companionClient.pluginFeedError)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: companionClient.builtInPluginFeed.entries.map(\.id))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: statusMessage)
        .onAppear {
            companionClient.refreshSessionState()
        }
        .task {
            await companionClient.refreshBuiltInPluginFeed()
        }
    }

    private var builtInFeedSection: some View {
        let feed = companionClient.builtInPluginFeed
        return Section {
            Text(feed.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(WatchTheme.primaryText)
                .listRowBackground(Color.clear)

            if companionClient.isRefreshingPluginFeed && feed.entries.isEmpty {
                ProgressView("正在加载插件源…")
                    .transition(.opacity)
            } else if let error = companionClient.pluginFeedError, feed.entries.isEmpty {
                Text("无法载入插件源：\(error)")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            } else if feed.entries.isEmpty {
                Text("插件源无可用插件")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            } else {
                ForEach(feed.entries) { entry in
                    feedEntryRow(entry)
                }
            }

            if let error = companionClient.pluginFeedError, !feed.entries.isEmpty {
                Text("无法刷新：\(error)")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            }

            Button {
                hapticTrigger += 1
                Task { await companionClient.refreshBuiltInPluginFeed() }
            } label: {
                HStack {
                    Label("刷新插件源", systemImage: "arrow.clockwise")
                    Spacer()
                    if companionClient.isRefreshingPluginFeed {
                        ProgressView()
                            .transition(.opacity)
                    }
                }
            }
            .disabled(companionClient.isRefreshingPluginFeed || installingPluginID != nil)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: companionClient.isRefreshingPluginFeed)
        } footer: {
            Text(PluginIndex.builtInURLString)
                .font(.caption2)
                .foregroundStyle(WatchTheme.secondaryText)
        }
    }

    private func feedEntryRow(_ entry: PluginIndex.Entry) -> some View {
        let installed = companionClient.pluginCatalog.sources.first(where: {
            $0.pluginID == entry.id
        })
        let needsUpdate = installed.flatMap(\.pluginVersion).map { $0 != entry.version } ?? false
        let isInstalling = installingPluginID == entry.id

        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(entry.version)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if isInstalling {
                ProgressView()
                    .transition(.opacity)
            } else if installed == nil || needsUpdate {
                Button(needsUpdate ? "更新" : "安装") {
                    hapticTrigger += 1
                    statusMessage = nil
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        installingPluginID = entry.id
                    }
                    Task {
                        defer {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                installingPluginID = nil
                            }
                        }
                        do {
                            try await companionClient.requestPluginInstall(pluginID: entry.id)
                        } catch {
                            statusMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(installingPluginID != nil)
            } else {
                Text("已安装")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.connected)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: installed != nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: needsUpdate)
    }

    private var connectionStatusRow: some View {
        let status: String = {
            if companionClient.isReachable { return "已连接" }
            if companionClient.isActivated && !companionClient.isCompanionAppInstalled {
                return "等待 iPhone"
            }
            return companionClient.isActivated ? "待机" : "未激活"
        }()
        return HStack {
            Label(
                "iPhone",
                systemImage: companionClient.isReachable
                    ? "iphone.radiowaves.left.and.right"
                    : "iphone.slash"
            )
            Spacer()
            Text(status)
                .font(.caption2)
                .foregroundStyle(
                    companionClient.isReachable ? WatchTheme.connected : WatchTheme.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private func pluginStateTitle(_ state: String) -> String {
        switch state {
        case "enabled": return "启用"
        case "matchOnly": return "仅匹配"
        default: return "停用"
        }
    }
}

// MARK: - About View

struct WatchAboutView: View {
    private let info = AppAboutInfo()

    var body: some View {
        List {
            Section {
                VStack(spacing: 6) {
                    appEmblem
                    Text(info.name)
                        .font(.headline.weight(.bold))
                    Text("多平台音乐客户端")
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
            .listRowBackground(Color.clear)

            Section("版本信息") {
                infoRow(title: "版本", value: info.version, monospaced: true)
                infoRow(title: "构建号", value: info.build, monospaced: true)
                if let commit = info.commit {
                    infoRow(title: "提交", value: commit, monospaced: true)
                }
                infoRow(title: "开发者", value: info.developer)
            }

            Section {
                if let url = info.repositoryURL {
                    Link(destination: url) {
                        HStack(spacing: 6) {
                            Label("开源仓库", systemImage: "chevron.left.forwardslash.chevron.right")
                                .font(.caption)
                            Spacer(minLength: 4)
                            Text(info.repository)
                                .font(.caption2)
                                .foregroundStyle(WatchTheme.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    infoRow(title: "开源仓库", value: info.repository)
                }
                infoRow(title: "QQ 交流群", value: info.qqGroup, monospaced: true)
                infoRow(title: "开源协议", value: "GNU AGPL v3.0")

                NavigationLink {
                    WatchDisclaimerView(appName: info.name)
                } label: {
                    Label("免责声明", systemImage: "exclamationmark.shield")
                        .font(.caption)
                }
            } header: {
                Text("项目与支持")
            } footer: {
                Text("\(info.name) 以 GNU AGPL v3.0 开源。非官方第三方客户端，音乐内容版权归原权利人所有。")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
        }
        .watchLibraryBackground()
        .navigationTitle("关于")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
    }

    @ViewBuilder
    private var appEmblem: some View {
        if let icon = Self.primaryIcon {
            Image(uiImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(WatchTheme.accent)
                Image(systemName: "music.note")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(WatchTheme.accentInk)
            }
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)
        }
    }

    private func infoRow(title: String, value: String, monospaced: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.caption)
            Spacer(minLength: 4)
            Group {
                if monospaced {
                    Text(value)
                        .font(.caption2.monospacedDigit())
                } else {
                    Text(value)
                        .font(.caption2)
                }
            }
            .foregroundStyle(WatchTheme.secondaryText)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }

    private static let primaryIcon: UIImage? = {
        guard
            let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
            let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
            let name = (primary["CFBundleIconFiles"] as? [String])?.last
        else {
            return nil
        }
        return UIImage(named: name)
    }()
}

private struct WatchDisclaimerView: View {
    let appName: String

    private var clauses: [(title: String, body: String)] {
        [
            ("软件性质", "\(appName) 是开源的非官方第三方音乐客户端，与各音乐平台无隶属、合作或授权关系。"),
            ("内容与版权", "音频、歌词与封面均来自当前音乐平台，版权归原权利人所有。"),
            ("账户与插件风险", "通过非官方接口或插件访问服务可能触发平台限制，相关风险由使用者自行承担。"),
            ("数据与隐私", "本应用不设服务器，登录凭证仅保存在本机钥匙串中。主动提交反馈时，仅上传你填写的内容及勾选的脱敏诊断日志。"),
            ("用途与许可", "仅供个人学习与交流使用，以 GNU AGPL v3.0 协议开源。"),
            ("无担保声明", "软件按“现状”提供，开发者不对使用造成的任何直接或间接损失承担责任。"),
        ]
    }

    var body: some View {
        List {
            ForEach(Array(clauses.enumerated()), id: \.offset) { index, clause in
                Section("\(index + 1). \(clause.title)") {
                    Text(clause.body)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                }
            }
        }
        .watchLibraryBackground()
        .navigationTitle("免责声明")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
    }
}
