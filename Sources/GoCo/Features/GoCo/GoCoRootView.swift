#if os(iOS)
import GoCoMusicKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public struct GoCoRootView: View {
    @StateObject private var model = GoCoPickerModel()
    @StateObject private var pluginImport = PluginInstallFlow()
    @StateObject private var filePicker = FilePicker()
    @ObservedObject private var bridge = WatchCompanionBridge.shared
    @ObservedObject private var player = PlayerService.shared
    @ObservedObject private var updater = IOSUpdater.shared
    @ObservedObject private var settings = SettingsManager.shared
    @Namespace private var nowPlayingTransition
    @AppStorage("goco.picker.selection.v1") private var savedSelection = Data()
    @AppStorage("goco.picker.recent.v1") private var savedRecent = Data()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearchFocused: Bool
    private var phoneLayout = PhonePageLayout()

    @State private var selection: [GoCoPickerTrack] = []
    @State private var recent: [GoCoPickerTrack] = []
    @State private var sheet: Sheet?
    @State private var feedback: Feedback?
    @State private var pendingFeedback: Feedback?
    @State private var refreshCount = 0
    @State private var hasRestoredSelection = false
    @State private var pendingPlayerDestination: (() -> Void)?
    @State private var playerRoutes: [Destination] = []

    private enum Sheet: Identifiable {
        case selection, watch, settings, accounts, playlist(GoCoPickerPlaylist)

        var id: String {
            switch self {
            case .selection: "selection"
            case .watch: "watch"
            case .settings: "settings"
            case .accounts: "accounts"
            case .playlist(let playlist): "playlist-\(playlist.id)"
            }
        }
    }

    private struct Feedback: Identifiable {
        var id: String { title + message }
        let title: String
        let message: String
    }

    private struct SearchRequest: Equatable {
        let query: String
        let filter: GoCoPickerFilter
        let provider: MusicProvider?
        let refreshCount: Int
    }

    private var searchRequest: SearchRequest {
        SearchRequest(query: model.query.trimmingCharacters(in: .whitespacesAndNewlines),
                      filter: model.filter, provider: model.provider, refreshCount: refreshCount)
    }

    private var selectedIDs: Set<String> { Set(selection.map(\.id)) }

    private var canSend: Bool {
        bridge.isSupported && bridge.isPaired && bridge.isWatchAppInstalled
    }

    /// The app's intended scheme, read on this ancestor so pushed pages cannot invert it.
    private var resolvedColorScheme: ColorScheme {
        settings.appearance.colorScheme ?? colorScheme
    }

    public init() {}

    public var body: some View {
        nowPlayingRoot
            .modifier(ScreenAwake(enabled: settings.keepNowPlayingAwake && player.showNowPlaying))
            .environmentObject(AccountStore.shared)
            .environmentObject(settings)
            .environmentObject(ToastCenter.shared)
            .environmentObject(player)
            .tint(Theme.accent)
            .preferredColorScheme(settings.appearance.colorScheme)
            .modifier(PluginInterfaceHost())
            .modifier(PluginInstallPresenter(flow: pluginImport))
            .onOpenURL { url in
                guard url.isFileURL, ["codaplugin", "gocoplugin"].contains(url.pathExtension.lowercased()) else { return }
                pluginImport.stage {
                    await PluginManager.shared.bootstrap()
                    return try await PluginManager.shared.stage(fileAt: url)
                }
            }
            .task {
                PluginCloudSync.shared.activate()
                if CloudSyncEngine.shared.isEnabled && PluginCloudSync.shared.enabled {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            }
    }

    @ViewBuilder
    private var nowPlayingRoot: some View {
        if #available(iOS 18.0, *) {
            browseStack
                .fullScreenCover(isPresented: $player.showNowPlaying, onDismiss: finishPlayerDismissal) {
                    nowPlayingPresentation
                        .navigationTransition(.zoom(sourceID: NowPlayingTransitionID.surface, in: nowPlayingTransition))
                }
        } else {
            browseStack.background {
                OverFullScreenCover(isPresented: $player.showNowPlaying, onDismiss: finishPlayerDismissal) {
                    nowPlayingPresentation
                        .transaction { transaction in
                            guard CoverRotation.isActive else { return }
                            transaction.animation = nil
                            transaction.disablesAnimations = true
                        }
                        .background(CoverRotationBackdrop())
                        .environment(\.nowPlayingTransitionNamespace, nowPlayingTransition)
                        .environmentObject(AccountStore.shared)
                        .environmentObject(settings)
                        .environmentObject(ToastCenter.shared)
                        .environmentObject(player)
                        .environment(\.scenePhase, scenePhase)
                }
            }
        }
    }

    @ViewBuilder
    private var nowPlayingPresentation: some View {
        if #available(iOS 16.4, *) {
            playerContent.presentationBackground(.clear)
        } else {
            playerContent
        }
    }

    private var playerContent: some View {
        IOSNowPlayingPresentation(
            isPresented: $player.showNowPlaying,
            deferDismissCompletion: { pendingPlayerDestination = $0 }
        ) {
            // The player is the Coda player, unchanged: its backdrop is dark
            // artwork, its lyrics are white, and its accent is the system one.
            // No brand tint or forced scheme is pushed into it from here.
            NowPlayingView(onOpenDestination: openPlayerDestination, backgroundColorScheme: resolvedColorScheme)
        }
        .modifier(NowPlayingLoginPresenter())
        .modifier(ToastOverlay())
    }

    private var browseStack: some View {
        NavigationStack(path: $playerRoutes) {
            browseContent
                .modifier(DestinationsModifier())
                .toolbar { toolbarItems }
        }
        .environment(\.compactWindowLayout, true)
        .environment(\.openDestination, openPlayerDestination)
        .environment(\.nowPlayingTransitionNamespace, nowPlayingTransition)
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Picker("音乐平台", selection: $model.provider) {
                    Text("全部平台").tag(nil as MusicProvider?)
                    ForEach(MusicProvider.allCases, id: \.self) { provider in
                        Text(provider.name).tag(Optional(provider))
                    }
                }
                Button("管理平台账号") { present(.accounts) }
                PluginBrowseActions(open: openPlayerDestination)
            } label: {
                Image(systemName: "music.note")
            }
            .accessibilityLabel(model.provider?.name ?? "音乐平台")
            .accessibilityIdentifier("goco.providers")

            Button {
                present(.watch)
            } label: {
                Image(systemName: "applewatch")
                    .overlay(alignment: .topTrailing) {
                        Circle()
                            .fill(canSend ? Theme.accent : Color.secondary.opacity(0.5))
                            .frame(width: 7, height: 7)
                    }
            }
            .accessibilityLabel("手表管理")
            .accessibilityValue(canSend ? "已配对" : "未连接")
            .accessibilityIdentifier("goco.watch")

            Button {
                present(.settings)
            } label: {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("设置")
            .accessibilityIdentifier("goco.settings")
        }
    }

    private var browseContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                VStack(alignment: .leading, spacing: Theme.Spacing.control) {
                    searchField
                        .padding(.horizontal, phoneLayout.contentInset)
                    if let selectedProvider = model.provider {
                        activeProviderChip(selectedProvider)
                            .padding(.horizontal, phoneLayout.contentInset)
                    }
                    filters
                }
                .padding(.top, Theme.Spacing.small)

                results
                PlayerClearanceSpacer()
            }
            .padding(.bottom, phoneLayout.contentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .refreshable {
            await model.refresh()
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.LikedMusic.background(colorScheme))
        .navigationTitle("GoCo")
        .navigationBarTitleDisplayMode(.large)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isSearchFocused { bottomControls }
        }
        .modifier(PlaybackLifecycle())
        .modifier(ToastOverlay())
        .filePickerHost(filePicker)
        .task {
            if SettingsManager.shared.autoCheckUpdates, !GoCoIdentity.releaseRepository.isEmpty {
                updater.check(interactive: false)
            }
            await WatchCompanionBridge.shared.syncDirtyPlaylists()
            await model.syncAllFollowedPlaylists()
        }
        .task(id: searchRequest) {
            if !hasRestoredSelection { restoreSelection() }
            if !searchRequest.query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(250)) }
                catch { return }
            }
            await model.refresh()
        }
        .onChange(of: selection.map(\.id)) { _ in
            if let data = try? JSONEncoder().encode(selection) { savedSelection = data }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                if CloudSyncEngine.shared.isEnabled { PluginCloudSync.shared.request() }
                refreshCount += 1
                Task {
                    await WatchCompanionBridge.shared.syncDirtyPlaylists()
                    await model.syncAllFollowedPlaylists()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: PluginSourceDirectory.didChange).receive(on: DispatchQueue.main)) { _ in
            if let provider = model.provider, !MusicProvider.allCases.contains(provider) { model.provider = nil }
            refreshCount += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: MusicProvider.builtInSourcesDidChange).receive(on: DispatchQueue.main)) { _ in
            if let provider = model.provider, !MusicProvider.allCases.contains(provider) { model.provider = nil }
            refreshCount += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .gocoPlaylistsDidChange)) { _ in
            Task { await model.refresh() }
        }
        .sheet(item: $sheet, onDismiss: {
            feedback = pendingFeedback
            pendingFeedback = nil
        }) { destination in
            sheetContent(destination)
        }
        .sheet(isPresented: Binding(
            get: { sheet == nil && updater.showSheet },
            set: { if !$0 { updater.showSheet = false } }
        )) {
            IOSUpdaterSheet()
        }
        .alert(item: $feedback) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message))
        }
    }

    private func activeProviderChip(_ selectedProvider: MusicProvider) -> some View {
        HStack(spacing: Theme.Spacing.small) {
            PlatformMark(provider: selectedProvider, size: 14)
                .foregroundStyle(Theme.accent)
            Text("仅看 \(selectedProvider.name)")
                .font(Theme.Typography.caption.weight(.medium))
            Button {
                model.provider = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("显示全部平台")
        }
        .padding(.horizontal, Theme.Spacing.control)
        .padding(.vertical, 6)
        .background(.primary.opacity(0.06), in: Capsule())
    }

    private var searchField: some View {
        HStack(spacing: Theme.Spacing.small) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField(model.provider.map { "在\($0.name)中搜索" } ?? "搜索歌曲、歌手、歌单", text: $model.query)
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($isSearchFocused)
                .submitLabel(.search)
                .onSubmit { isSearchFocused = false }
                .accessibilityIdentifier("goco.search")

            if !model.query.isEmpty {
                Button {
                    model.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("清除搜索")
            } else if isSearchFocused {
                Button("完成") { isSearchFocused = false }
                    .font(Theme.Typography.caption.weight(.semibold))
                    .buttonStyle(.pressable)
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 44)
            }
        }
        .padding(.leading, Theme.Spacing.component)
        .padding(.trailing, model.query.isEmpty ? Theme.Spacing.component : Theme.Spacing.tight)
        .frame(minHeight: 44)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Theme.Radius.large))
        .accessibilityElement(children: .contain)
    }

    private var filters: some View {
        Picker("筛选", selection: $model.filter) {
            Text("全部").tag(GoCoPickerFilter.all)
            Text("我喜欢").tag(GoCoPickerFilter.favorites)
            Text("歌单").tag(GoCoPickerFilter.playlists)
            Text("本地").tag(GoCoPickerFilter.local)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, phoneLayout.contentInset)
        .onChange(of: model.filter) { _ in isSearchFocused = false }
    }

    @ViewBuilder
    private var results: some View {
        let isHome = model.filter == .all && searchRequest.query.isEmpty
        let hasContent = !model.tracks.isEmpty || !model.playlists.isEmpty || (isHome && !recent.isEmpty)
        VStack(alignment: .leading, spacing: Theme.Spacing.largeSection) {
            if model.filter == .local || (isHome && !hasContent && !model.isLoading) {
                importButton
                    .padding(.horizontal, phoneLayout.contentInset)
            }

            if let error = model.error {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.control) {
                    Text(error)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("重试") { refreshCount += 1 }
                        .font(Theme.Typography.caption.weight(.semibold))
                        .buttonStyle(.pressable)
                        .foregroundStyle(Theme.accent)
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, Theme.Spacing.control)
                .padding(.vertical, Theme.Spacing.tight)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Theme.Radius.large))
                .padding(.horizontal, phoneLayout.contentInset)
            }

            if isHome, !recent.isEmpty {
                recentShelf(recent)
            }

            if !model.tracks.isEmpty {
                tracksSection(tracksTitle, tracks: model.tracks)
                    .padding(.horizontal, phoneLayout.contentInset)
                if !searchRequest.query.isEmpty, model.hasMore {
                    GoCoLoadMoreButton { await model.loadMore() }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, phoneLayout.contentInset)
                }
            }

            if !model.playlists.isEmpty {
                playlistsSection(model.playlists, horizontal: isHome)
            }

            if model.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .accessibilityLabel("正在加载")
            } else if !hasContent {
                emptyState
                    .padding(.horizontal, phoneLayout.contentInset)
            }
        }
    }

    private var tracksTitle: String {
        switch model.filter {
        case .favorites: "我喜欢"
        case .local: "本地音乐"
        default: "歌曲"
        }
    }

    private var importButton: some View {
        Button(action: importFiles) {
            Label("从文件导入", systemImage: "square.and.arrow.down")
                .font(Theme.Typography.secondary.weight(.semibold))
                .frame(minHeight: 44)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Spacing.control)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Theme.Radius.large))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .foregroundStyle(Theme.accent)
        .accessibilityIdentifier("goco.import")
    }

    private var emptyStateTitle: String {
        if !searchRequest.query.isEmpty {
            return "没有搜索结果"
        }
        switch model.filter {
        case .all: return "选一张唱片"
        case .favorites: return "还没有喜欢的歌曲"
        case .playlists: return "还没有歌单"
        case .local: return "还没有本地音乐"
        }
    }

    private var emptyStateMessage: String {
        if !searchRequest.query.isEmpty {
            return "试试歌曲名、歌手名或歌单名。"
        }
        switch model.filter {
        case .all: return "搜索音乐平台，或导入本地音频。"
        case .favorites: return "登录音乐平台后，可在这里选择收藏的歌曲。"
        case .playlists: return "从已选歌曲创建歌单，或登录查看平台歌单。"
        case .local: return "可导入 MP3、M4A 和 FLAC 文件。"
        }
    }

    private var emptyState: some View {
        EmptyStateView(icon: "music.note.list", title: LocalizedStringKey(emptyStateTitle),
                       subtitle: LocalizedStringKey(emptyStateMessage))
            .frame(maxWidth: .infinity, minHeight: 240)
    }

    private func recentShelf(_ tracks: [GoCoPickerTrack]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.control) {
            SectionHeader(title: "最近选择")
                .padding(.horizontal, phoneLayout.contentInset)
            let selected = selectedIDs
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Theme.Spacing.control) {
                    ForEach(tracks) { song in
                        GoCoRecentTrackCard(song: song, isSelected: selected.contains(song.id)) {
                            toggle(song)
                        } play: {
                            play(tracks, from: song)
                        }
                        .contextMenu {
                            if song.track.isGoCoLocal {
                                Button("从本地曲库删除", systemImage: "trash", role: .destructive) {
                                    selection.removeAll { $0.id == song.id }
                                    recent.removeAll { $0.id == song.id }
                                    Task { try? await model.deleteLocalTrack(song) }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, phoneLayout.contentInset)
            }
        }
    }

    private func tracksSection(_ title: String, tracks: [GoCoPickerTrack]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.control) {
            SectionHeader(title: LocalizedStringKey(title))
            let selected = selectedIDs
            LazyVStack(spacing: 0) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, song in
                    GoCoTrackRow(song: song, isSelected: selected.contains(song.id)) {
                        toggle(song)
                    } play: {
                        play(tracks, from: song)
                    }
                    .contextMenu {
                        if song.track.isGoCoLocal {
                            Button("从本地曲库删除", systemImage: "trash", role: .destructive) {
                                selection.removeAll { $0.id == song.id }
                                recent.removeAll { $0.id == song.id }
                                Task { try? await model.deleteLocalTrack(song) }
                            }
                        }
                    }
                    if index < tracks.count - 1 {
                        Divider()
                            .padding(.leading, 84)
                    }
                }
            }
            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
        }
    }

    private func playlistsSection(_ playlists: [GoCoPickerPlaylist], horizontal: Bool) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.control) {
            SectionHeader(title: "歌单")
                .padding(.horizontal, horizontal ? phoneLayout.contentInset : 0)
            if horizontal {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Theme.Spacing.control) {
                        ForEach(playlists) { playlist in
                            playlistCard(playlist)
                                .frame(width: 148)
                        }
                    }
                    .padding(.horizontal, phoneLayout.contentInset)
                }
            } else {
                CardGrid {
                    ForEach(playlists) { playlist in
                        playlistCard(playlist)
                    }
                }
            }
        }
        .padding(.horizontal, horizontal ? 0 : phoneLayout.contentInset)
    }

    private func playlistCard(_ playlist: GoCoPickerPlaylist) -> some View {
        Button {
            present(.playlist(playlist))
        } label: {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { GoCoCover(url: playlist.artworkURL, symbol: "music.note.list") }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous)
                            .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                    }
                Text(playlist.title)
                    .font(Theme.Typography.body.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .lineLimit(2, reservesSpace: true)
                    .foregroundStyle(.primary)
                Text(playlist.subtitle)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.interactiveCard)
    }

    private var bottomControls: some View {
        VStack(spacing: Theme.Layout.FloatingChrome.barSpacing) {
            IOSMiniPlayerBar(presentation: .legacyOverlay)
                .frame(height: Theme.Layout.FloatingChrome.miniPlayerHeight)
                .nowPlayingTransitionSource(in: nowPlayingTransition)

            if !selection.isEmpty {
                selectionBar
            }
        }
        .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
        .padding(.top, Theme.Spacing.small)
        .padding(.bottom, Theme.Layout.FloatingChrome.bottomMargin)
    }

    private var selectionBar: some View {
        Button {
            present(.selection)
        } label: {
            HStack(spacing: Theme.Spacing.control) {
                ZStack(alignment: .leading) {
                    ForEach(Array(selection.prefix(3).enumerated()), id: \.element.id) { index, item in
                        GoCoCover(url: item.artworkURL)
                            .frame(width: 32, height: 32)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                                    .strokeBorder(Theme.LikedMusic.background(colorScheme), lineWidth: 2)
                            }
                            .offset(x: CGFloat(index) * 17)
                    }
                }
                .frame(width: 32 + CGFloat(min(selection.count - 1, 2)) * 17, height: 32, alignment: .leading)
                .accessibilityHidden(true)

                Text("已选 \(selection.count) 首")
                    .font(Theme.Typography.cardTitle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up")
                    .font(Theme.Typography.secondary.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, Theme.Spacing.control)
            .frame(minHeight: Theme.Layout.FloatingChrome.miniPlayerHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .blocksTouchPassThrough(in: Capsule())
        .modifier(FloatingGlassSurface(shape: Capsule()))
        .accessibilityLabel("待传歌曲，已选 \(selection.count) 首")
        .accessibilityIdentifier("goco.selection")
    }

    @ViewBuilder
    private func sheetContent(_ destination: Sheet) -> some View {
        switch destination {
        case .selection:
            GoCoSelectionSheet(
                selected: $selection,
                canSend: canSend,
                encoding: bridge.syncConfig.qualityPolicy.transferEncoding,
                transfer: { items in
                    try await model.transfer(items)
                },
                save: { items, name in
                    try await model.save(items, name: name)
                    refreshCount += 1
                },
                play: { items in play(items, from: items.first) },
                finish: { message in
                    pendingFeedback = Feedback(title: "已提交", message: message)
                    sheet = nil
                }
            )
            .presentationDetents([.medium, .large])
        case .watch:
            panel("手表") { GoCoWatchManagementView() }
        case .settings:
            panel("设置") { GoCoSettingsView() }
        case .accounts:
            panel("账号管理") { GoCoAccountsView() }
        case .playlist(let playlist):
            GoCoPickerPlaylistSheet(
                playlist: playlist,
                model: model,
                selection: $selection,
                play: { items, item in play(items, from: item) }
            )
        }
    }

    private func panel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            content()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成") { sheet = nil }
                    }
                }
        }
    }

    private func present(_ destination: Sheet) {
        isSearchFocused = false
        sheet = destination
    }

    private func openPlayerDestination(_ destination: Destination) {
        if player.showNowPlaying {
            pendingPlayerDestination = { playerRoutes.append(destination) }
            player.showNowPlaying = false
        } else {
            playerRoutes.append(destination)
        }
    }

    private func finishPlayerDismissal() {
        let action = pendingPlayerDestination
        pendingPlayerDestination = nil
        action?()
    }

    private func restoreSelection() {
        hasRestoredSelection = true
        selection = (try? JSONDecoder().decode([GoCoPickerTrack].self, from: savedSelection)) ?? []
        recent = (try? JSONDecoder().decode([GoCoPickerTrack].self, from: savedRecent)) ?? []
    }

    private func toggle(_ song: GoCoPickerTrack) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            if selectedIDs.contains(song.id) {
                selection.removeAll { $0.id == song.id }
            } else {
                selection.append(song)
                recent.removeAll { $0.id == song.id }
                recent.insert(song, at: 0)
                recent = Array(recent.prefix(12))
                if let data = try? JSONEncoder().encode(recent) { savedRecent = data }
            }
        }
    }

    private func play(_ items: [GoCoPickerTrack], from item: GoCoPickerTrack?) {
        guard let item else { return }
        PlayerService.shared.play(tracks: items.map(\.track), source: .none, startAt: item.track)
    }

    private func importFiles() {
        isSearchFocused = false
        let types = [UTType.mp3, .mpeg4Audio] + [UTType(filenameExtension: "flac")].compactMap { $0 }
        filePicker.present(types, asCopy: true, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task {
                    await model.importFiles(urls)
                    model.query = ""
                    model.filter = .local
                    refreshCount += 1
                }
            case .failure(let error):
                feedback = Feedback(title: "无法导入音乐", message: error.localizedDescription)
            }
        }
    }
}

private struct PluginBrowseActions: View {
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var aggregate = AggregateMode.shared
    let open: (Destination) -> Void

    var body: some View {
        let browsingPlugins = aggregate.browsingProviders.filter { !$0.isBuiltIn }
        let signedInPlugins = aggregate.providers.filter { !$0.isBuiltIn }
        if browsingPlugins.contains(where: {
            !$0.homeModules.isEmpty || $0.supports(.dailySongs) || $0.supports(.recommendedPlaylists)
                || $0.supports(.recommendedSongs) || $0.supports(.personalFM)
                || $0.supports(.newAlbums) || $0.supports(.topArtists)
        }) {
            Button { open(.sidebar(.home)) } label: { Label("音乐推荐", systemImage: "music.note.list") }
        }
        if ExploreCatalog.providers.contains(where: { PluginManager.shared.adapter(for: $0)?.supportsExplore == true }) {
            Button { open(.sidebar(.search)) } label: { Label("探索歌单", systemImage: "square.grid.2x2") }
        }
        if browsingPlugins.contains(where: { $0.supports(.toplists) }) {
            Button { open(.toplists) } label: { Label("排行榜", systemImage: "chart.line.uptrend.xyaxis") }
        }
        if signedInPlugins.contains(where: { $0.supports(.cloud) }) {
            Button { open(.cloud) } label: { Label("音乐云盘", systemImage: "icloud") }
        }
        if signedInPlugins.contains(where: { $0.supports(.recentPlays) }) {
            Button { open(.recents) } label: { Label("最近播放", systemImage: "clock") }
        }
        if signedInPlugins.contains(where: { $0.supports(.collectionAlbums) || $0.supports(.collectionArtists) }) {
            Button { open(.collections) } label: { Label("收藏与关注", systemImage: "star") }
        }
        ForEach(signedInPlugins.filter { $0.supports(.playRanking) || $0.supports(.profileStatistics) }, id: \.self) { provider in
            Button { open(.providerPlayRanking(provider)) } label: {
                Label("\(provider.name)听歌统计", systemImage: "chart.bar")
            }
        }
    }
}
#endif
