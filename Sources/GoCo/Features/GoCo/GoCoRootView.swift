#if os(iOS)
import GoCoMusicKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public struct GoCoRootView: View {
    @StateObject private var model = GoCoPickerModel()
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
    @FocusState private var isSearchFocused: Bool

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

    private var highlightedArtwork: URL? {
        selection.last?.artworkURL
            ?? player.currentTrack?.album.picUrl.flatMap(URL.init(string:))
            ?? model.tracks.first?.artworkURL
            ?? recent.first?.artworkURL
    }

    public init() {}

    public var body: some View {
        nowPlayingRoot
            .modifier(ScreenAwake(enabled: settings.keepNowPlayingAwake && player.showNowPlaying))
            .environmentObject(AccountStore.shared)
            .environmentObject(settings)
            .environmentObject(ToastCenter.shared)
            .environmentObject(player)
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
            NowPlayingView(onOpenDestination: openPlayerDestination, backgroundColorScheme: .dark)
        }
        .modifier(NowPlayingLoginPresenter())
        .modifier(ToastOverlay())
    }

    private var browseStack: some View {
        NavigationStack(path: $playerRoutes) {
            browseContent
                .toolbar(.hidden, for: .navigationBar)
                .modifier(DestinationsModifier())
        }
        .environment(\.compactWindowLayout, true)
        .environment(\.openDestination, openPlayerDestination)
        .environment(\.nowPlayingTransitionNamespace, nowPlayingTransition)
    }

    private var browseContent: some View {
        VStack(spacing: 0) {
            header
            searchField
                .padding(.horizontal, 18)
                .padding(.bottom, 12)
            filters
            ScrollView {
                results
                    .frame(maxWidth: 720)
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 22)
                    .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await model.refresh() }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isSearchFocused { bottomControls }
        }
        .background {
            GoCoArtworkWash(url: highlightedArtwork)
                .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .tint(GoCoShelfStyle.accent)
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
                refreshCount += 1
                Task {
                    await WatchCompanionBridge.shared.syncDirtyPlaylists()
                    await model.syncAllFollowedPlaylists()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gocoPlaylistsDidChange)) { _ in
            Task { await model.refresh() }
        }
        .sheet(item: $sheet, onDismiss: {
            feedback = pendingFeedback
            pendingFeedback = nil
        }) { destination in
            sheetContent(destination)
                .preferredColorScheme(.dark)
                .tint(GoCoShelfStyle.accent)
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

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("GoCo")
                .font(.system(size: 37, weight: .black, design: .default))
                .tracking(-2.6)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 8)

            Menu {
                Picker("音乐平台", selection: $model.provider) {
                    Text("全部平台").tag(nil as MusicProvider?)
                    ForEach(MusicProvider.allCases, id: \.self) { provider in
                        Text(provider.name).tag(Optional(provider))
                    }
                }
                Button("管理平台账号") { present(.accounts) }
            } label: {
                Label(model.provider?.name ?? "平台", systemImage: "music.note")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 44, height: 44)
                    .background(GoCoShelfStyle.surface, in: Circle())
            }
            .accessibilityLabel(model.provider?.name ?? "音乐平台")
            .accessibilityIdentifier("goco.providers")

            Button {
                present(.watch)
            } label: {
                Image(systemName: "applewatch")
                    .font(.system(size: 21, weight: .medium))
                    .frame(width: 44, height: 44)
                    .background(GoCoShelfStyle.surface, in: Circle())
                    .overlay(alignment: .topTrailing) {
                        Circle()
                            .fill(canSend ? GoCoShelfStyle.accent : GoCoShelfStyle.muted)
                            .frame(width: 8, height: 8)
                            .overlay { Circle().strokeBorder(GoCoShelfStyle.background, lineWidth: 1.5) }
                            .padding(5)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("手表管理")
            .accessibilityValue(canSend ? "已配对" : "未连接")
            .accessibilityIdentifier("goco.watch")

            Button {
                present(.settings)
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 44, height: 44)
                    .background(GoCoShelfStyle.surface, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("设置")
            .accessibilityIdentifier("goco.settings")
        }
        .foregroundStyle(GoCoShelfStyle.ink)
        .padding(.horizontal, 18)
        .padding(.top, 4)
        .padding(.bottom, 16)
    }

    private var searchField: some View {
        HStack(spacing: 11) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(GoCoShelfStyle.muted)
                .accessibilityHidden(true)

            TextField("搜索歌曲、歌手、歌单", text: $model.query)
                .font(.body)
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
                        .foregroundStyle(GoCoShelfStyle.muted)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            } else if isSearchFocused {
                Button("完成") { isSearchFocused = false }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(GoCoShelfStyle.accent)
                    .frame(minHeight: 44)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, model.query.isEmpty ? 14 : 2)
        .frame(minHeight: 48)
        .background(GoCoShelfStyle.surface, in: RoundedRectangle(cornerRadius: 13))
    }

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                filterButton(.all, title: "全部", icon: "square.grid.2x2")
                filterButton(.favorites, title: "我喜欢", icon: "heart")
                filterButton(.playlists, title: "歌单", icon: "music.note.list")
                filterButton(.local, title: "本地", icon: "folder")
            }
            .padding(.horizontal, 18)
        }
        .scrollIndicators(.hidden)
        .padding(.bottom, 6)
    }

    private func filterButton(_ filter: GoCoPickerFilter, title: String, icon: String) -> some View {
        let isCurrent = model.filter == filter
        return Button {
            model.filter = filter
            isSearchFocused = false
        } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .fixedSize()
                .padding(.horizontal, 13)
                .frame(minHeight: 44)
                .foregroundStyle(isCurrent ? GoCoShelfStyle.background : GoCoShelfStyle.ink)
                .background(isCurrent ? GoCoShelfStyle.ink : GoCoShelfStyle.surface, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    @ViewBuilder
    private var results: some View {
        let isHome = model.filter == .all && searchRequest.query.isEmpty
        VStack(alignment: .leading, spacing: 21) {
            if model.filter == .local || isHome {
                importButton
            }

            if let error = model.error {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(GoCoShelfStyle.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("重试") { refreshCount += 1 }
                        .font(.footnote.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 3)
                .background(GoCoShelfStyle.surface, in: RoundedRectangle(cornerRadius: 12))
            }

            if isHome, !recent.isEmpty {
                tracksSection("最近选择", tracks: recent)
            }

            if !model.tracks.isEmpty {
                tracksSection(tracksTitle, tracks: model.tracks)
                if !searchRequest.query.isEmpty, model.hasMore {
                    GoCoLoadMoreButton { await model.loadMore() }
                        .frame(maxWidth: .infinity)
                }
            }

            if !model.playlists.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    sectionHeading("歌单")
                    LazyVGrid(columns: grid, alignment: .leading, spacing: 18) {
                        ForEach(model.playlists) { playlist in
                            playlistCard(playlist)
                        }
                    }
                }
            }

            if model.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .accessibilityLabel("正在加载")
            } else if model.tracks.isEmpty && model.playlists.isEmpty && (!isHome || recent.isEmpty) {
                emptyState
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

    private var grid: [GridItem] {
        dynamicType.isAccessibilitySize
            ? [GridItem(.flexible(), alignment: .top)]
            : [GridItem(.adaptive(minimum: 140, maximum: 250), spacing: 12, alignment: .top)]
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(.title3.weight(.bold))
            .foregroundStyle(GoCoShelfStyle.ink)
            .accessibilityAddTraits(.isHeader)
    }

    private var importButton: some View {
        Button(action: importFiles) {
            Label("从文件导入", systemImage: "square.and.arrow.down")
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .background(GoCoShelfStyle.surface, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .foregroundStyle(GoCoShelfStyle.accent)
        .accessibilityIdentifier("goco.import")
    }

    private var emptyState: some View {
        let title: String
        let message: String
        if !searchRequest.query.isEmpty {
            title = "没有搜索结果"
            message = "试试歌曲名、歌手名或歌单名。"
        } else {
            switch model.filter {
            case .all:
                title = "选一张唱片"
                message = "搜索音乐平台，或导入本地音频。"
            case .favorites:
                title = "还没有喜欢的歌曲"
                message = "登录音乐平台后，可在这里选择收藏的歌曲。"
            case .playlists:
                title = "还没有歌单"
                message = "从已选歌曲创建歌单，或登录查看平台歌单。"
            case .local:
                title = "还没有本地音乐"
                message = "可导入 MP3、M4A 和 FLAC 文件。"
            }
        }
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(GoCoShelfStyle.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
    }

    private func tracksSection(_ title: String, tracks: [GoCoPickerTrack]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading(title)
            let selected = selectedIDs
            LazyVGrid(columns: grid, alignment: .leading, spacing: 18) {
                ForEach(tracks) { song in
                    GoCoTrackCard(song: song, isSelected: selected.contains(song.id)) {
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
        }
    }

    private func playlistCard(_ playlist: GoCoPickerPlaylist) -> some View {
        Button {
            present(.playlist(playlist))
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        GoCoCover(url: playlist.artworkURL, symbol: "music.note.list")
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(alignment: .bottomLeading) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 14, weight: .semibold))
                            .padding(9)
                            .background(.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 7))
                            .padding(8)
                    }
                Text(playlist.title)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text(playlist.subtitle)
                    .font(.caption)
                    .foregroundStyle(GoCoShelfStyle.muted)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(GoCoShelfStyle.ink)
    }

    private var bottomControls: some View {
        VStack(spacing: 7) {
            GoCoCompactPlayer {
                isSearchFocused = false
                player.showNowPlaying = true
            }
            .nowPlayingTransitionSource(in: nowPlayingTransition)

            if !selection.isEmpty {
                Button {
                    present(.selection)
                } label: {
                    HStack(spacing: 12) {
                        ZStack(alignment: .leading) {
                            ForEach(Array(selection.prefix(3).enumerated()), id: \.element.id) { index, item in
                                GoCoCover(url: item.artworkURL)
                                    .frame(width: 32, height: 32)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.black, lineWidth: 1) }
                                    .offset(x: CGFloat(index) * 17)
                            }
                        }
                        .frame(width: 32 + CGFloat(min(selection.count - 1, 2)) * 17, height: 32, alignment: .leading)
                        .accessibilityHidden(true)

                        Text("已选 \(selection.count) 首")
                            .font(.headline)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up")
                            .font(.subheadline.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(GoCoShelfStyle.background)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 54)
                    .background(GoCoShelfStyle.accent, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("待传歌曲，已选 \(selection.count) 首")
                .accessibilityIdentifier("goco.selection")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background {
            if !selection.isEmpty { GoCoShelfStyle.background.opacity(0.95) }
        }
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
#endif
