#if os(iOS)
import GoCoMusicKit
import SwiftUI

struct OnboardingView: View {
    enum Mode {
        case firstLaunch
        case review
    }

    typealias Step = OnboardingStepKind

    var mode: Mode = .firstLaunch
    var steps: [Step]? = nil
    var onAcceptDisclaimer: () -> Void = {}
    var onDeclineDisclaimer: (() -> Void)? = nil
    var onFinish: () -> Void
    var onOpenTab: (IOSTab) -> Void = { _ in }
    var onOpenDestination: (Destination) -> Void = { _ in }
    var onRequestSignIn: () -> Void = {}

    @ObservedObject private var account = AccountStore.shared
    @ObservedObject private var manager = MusicAccountManager.shared
    @ObservedObject private var pluginManager = PluginManager.shared
    @ObservedObject private var sponsor = SponsorEntitlementManager.shared
    @StateObject private var pluginFlow = PluginInstallFlow()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var index = 0
    @State private var navigatingBackward = false
    @State private var isSavingLogin = false
    @State private var signedInMessage: String?
    @State private var didLoadPlugins = false
    @State private var showSponsorSheet = false
    @State private var isStartingTrial = false
    @State private var trialError: String?

    private var resolvedSteps: [Step] {
        let resolved = steps ?? (mode == .firstLaunch ? [.disclaimer] + OnboardingGuidePolicy.reviewSteps : OnboardingGuidePolicy.reviewSteps)
        return resolved.isEmpty ? OnboardingGuidePolicy.reviewSteps : resolved
    }

    private var current: Step {
        resolvedSteps.indices.contains(index) ? resolvedSteps[index] : .welcome
    }

    private var guideSteps: [Step] {
        resolvedSteps.filter { $0 != .disclaimer }
    }

    private var guidePosition: Int {
        max(1, guideSteps.firstIndex(of: current).map { $0 + 1 } ?? 1)
    }

    private var isLastGuideStep: Bool {
        guideSteps.last == current
    }

    private var stepTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .move(edge: navigatingBackward ? .leading : .trailing),
                removal: .move(edge: navigatingBackward ? .trailing : .leading)
            ).combined(with: .opacity)
    }

    var body: some View {
        VStack(spacing: 0) {
            if current != .disclaimer {
                guideHeader
            }
            ZStack {
                Group {
                    switch current {
                    case .disclaimer:
                        DisclaimerView(
                            onAgree: {
                                guard current == .disclaimer else { return }
                                onAcceptDisclaimer()
                                advance(from: .disclaimer)
                            },
                            onDecline: onDeclineDisclaimer
                        )
                    case .welcome:
                        welcomePage
                    case .plugins:
                        pluginsPage
                    case .signIn:
                        signInPage
                    case .explore:
                        explorePage
                    case .transfer:
                        transferPage
                    case .feedback:
                        feedbackPage
                    case .library:
                        libraryPage
                    }
                }
                .allowsHitTesting(true)
                .id(current)
                .transition(stepTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .interactiveDismissDisabled(current == .disclaimer)
        .modifier(PluginInstallPresenter(flow: pluginFlow))
        .sheet(isPresented: $showSponsorSheet) {
            SponsorGateSheet(reason: .plugins)
        }
        .onChange(of: account.isLoggedIn) { loggedIn in
            guard loggedIn, current == .signIn else { return }
            let name = account.profile?.nickname ?? account.provider.name
            signedInMessage = "已登录“\(name)”，可继续了解其他功能。"
        }
    }

    private var guideHeader: some View {
        HStack(spacing: 12) {
            if index > 0 {
                Button {
                    back()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .background(Color.secondary.opacity(0.12), in: Circle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("上一步")
            } else {
                Color.clear.frame(width: 36, height: 36)
            }

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                ForEach(guideSteps.indices, id: \.self) { item in
                    Capsule()
                        .fill(item + 1 == guidePosition ? Theme.accent : Color.secondary.opacity(0.3))
                        .frame(width: item + 1 == guidePosition ? 20 : 6, height: 6)
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.3), value: guidePosition)
            .accessibilityElement()
            .accessibilityLabel("第 \(guidePosition) 步，共 \(guideSteps.count) 步")

            Spacer(minLength: 0)

            Button(mode == .review ? "关闭" : "跳过", action: finish)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 36, alignment: .trailing)
                .accessibilityIdentifier("onboarding.skip")
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private func back() {
        guard index > 0 else { return }
        navigatingBackward = true
        withAnimation(reduceMotion ? nil : .spring(duration: 0.35)) {
            index -= 1
        }
    }

    private func advance(from expected: Step) {
        guard current == expected else { return }
        if index + 1 < resolvedSteps.count {
            navigatingBackward = false
            withAnimation(reduceMotion ? nil : .spring(duration: 0.4)) { index += 1 }
        } else {
            finish()
        }
    }

    private func finish() {
        onFinish()
    }

    private func openTab(_ tab: IOSTab) {
        finish()
        onOpenTab(tab)
    }

    private func openDestination(_ destination: Destination) {
        finish()
        onOpenDestination(destination)
    }

    private func requestSignIn() {
        finish()
        onRequestSignIn()
    }

    // MARK: - 1. Welcome

    private var welcomePage: some View {
        GuideScaffold(
            icon: "opticaldisc.fill",
            iconImage: appIcon,
            title: "欢迎使用 \(GoCoIdentity.displayName)",
            subtitle: "只需 1 分钟了解 GoCo 的核心功能。你可随时轻点右上角跳过，之后也可在“设置”中重新查看。"
        ) {
            VStack(spacing: 12) {
                GuideInfoCard(icon: "puzzlepiece.extension.fill", color: .purple,
                              title: "平台能力来自插件",
                              detail: "网易云音乐、QQ 音乐、酷狗音乐、汽水音乐、哔哩哔哩等平台插件提供登录、播放列表与音源，按需安装即可。")
                GuideInfoCard(icon: "folder.badge.plus", color: .blue,
                              title: "直接播放本地音乐",
                              detail: "无需插件，即可在“资料库”中导入 iPhone 上的音频文件并播放。")
                GuideInfoCard(icon: "applewatch", color: Theme.accent,
                              title: "传输至 Apple Watch 离线播放",
                              detail: "在 iPhone 上选好歌曲并传输至 Apple Watch，外出时无需携带 iPhone 即可播放。")
            }
        } footer: {
            primaryButton("继续") { advance(from: .welcome) }
        }
    }

    // MARK: - 2. Plugins

    private var featuredPluginEntries: [PluginIndex.Entry] {
        let preferredIDs = ["netease", "qq", "kugou", "qishui", "bilibili"]
        let entries = pluginManager.builtInIndex.entries
        let preferred = preferredIDs.compactMap { id in entries.first(where: { $0.id == id }) }
        if !preferred.isEmpty { return preferred }
        return Array(entries.prefix(5))
    }

    private var pluginsPage: some View {
        GuideScaffold(
            icon: "puzzlepiece.extension.fill",
            title: sponsor.canUsePlugins ? "安装音乐插件" : "本地音乐与在线插件",
            subtitle: sponsor.canUsePlugins
                ? "按需安装所需的音乐平台插件。安装前会请求确认权限，你可以查看后再决定是否启用。"
                : "导入和播放本地音乐始终免费。如需使用在线音乐插件，可开启免费体验或输入激活码。"
        ) {
            if !sponsor.canUsePlugins {
                VStack(spacing: 12) {
                    GuideInfoCard(icon: "folder.badge.plus", color: .blue,
                                  title: "本地音乐免费使用",
                                  detail: "无需插件或激活码，即可在“资料库”中导入 iPhone 上的音频文件并播放。")
                    GuideInfoCard(icon: "puzzlepiece.extension.fill", color: Theme.accent,
                                  title: "在线插件需启用权益",
                                  detail: "平台插件、在线搜索与跨设备云同步需启用赞助权益；已有数据与本地文件均不受影响。")
                    if let trialError, !trialError.isEmpty {
                        Text(trialError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(pluginManager.builtInIndex.name)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Button {
                            Task {
                                await PluginManager.shared.bootstrap()
                                await pluginManager.refreshIndexes()
                            }
                        } label: {
                            ZStack {
                                if pluginManager.isRefreshingIndex {
                                    ProgressView().controlSize(.small)
                                        .transition(.opacity)
                                } else {
                                    Label("刷新", systemImage: "arrow.clockwise")
                                        .font(.caption)
                                        .transition(.opacity)
                                }
                            }
                            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: pluginManager.isRefreshingIndex)
                        }
                        .disabled(pluginManager.isRefreshingIndex || pluginFlow.isWorking)
                        .accessibilityIdentifier("onboarding.plugins.refresh")
                    }

                    if pluginManager.isRefreshingIndex && pluginManager.builtInIndex.entries.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在加载插件源…").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                        .transition(.opacity)
                    } else if featuredPluginEntries.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(pluginManager.indexError.map { "无法载入插件源：\($0)" } ?? "暂时无法获取插件列表，请检查网络后重试。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("重试") {
                                Task {
                                    await PluginManager.shared.bootstrap()
                                    await pluginManager.refreshIndexes()
                                }
                            }
                            .font(.subheadline.weight(.medium))
                        }
                        .transition(.opacity)
                    } else {
                        ForEach(featuredPluginEntries) { entry in
                            let isSameVersion = pluginManager.plugin(entry.id)?.manifest.version == entry.version
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name)
                                        .font(.body.weight(.medium))
                                    if let description = entry.description, !description.isEmpty {
                                        Text(description)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 8)
                                Group {
                                    if isSameVersion {
                                        Label("已安装", systemImage: "checkmark.circle.fill")
                                            .font(.subheadline)
                                            .foregroundStyle(.green)
                                            .transition(.opacity)
                                    } else {
                                        Button(installedLabel(pluginID: entry.id)) {
                                            pluginFlow.install(entry, from: pluginManager.builtInIndex)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(Theme.accent)
                                        .controlSize(.small)
                                        .disabled(pluginFlow.isWorking || pluginManager.isRefreshingIndex)
                                        .transition(.opacity)
                                    }
                                }
                                .contentCrossfade(on: isSameVersion)
                            }
                            .padding(12)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .accessibilityIdentifier("onboarding.plugin.\(entry.id)")
                        }
                    }

                    if pluginFlow.isWorking {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在读取插件…").font(.caption).foregroundStyle(.secondary)
                        }
                        .transition(.opacity)
                    }

                    Text("如需添加自建插件源或更多插件，请打开插件管理。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .loadingCrossfade(pluginManager.isRefreshingIndex && pluginManager.builtInIndex.entries.isEmpty)
                .contentCrossfade(on: featuredPluginEntries.isEmpty)
                .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: pluginFlow.isWorking)
            }
        } footer: {
            if !sponsor.canUsePlugins {
                VStack(spacing: 10) {
                    if sponsor.canStartNewUserTrial {
                        Button {
                            startOnboardingTrial()
                        } label: {
                            HStack(spacing: 6) {
                                if isStartingTrial {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(.white)
                                }
                                Text("开启 \(max(1, sponsor.config.newUserTrialDays)) 天免费体验")
                                    .font(.body.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                        .disabled(isStartingTrial || sponsor.isRefreshing)
                        .accessibilityIdentifier("onboarding.plugins.startTrial")

                        Button("输入激活码") {
                            showSponsorSheet = true
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.accent)
                        .accessibilityIdentifier("onboarding.plugins.redeem")
                    } else {
                        primaryButton("输入激活码") {
                            showSponsorSheet = true
                        }
                    }

                    Button("稍后，先听本地音乐") {
                        openTab(.library)
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("onboarding.plugins.localLater")
                }
            } else {
                VStack(spacing: 10) {
                    primaryButton(isLastGuideStep ? "下一步" : "下一步：登录账户") { advance(from: .plugins) }
                    Button("管理全部插件") { openDestination(.plugins) }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.accent)
                        .accessibilityIdentifier("onboarding.openPlugins")
                }
            }
        }
        .task {
            guard sponsor.canUsePlugins, !didLoadPlugins else { return }
            didLoadPlugins = true
            await PluginManager.shared.bootstrap()
            if pluginManager.builtInIndex.entries.isEmpty {
                await pluginManager.refreshIndexes()
            }
        }
        .onChange(of: sponsor.canUsePlugins) { unlocked in
            guard unlocked, !didLoadPlugins else { return }
            didLoadPlugins = true
            Task {
                await PluginManager.shared.bootstrap()
                if pluginManager.builtInIndex.entries.isEmpty {
                    await pluginManager.refreshIndexes()
                }
            }
        }
    }

    private func startOnboardingTrial() {
        guard !isStartingTrial else { return }
        AppHaptics.lightImpact()
        trialError = nil
        isStartingTrial = true
        Task {
            defer { isStartingTrial = false }
            do {
                try await sponsor.startNewUserTrial()
                AppHaptics.notification(.success)
                ToastCenter.shared.show("已开启 \(max(1, sponsor.config.newUserTrialDays)) 天免费体验")
            } catch {
                AppHaptics.notification(.error)
                trialError = error.localizedDescription
            }
        }
    }

    private func installedLabel(pluginID: String) -> String {
        pluginManager.plugin(pluginID) == nil ? "安装" : "更新"
    }

    // MARK: - 3. Sign in

    private var loginProviders: [MusicProvider] {
        MusicProvider.allCases.filter { $0.supports(.login) }
    }

    private var signInPage: some View {
        GuideScaffold(
            icon: "person.crop.circle.badge.checkmark",
            title: "登录音乐平台账户",
            subtitle: "登录后可同步播放列表、每日推荐和会员音质。支持添加多个账户，之后可在“账户”中随时切换。",
            scrollsContent: true
        ) {
            VStack(spacing: 14) {
                if let signedInMessage {
                    Label(signedInMessage, systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.green)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }

                if let first = loginProviders.first {
                    Button("前往“账户”登录") { requestSignIn() }
                        .font(.caption)
                        .foregroundStyle(Theme.accent)
                        .accessibilityIdentifier("onboarding.requestSignIn")
                    if !account.hasAuthCookie && !account.isLoggedIn {
                        Text("当前默认平台：\(first.name)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    PlatformLoginPanel(initialProvider: first, addsAccount: true,
                                       isBusy: $isSavingLogin, onDone: {
                        signedInMessage = "账户已添加，可继续下一步。"
                    })
                    .frame(maxWidth: 340)
                    .frame(maxWidth: .infinity)
                    .disabled(manager.isSwitching || isSavingLogin)
                } else {
                    VStack(spacing: 12) {
                        EmptyStateView(
                            icon: "puzzlepiece.extension",
                            title: "尚无支持登录的平台插件",
                            subtitle: "请返回上一步安装音乐平台插件，或稍后在“设置”>“插件”中安装。"
                        )
                        .padding(.vertical, 16)
                        Button("返回安装插件") {
                            if let pluginIndex = resolvedSteps.firstIndex(of: .plugins) {
                                navigatingBackward = true
                                withAnimation(reduceMotion ? nil : .spring(duration: 0.35)) {
                                    index = pluginIndex
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .tint(Theme.accent)
                    }
                }
            }
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: signedInMessage != nil)
        } footer: {
            VStack(spacing: 8) {
                primaryButton("继续") { advance(from: .signIn) }
                if !loginProviders.isEmpty {
                    Text("不登录也可稍后导入本地音乐")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 4. Explore & playback

    private var explorePage: some View {
        GuideScaffold(
            icon: "safari.fill",
            title: "搜索、播放与下载",
            subtitle: "安装插件并登录后，底部的“主页”和“浏览”将显示内容。"
        ) {
            VStack(spacing: 12) {
                GuideInfoCard(icon: "magnifyingglass", color: .blue,
                              title: "浏览与主页",
                              detail: "在“浏览”中跨平台搜索歌曲、艺人和播放列表；在“主页”查看每日推荐、精选播放列表和排行榜。")
                GuideInfoCard(icon: "slider.horizontal.3", color: .orange,
                              title: "音质与音源切换",
                              detail: "在播放页中可切换音质与播放音源；当前平台无法播放时，将按设置自动匹配替代音源。")
                GuideInfoCard(icon: "arrow.down.circle.fill", color: .green,
                              title: "下载至本机",
                              detail: "轻点歌曲旁的下载按钮，即可存储至“资料库”>“已下载”以供离线播放。按住歌曲或打开“更多”菜单，可查看歌词、设置睡眠定时等。")
            }
        } footer: {
            VStack(spacing: 10) {
                primaryButton("前往搜索") { openTab(.search) }
                Button("继续了解 Apple Watch") { advance(from: .explore) }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.accent)
            }
        }
    }

    // MARK: - 5. Watch transfer

    private var transferPage: some View {
        GuideScaffold(
            icon: "applewatch",
            title: "传输至 Apple Watch 离线播放",
            subtitle: "配对 Apple Watch 后，可将歌曲传输至手表本地存储，无需携带 iPhone 即可播放。"
        ) {
            VStack(spacing: 12) {
                GuideInfoCard(icon: "iphone.radiowaves.left.and.right", color: Theme.accent,
                              title: "两种传输方式",
                              detail: "在“传输”标签页轻点右上角以导入本地音频，或在播放列表、歌曲菜单中选择“下载至 Apple Watch”。在传输设置中可调整自动同步偏好。")
                GuideInfoCard(icon: "person.badge.key.fill", color: .purple,
                              title: "在 iPhone 上配置插件与账户",
                              detail: "Apple Watch 的插件目录和平台账户会从 iPhone 同步。在 iPhone 安装插件并登录后，即可在手表端搜索和下载音乐。")
                GuideInfoCard(icon: "checkmark.shield.fill", color: .green,
                              title: "以 Apple Watch 确认为准",
                              detail: "开始传输并不代表已完成。请以“传输”中显示的已存状态或 Apple Watch 确认结果为准。")
            }
        } footer: {
            VStack(spacing: 10) {
                primaryButton("前往传输") { openTab(.transfer) }
                Button("继续") { advance(from: .transfer) }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.accent)
            }
        }
    }

    // MARK: - 6. Feedback

    private var feedbackPage: some View {
        GuideScaffold(
            icon: "exclamationmark.bubble.fill",
            title: "反馈助手",
            subtitle: "遇到问题或有功能建议时，可通过“问题反馈”提交给开发者，并在应用内追踪处理进度。"
        ) {
            VStack(spacing: 12) {
                GuideInfoCard(icon: "square.and.pencil", color: .blue,
                              title: "新建反馈",
                              detail: "在“设置”>“支持”>“问题反馈”中轻点“新建反馈”，选择问题类型、勾选常见现象并填写详细描述，也可补充标题与预期表现。")
                GuideInfoCard(icon: "doc.text.fill", color: .orange,
                              title: "附带运行日志",
                              detail: "提交时默认附带运行日志与应用版本信息，方便开发者定位问题；请勿在反馈中填写密码、验证码或密钥。")
                GuideInfoCard(icon: "bell.badge.fill", color: .purple,
                              title: "追踪进度与开发者回复",
                              detail: "在“我的反馈”中查看处理进度、评论与关联提交，开启通知后可在回复或解决时收到提醒；开发者的定向留言也可在应用内直接回答。")
            }
        } footer: {
            VStack(spacing: 10) {
                primaryButton("前往问题反馈") { openDestination(.feedback) }
                Button("继续") { advance(from: .feedback) }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.accent)
            }
        }
    }

    // MARK: - 7. Library & finish

    private var libraryPage: some View {
        GuideScaffold(
            icon: "square.stack.fill",
            title: "资料库与设置",
            subtitle: "你已了解 GoCo 的核心功能，现在可以开始使用。"
        ) {
            VStack(spacing: 12) {
                GuideInfoCard(icon: "music.note.house.fill", color: .pink,
                              title: "本地音乐 · 已下载 · 最近播放",
                              detail: "在“资料库”中管理本地导入文件、已下载音乐和最近播放；轻点右上角设置按钮打开设置。")
                GuideInfoCard(icon: "paintpalette.fill", color: .indigo,
                              title: "外观、插件与存储",
                              detail: "在“设置”中可管理插件、添加和切换平台账户、调整外观与播放设置，以及查看存储空间。")
                GuideInfoCard(icon: "arrow.counterclockwise.circle.fill", color: Theme.accent,
                              title: "重新查看使用指南",
                              detail: "可随时前往“设置”>“关于”>“使用指南”重新查看。匿名使用统计可在“设置”>“诊断”>“运行日志”中关闭。")
            }
        } footer: {
            primaryButton("开始使用") { finish() }
        }
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 48)
        }
        .buttonStyle(.borderedProminent)
        .tint(Theme.accent)
        .accessibilityIdentifier("onboarding.primary")
    }

    private var appIcon: Image? {
        if let image = UIImage(named: "GoCoLogo") { return Image(uiImage: image) }
        if let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let name = (primary["CFBundleIconFiles"] as? [String])?.last,
           let image = UIImage(named: name) {
            return Image(uiImage: image)
        }
        return nil
    }
}

private struct GuideScaffold<Content: View, Footer: View>: View {
    let icon: String
    var iconImage: Image? = nil
    let title: String
    let subtitle: String
    var scrollsContent: Bool = true
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    init(icon: String, iconImage: Image? = nil, title: String, subtitle: String,
         scrollsContent: Bool = true,
         @ViewBuilder content: () -> Content,
         @ViewBuilder footer: () -> Footer) {
        self.icon = icon
        self.iconImage = iconImage
        self.title = title
        self.subtitle = subtitle
        self.scrollsContent = scrollsContent
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 10) {
                        Group {
                            if let iconImage {
                                iconImage.resizable().scaledToFit()
                            } else {
                                Image(systemName: icon)
                                    .font(.system(size: 40, weight: .semibold))
                                    .foregroundStyle(Theme.accent)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                        }
                        .frame(width: 68, height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .accessibilityHidden(true)

                        Text(title)
                            .font(.system(size: 24, weight: .bold))
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)

                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 8)

                    content
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 12)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
            }

            VStack(spacing: 0) {
                Divider()
                footer
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .frame(maxWidth: 480)
                    .frame(maxWidth: .infinity)
            }
            .background(.bar)
        }
    }
}

private struct GuideInfoCard: View {
    let icon: String
    let color: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: 40, height: 40)
                .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct FirstLaunchOnboarding: ViewModifier {
    @ObservedObject private var account = AccountStore.shared
    @AppStorage(OnboardingGuidePolicy.guideVersionKey) private var guideVersion = 0
    @AppStorage("onboarding.completed") private var legacyCompleted = false
    @AppStorage(Disclaimer.acceptedVersionKey) private var acceptedDisclaimer = 0
    @State private var steps: [OnboardingView.Step] = []
    @State private var isPresented = false
    var onPresentationChange: (Bool) -> Void = { _ in }
    var onOpenTab: (IOSTab) -> Void = { _ in }
    var onOpenDestination: (Destination) -> Void = { _ in }
    var onRequestSignIn: () -> Void = {}

    func body(content: Content) -> some View {
        content
            .task {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-ResetOnboardingGuide") {
                    OnboardingGuidePolicy.reset()
                    guideVersion = 0
                    legacyCompleted = false
                }
                #endif
                guard !GoCoPaths.isOfflineUITest else { return }
                recomputeSteps()
            }
            .onChange(of: acceptedDisclaimer) { _ in
                guard !isPresented else { return }
                recomputeSteps()
            }
            .onChange(of: guideVersion) { _ in
                guard !isPresented else { return }
                recomputeSteps()
            }
            .onChange(of: isPresented) { presented in
                onPresentationChange(presented)
            }
            .sheet(isPresented: $isPresented, onDismiss: handleDismiss) {
                OnboardingView(
                    mode: .firstLaunch,
                    steps: steps,
                    onAcceptDisclaimer: {
                        TelemetryManager.shared.acceptCurrentDisclaimer()
                        acceptedDisclaimer = Disclaimer.version
                        WatchCompanionBridge.shared.syncTelemetryPreference()
                    },
                    onDeclineDisclaimer: declineHandler,
                    onFinish: completeGuide,
                    onOpenTab: onOpenTab,
                    onOpenDestination: onOpenDestination,
                    onRequestSignIn: onRequestSignIn
                )
                .environmentObject(account)
            }
    }

    private func recomputeSteps() {
        let pending = OnboardingGuidePolicy.automaticSteps(
            acceptedDisclaimer: acceptedDisclaimer,
            currentDisclaimerVersion: Disclaimer.version,
            guideVersion: guideVersion,
            legacyCompleted: legacyCompleted,
            hasAccount: account.hasAuthCookie || !MusicAccountManager.shared.accounts.isEmpty
        )
        if pending.isEmpty && !legacyCompleted {
            legacyCompleted = true
        }
        steps = pending
        isPresented = !pending.isEmpty
    }

    private func completeGuide() {
        OnboardingGuidePolicy.complete()
        guideVersion = OnboardingGuidePolicy.currentGuideVersion
        legacyCompleted = true
        steps = []
        isPresented = false
    }

    private func handleDismiss() {
        if OnboardingGuidePolicy.shouldCompleteOnDismiss(
            acceptedDisclaimer: acceptedDisclaimer,
            currentDisclaimerVersion: Disclaimer.version,
            guideVersion: guideVersion
        ) {
            completeGuide()
        } else {
            steps = []
        }
    }

    private var declineHandler: (() -> Void)? {
        #if os(macOS)
        return { NSApplication.shared.terminate(nil) }
        #else
        return {
            UIApplication.shared.perform(#selector(NSXPCConnection.suspend))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { exit(0) }
        }
        #endif
    }
}
#endif
