#if os(iOS)
import SwiftUI

struct AccountDetailsView: View {
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var aggregate = AggregateMode.shared
    @Environment(\.openLogin) private var openLogin
    @Environment(\.openDestination) private var openDestination
    private var layout = ProfileDetailLayout()
    @State private var detailRefresh = PanelRefreshGate()
    @State private var recordsRefresh = PanelRefreshGate()
    @State private var displayedAccount: String?
    @State private var displayedRecordsKey = ""
    @State private var statisticsRevision = 0
    @State private var week = true
    @State private var qqRankPeriod = 2
    @State private var pluginRankPeriod: Int?
    @State private var records: [PlayRecordItem] = []
    @State private var isLoadingRecords = false
    @State private var recordError: String?
    @State private var detail: NeteaseAPI.UserDetailResponse?
    @State private var detailFailed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showsLibrary: Bool { rankingOnly ? isTargetSignedIn : aggregate.hasLibrary }

    private let rankingOnly: Bool
    private let targetProvider: MusicProvider?

    init(rankingOnly: Bool = false, targetProvider: MusicProvider? = nil) {
        self.rankingOnly = rankingOnly
        self.targetProvider = targetProvider
    }

    private var activeProvider: MusicProvider { targetProvider ?? account.provider }
    private var targetAccount: MusicAccount? { targetProvider.flatMap { aggregate.account(of: $0) } }
    private var isTargetSignedIn: Bool {
        guard let targetProvider, targetProvider != account.provider else { return account.profile != nil }
        return targetAccount != nil
    }
    private var targetAvatarURL: String? {
        guard let targetProvider, targetProvider != account.provider else { return account.profile?.avatarUrl }
        return targetAccount?.avatarURL
    }
    private var targetDisplayName: String {
        guard let targetProvider, targetProvider != account.provider else {
            return account.profile?.nickname ?? activeProvider.name
        }
        guard let name = targetAccount?.nickname, !name.isEmpty else { return activeProvider.name }
        return name
    }

    var body: some View {
        Group {
            if showsLibrary {
                ProfileDetailPage(artworkBackdropURL: rankingOnly ? targetAvatarURL : libraryEntries.first?.avatarURL,
                                  usesArtworkBackdrop: true) {
                    if !rankingOnly {
                        libraryHeader
                            .padding(.horizontal, layout.contentInset)
                            .padding(.top, Theme.Spacing.component)
                            .accessibilityIdentifier("accountPageHeader")
                    }
                    if rankingOnly, !activeProvider.isBuiltIn, activeProvider.supports(.profileStatistics) {
                        pluginStatistics.padding(.horizontal, layout.contentInset)
                    }
                    if rankingOnly, activeProvider.supports(.playRanking) {
                        rankingHeader.padding(.horizontal, layout.contentInset)
                        rankingSongs
                    }
                    if !rankingOnly {
                        AggregateLibrarySections(sectionSpacing: layout.sectionSpacing)
                    }
                    PlayerClearanceSpacer()
                }
                .id(rankingOnly ? "\(activeProvider.rawValue):\(statisticsUserID ?? 0)" : libraryEntries.map(\.provider.rawValue).joined())
                .accessibilityIdentifier("accountProfileScroll")
                .transition(.opacity)
            } else {
                ProfileDetailPage(usesArtworkBackdrop: true) {
                    PlaylistDetailHero(artworkURL: nil, title: String(localized: "资料库"),
                                           subtitle: String(localized: "登录\(account.provider.name)"), avatarURL: nil,
                                           metadataText: String(localized: "同步喜爱歌曲、播放列表与收藏"),
                                           circularArtwork: true, showsAvatar: false) {
                        profileActions
                    }
                    if account.provider.supports(.accountSync) {
                        SyncedLoginButtons().padding(.horizontal, layout.contentInset)
                    }
                    PlayerClearanceSpacer()
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.standard, value: showsLibrary)
        .navigationTitle(rankingOnly ? (activeProvider.isBuiltIn ? "播放排行" : "\(activeProvider.name) 听歌统计") : "")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(NotificationCenter.default.publisher(for: .panelDataChanged)) { _ in
            // Playback reports invalidate statistics even inside their normal cache lifetime.
            statisticsRevision += 1
        }
        .panelRefresh(key: "account:\(activeProvider.rawValue):\(statisticsUserID ?? 0):\(account.sessionRevision):\(week):\(selectedPeriod):\(account.libraryRevision):\(statisticsRevision)") { force in
            let currentKey = "\(activeProvider.rawValue):\(statisticsUserID ?? 0)"
            if displayedAccount != currentKey {
                displayedAccount = currentKey
                detail = nil; records = []; detailFailed = false
                detailRefresh.invalidate(); recordsRefresh.invalidate()
            }
            async let profile: Void = loadDetail(force: force)
            async let ranking: Void = loadRecords(force: force)
            await account.refreshLibrary(force: force)
            await account.refreshSublists(force: force)
            _ = await (profile, ranking)
        }
    }

    private var libraryEntries: [LibraryAccountEntry] { LibraryAccountEntry.enabled }

    private var statisticsUserID: Int? {
        if activeProvider == .netease && (targetProvider == nil || targetProvider == account.provider) {
            return account.authenticatedAccountID
        }
        guard let uid = aggregate.userID(of: activeProvider) else { return nil }
        return Int(uid) ?? PlatformMusicAPI.identifier(provider: activeProvider, kind: "account", value: uid)
    }

    @ViewBuilder
    private var pluginStatistics: some View {
        Group {
            if let detail {
                VStack(alignment: .leading, spacing: Theme.Spacing.control) {
                    Text(targetDisplayName).font(.headline)
                    if let count = detail.listenSongs { LabeledContent("累计听歌", value: "\(count) 首") }
                    if let level = detail.level { LabeledContent("等级", value: "\(level)") }
                    if let count = detail.profile?.playlistCount { LabeledContent("播放列表", value: "\(count)") }
                    if let count = detail.profile?.follows { LabeledContent("关注", value: "\(count)") }
                    if let count = detail.profile?.followeds { LabeledContent("粉丝", value: "\(count)") }
                }
                .monospacedDigit()
                .transition(.opacity)
            } else if detailFailed {
                Button("无法载入听歌统计，请重试") { Task { await loadDetail() } }
                    .transition(.opacity)
            } else {
                ProgressView("正在载入统计…")
                    .transition(.opacity)
            }
        }
        .contentCrossfade(on: "\(detail != nil)|\(detailFailed)")
    }

    /// Every enabled account side by side, in the user's platform order.
    private var libraryHeader: some View {
        LibraryAccountHeader(
            entries: libraryEntries,
            loginProvider: aggregate.order.first(where: { $0.supports(.login) }),
            hasCloud: aggregate.hasCloud,
            onLogin: openLogin,
            onManagePlugins: { openDestination(.sidebar(.settings)) },
            onCloud: { openDestination(.cloud) },
            onRecents: { openDestination(.recents) },
            onDownloads: { openDestination(.downloaded) }
        ) {
            if aggregate.providers.contains(where: { $0.supports(.collectionAlbums) || $0.supports(.collectionArtists) }) {
                Button { openDestination(.collections) } label: { Label("我的收藏", systemImage: "star") }
            }
            if aggregate.providers.contains(where: { $0.supports(.playRanking) }) {
                Button { openDestination(.playRanking) } label: { Label("播放排行", systemImage: "chart.bar") }
            }
        }
    }

    private var profileActions: some View {
        let hasProfile = account.profile != nil
        return PlaylistPrimaryActions(
            isSaved: false, canSave: hasProfile && aggregate.hasCloud,
            canPlay: !hasProfile || (account.provider.supports(.playRanking) ? !records.isEmpty && !isLoadingRecords : account.likedSongsPlaylist != nil),
            isSaving: false,
            onToggleSaved: { openDestination(.cloud) },
            onPlayAll: {
                if !hasProfile { openLogin() }
                else if account.provider.supports(.playRanking) { playRecords() }
                else if let liked = account.likedSongsPlaylist { openDestination(.playlist(liked.id)) }
            },
            leadingIcon: "icloud.fill",
            primaryTitle: hasProfile ? (account.provider.supports(.playRanking) ? "播放排行" : "喜爱歌曲") : "登录",
            primaryIcon: hasProfile ? "play.fill" : "person.crop.circle",
            showsSaveButton: hasProfile && aggregate.hasCloud,
            saveAccessibilityLabel: String(localized: "云盘"),
            saveAccessibilityIdentifier: "accountCloud"
        ) {
            Menu {
                Button { openDestination(.recents) } label: {
                    Label("最近播放", systemImage: "clock")
                }
                if hasProfile && (account.provider.supports(.collectionAlbums) || account.provider.supports(.collectionArtists)) {
                    Button { openDestination(.collections) } label: {
                        Label("我的收藏", systemImage: "star")
                    }
                }
                Button { openDestination(.downloaded) } label: { Label("已下载", systemImage: "arrow.down.circle") }
            } label: { PlaylistMoreLabel() }
            .accessibilityLabel("账户选项")
            .accessibilityIdentifier("accountMoreActions")
        }
    }

    private var usesVerticalRanking: Bool {
        rankingOnly || UIDevice.current.userInterfaceIdiom == .phone
    }

    private var rankingHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Spacing.component) {
                SectionHeader(title: "听歌排行", action: nil)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                rankingPeriodPicker
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.control) {
                SectionHeader(title: "听歌排行", action: nil)
                rankingPeriodPicker
            }
        }
        // The picker is a sibling of SectionHeader's own header row, so it does
        // not inherit SectionHeader's z-order. On iOS 16 the rankings shelf's
        // scroll view reaches 44pt above its layout and takes the picker's
        // taps unless this whole stack sits above the shelf. See AGENTS.md.
        .aboveHorizontalScroller()
    }

    @ViewBuilder
    private var rankingPeriodPicker: some View {
        if !pluginPeriods.isEmpty {
            Picker("排行时间", selection: Binding(get: { selectedPeriod }, set: { pluginRankPeriod = $0 })) {
                ForEach(pluginPeriods, id: \.value) { period in
                    Text(period.title).tag(period.value)
                }
            }
            .pickerStyle(.menu)
        } else if activeProvider == .qq {
            Picker("排行时间", selection: $qqRankPeriod) {
                Text("日").tag(1)
                Text("周").tag(2)
                Text("月").tag(3)
                Text("年").tag(4)
            }
            .pickerStyle(.segmented)
            .frame(width: 180)
        } else {
            Picker("排行时间", selection: $week) {
                Text("最近一周").tag(true)
                Text("全部时间").tag(false)
            }
            .pickerStyle(.segmented)
            .frame(width: 180)
        }
    }

    private var pluginPeriods: [PluginRankingPeriod] {
        PluginManager.shared.adapter(for: activeProvider)?.rankingPeriods ?? []
    }

    private var selectedPeriod: Int {
        let periods = pluginPeriods
        if let pluginRankPeriod, periods.contains(where: { $0.value == pluginRankPeriod }) { return pluginRankPeriod }
        return periods.first?.value ?? qqRankPeriod
    }

    /// Fades between periods and between the spinner and the loaded ranking.
    private var rankingSongs: some View {
        rankingSongsContent
            .contentCrossfade(on: "\(week)|\(selectedPeriod)|\(isLoadingRecords)|\(recordError != nil)|\(records.isEmpty)")
    }

    @ViewBuilder
    private var rankingSongsContent: some View {
        if isLoadingRecords {
            ProgressView("正在载入排行…")
                .frame(maxWidth: .infinity, minHeight: 220)
        } else if let recordError {
            ErrorStateView(message: recordError) { Task { await loadRecords() } }
                .frame(maxWidth: .infinity, minHeight: 220)
        } else if records.isEmpty {
            EmptyStateView(icon: "chart.bar.xaxis", title: "无听歌排行")
                .frame(maxWidth: .infinity, minHeight: 220)
        } else {
            let playCounts = Dictionary(records.map { ($0.song.id, $0.playCount) },
                                        uniquingKeysWith: { first, _ in first })
            MusicTrackPanel(tracks: records.map(\.song), scrollsHorizontally: !usesVerticalRanking,
                            context: .recents, showsRowSeparators: false, trailingText: { track in
                playCounts[track.id].map { String(localized: "\($0) 次") }
            })
            .accessibilityIdentifier("accountRankingScroll")
        }
    }

    @MainActor
    private func loadDetail(force: Bool = true) async {
        guard activeProvider.supports(.profileStatistics), let uid = statisticsUserID else { return }
        let target = activeProvider
        guard let ticket = detailRefresh.begin(key: "\(target.rawValue):\(uid):\(SidebarResources.playbackRevision):\(statisticsRevision)", lifetime: 60, force: force) else { return }
        var success = false
        defer { detailRefresh.finish(ticket, success: success) }
        do {
            let fetched = try await MusicProviderContext.scope(target) {
                try await NeteaseAPI.userDetail(uid: uid)
            }
            guard detailRefresh.accepts(ticket), activeProvider == target, statisticsUserID == uid else { return }
            detail = fetched
            detailFailed = false
            success = true
        } catch {
            guard detailRefresh.accepts(ticket), activeProvider == target, statisticsUserID == uid else { return }
            detailFailed = true
        }
    }

    private func playRecords(startAt track: Track? = nil) {
        PlayerService.shared.play(tracks: records.map(\.song), source: .none,
                                  startAt: track, context: .recents)
    }

    @MainActor
    private func loadRecords(force: Bool = true) async {
        guard activeProvider.supports(.playRanking), isTargetSignedIn, let uid = statisticsUserID else {
            isLoadingRecords = false
            return
        }
        let target = activeProvider
        let requestedWeek = week
        let period = selectedPeriod
        let binding = "\(target.rawValue):\(uid)"
        let key = "\(binding):\(week):\(period)"
        guard let ticket = recordsRefresh.begin(key: "\(key):\(SidebarResources.playbackRevision):\(statisticsRevision)", lifetime: 300, force: force) else { return }
        if displayedRecordsKey != key { records = []; displayedRecordsKey = key }
        recordError = nil
        isLoadingRecords = records.isEmpty
        var success = false
        defer {
            if recordsRefresh.isCurrent(ticket) { isLoadingRecords = false }
            recordsRefresh.finish(ticket, success: success)
        }
        do {
            let fetched: [PlayRecordItem] = try await MusicProviderContext.scope(target) {
                if target == .qq {
                    return try await PlatformMusicAPI.shared.qqListeningRank(period: period)
                } else if let plugin = PluginManager.shared.adapter(for: target), !plugin.rankingPeriods.isEmpty {
                    return try await plugin.listeningRank(period: period)
                } else {
                    return try await NeteaseAPI.playRecords(uid: uid, week: requestedWeek)
                }
            }
            guard recordsRefresh.accepts(ticket), activeProvider == target, statisticsUserID == uid,
                  week == requestedWeek, selectedPeriod == period else { return }
            records = fetched
            success = true
            isLoadingRecords = false
        } catch {
            guard recordsRefresh.accepts(ticket), activeProvider == target, statisticsUserID == uid,
                  week == requestedWeek, selectedPeriod == period else { return }
            recordError = "无法载入听歌排行，请重试。"
            isLoadingRecords = false
        }
    }
}
#endif
