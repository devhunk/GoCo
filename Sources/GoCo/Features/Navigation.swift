import Combine
import SwiftUI

extension Notification.Name {
    static let showDownloadedMusic = Notification.Name("GoCo.showDownloadedMusic")
    static let showSettings = Notification.Name("GoCo.showSettings")
}

private struct OpenLoginKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

private struct PopDestinationKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

private struct OpenDestinationKey: EnvironmentKey {
    static let defaultValue: (Destination) -> Void = { _ in }
}

extension EnvironmentValues {
    var popDestination: (() -> Void)? {
        get { self[PopDestinationKey.self] }
        set { self[PopDestinationKey.self] = newValue }
    }

    var openLogin: () -> Void {
        get { self[OpenLoginKey.self] }
        set { self[OpenLoginKey.self] = newValue }
    }

    var openDestination: (Destination) -> Void {
        get { self[OpenDestinationKey.self] }
        set { self[OpenDestinationKey.self] = newValue }
    }
}

enum SidebarItem: Hashable {
    case downloaded
    case home
    case fm
    case search
    #if os(iOS)
    case transfer
    #endif
    case account
    case settings
    case likedSongs
    case daily
    case recents
    case collections
    case cloud
    case playlist(Int)
}

enum ArtistSection: String, Hashable {
    case songs, albums, singles, similar

    var title: String {
        switch self {
        case .songs: return String(localized: "热门歌曲")
        case .albums: return String(localized: "专辑")
        case .singles: return String(localized: "EP 与单曲")
        case .similar: return String(localized: "相似艺人")
        }
    }
}

enum QQMusicBrowseKind: Hashable {
    case songRelated(Int)
}

enum AggregatePage: Hashable {
    case daily(MusicProvider), liked(MusicProvider)
    case discovery(MusicProvider, HomeDiscoverySlot)
    case albums(MusicProvider), artists(MusicProvider)

    var provider: MusicProvider {
        switch self {
        case .daily(let provider), .liked(let provider), .discovery(let provider, _),
             .albums(let provider), .artists(let provider): return provider
        }
    }

    var title: String {
        switch self {
        case .daily(let provider): return AggregateProviderHome.dailyTitle(of: provider)
        case .liked: return String(localized: "因你喜爱")
        case .discovery(let provider, let slot): return slot.title(on: provider)
        case .albums: return String(localized: "新碟上架")
        case .artists: return String(localized: "推荐艺人")
        }
    }
}

enum LibrarySection: Hashable {
    case createdPlaylists, subscribedPlaylists, albums, artists

    var title: String {
        switch self {
        case .createdPlaylists: return String(localized: "创建的播放列表")
        case .subscribedPlaylists: return String(localized: "收藏的播放列表")
        case .albums: return String(localized: "收藏的专辑")
        case .artists: return String(localized: "关注的艺人")
        }
    }
}

struct SearchKindRoute: Hashable {
    enum Source: Hashable {
        /// The active platform outside aggregate mode.
        case current
        /// Every searched platform merged.
        case merged
        case platform(MusicProvider)
    }

    let query: String
    let kind: SearchViewModel.Tab
    let source: Source
}

enum Destination: Hashable {
    case sidebar(SidebarItem)
    case downloaded, downloadTasks
    case openSourceLicenses
    case storageSpace
    case plugins
    #if os(iOS)
    case localMusic
    case watchSync
    case runLog
    case feedback
    case about
    #endif
    case playlist(Int)
    case radarPlaylist(Int)
    case album(Int)
    case artist(Int)
    case artistSection(Int, ArtistSection)
    case daily
    case toplists
    case providerToplists(MusicProvider)
    case newAlbums
    case recommendedArtists
    case recents
    case playRanking
    case providerPlayRanking(MusicProvider)
    case collections
    case librarySection(LibrarySection)
    case cloud
    case search(String)
    case searchKind(SearchKindRoute)
    case qqBrowse(QQMusicBrowseKind)
    case exploreCategory(String)
    case aggregate(AggregatePage)
    case platformPlaylists(MusicProvider)
}

extension Destination {
    /// Only an explicit sidebar route replaces the selected root. Page links
    /// keep their own history, even when the sidebar has an equivalent entry.
    var sidebarRoot: SidebarItem? {
        guard case .sidebar(let item) = self else { return nil }
        return item
    }
}

extension Array where Element == Destination {
    mutating func appendIfNotCurrent(_ destination: Destination) {
        guard last != destination else { return }
        append(destination)
    }
}

#if os(iOS)
/// The same page content can be the initial root or a native navigation destination.
struct SidebarDestinationView: View {
    let item: SidebarItem
    var searchFocusRequested: Binding<Bool> = .constant(false)
    var onPlaylistDeleted: (() -> Void)? = nil
    @EnvironmentObject private var account: AccountStore
    @Environment(\.openLogin) private var openLogin

    @ViewBuilder
    var body: some View {
        switch item {
        case .downloaded:
            DownloadedMusicView()
        case .home:
            HomeView()
        case .fm:
            FMView()
        case .account:
            AccountDetailsView()
        case .settings:
            SettingsView(usesSharedDestinations: true)
                .navigationTitle("设置")
        case .search:
            SearchView(query: "", focusRequested: searchFocusRequested).id(account.sessionRevision)
        case .transfer:
            WatchTransferTabView()
        case .likedSongs:
            if account.likedSongsPlaylist != nil || !AggregateMode.shared.providers.isEmpty {
                LikedSongsView()
            } else {
                loginPrompt
            }
        case .daily:
            DailySongsView()
        case .recents:
            RecentsView()
        case .collections:
            CollectionsView()
        case .cloud:
            CloudView()
        case .playlist(let id):
            PlaylistDetailView(playlistID: id, onDeleted: onPlaylistDeleted)
                .id(id)
        }
    }

    private var loginPrompt: some View {
        VStack(spacing: 16) {
            Image(systemName: "heart.circle")
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)
            Text("登录后查看你的喜爱歌曲")
                .font(.headline)
            Button("登录") { openLogin() }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Registers all shared navigation destinations on a stack.
struct DestinationsModifier: ViewModifier {
    @EnvironmentObject private var account: AccountStore
    @Environment(\.sceneScrollPage) private var scrollPage

    func body(content: Content) -> some View {
        content.navigationDestination(for: Destination.self) { destination in
            ReplaceableDestination(destination: destination) { shown in
                destinationView(for: shown)
                    .navigationBarBackButtonHidden(false)
                    .environment(\.sceneScrollPage, .init(section: scrollPage?.section ?? .home,
                                                        path: [shown]))
            }
            .id(destination)
            .environment(\.pushedDestination, destination)
            .appNavigationBarBackground()
        }
    }

    @ViewBuilder
    private func destinationView(for destination: Destination) -> some View {
        switch destination {
        case .sidebar(let item):
            SidebarDestinationView(item: item)
        case .downloaded:
            DownloadedMusicView()
        case .downloadTasks:
            DownloadTasksView()
        case .openSourceLicenses:
            OpenSourceLicensesView()
        case .storageSpace:
            StorageSpaceView()
        #if os(iOS)
        case .watchSync:
            WatchSyncSettingsView()
        case .runLog:
            RunLogView()
        case .feedback:
            GoCoFeedbackView()
        case .about:
            AboutDetailView(licensesRoute: Destination.openSourceLicenses)
        #endif
        case .plugins:
            PluginsView()
        case .localMusic:
            LocalMusicView()
        case .playlist(let id):
            PlaylistDetailView(playlistID: id, isLikedList: id == account.likedSongsPlaylist?.id)
        case .radarPlaylist(let id):
            PlaylistDetailView(playlistID: id, recommendationContext: .radar)
        case .album(let id):
            AlbumDetailView(albumID: id)
        case .artist(let id):
            ArtistDetailView(artistID: id)
        case .artistSection(let id, let section):
            ArtistSectionView(artistID: id, section: section)
        case .daily:
            DailySongsView()
        case .toplists:
            ToplistsView()
        case .providerToplists(let provider):
            ProviderToplistsView(provider: provider)
        case .newAlbums:
            HomeBrowseView(kind: .albums)
        case .recommendedArtists:
            HomeBrowseView(kind: .artists)
        case .recents:
            RecentsView()
        case .playRanking:
            AccountDetailsView(rankingOnly: true)
        case .providerPlayRanking(let provider):
            AccountDetailsView(rankingOnly: true, targetProvider: provider)
        case .collections:
            CollectionsView()
        case .librarySection(let section):
            LibrarySectionView(section: section)
        case .cloud:
            CloudView()
        case .search(let query):
            SearchView(query: query)
        case .searchKind(let route):
            SearchKindView(route: route)
        case .qqBrowse(let kind):
            QQMusicBrowseView(kind: kind)
        case .exploreCategory(let category):
            ExploreCategoryView(category: category)
        case .aggregate(let page):
            AggregatePageView(page: page)
        case .platformPlaylists(let provider):
            PlatformPlaylistsView(provider: provider)
        }
    }
}

extension View {
    func pageHeaderTopPadding(_ defaultPadding: CGFloat) -> some View {
        padding(.top, defaultPadding)
    }

    func playerContentInset() -> some View {
        self
    }

    func appDestinations() -> some View {
        appNavigationBarBackground()
            .modifier(DestinationsModifier())
    }
}

/// The two playback facts page chrome depends on. Observing PlayerService
/// itself would rebuild every page's spacer and toolbar on each progress tick.
@MainActor
final class PlayerChromeState: ObservableObject {
    static let shared = PlayerChromeState()
    @Published private(set) var hasCurrentTrack: Bool
    @Published private(set) var showNowPlaying: Bool

    private init() {
        let player = PlayerService.shared
        hasCurrentTrack = player.hasCurrentTrack
        showNowPlaying = player.showNowPlaying
        player.$currentTrack.map { $0 != nil }.removeDuplicates()
            .assign(to: &$hasCurrentTrack)
        player.$showNowPlaying.removeDuplicates()
            .assign(to: &$showNowPlaying)
    }
}

/// Trailing spacer for scrollable pages so the last row clears the
/// floating player bar.
struct PlayerClearanceSpacer: View {
    @Environment(\.compactWindowLayout) private var compactWindowLayout
    @ObservedObject private var player = PlayerChromeState.shared

    var body: some View {
        if compactWindowLayout {
            Color.clear.frame(height: Theme.Layout.scrollBreathingMargin)
        } else if #available(iOS 26.0, *) {
            // On iOS 26+, the native TabView bottom accessory automatically
            // expands the content safe area insets; keep only the breathing margin.
            Color.clear.frame(height: Theme.Layout.scrollBreathingMargin)
        } else {
            // On iOS < 26, customTabInterface floats above content and requires
            // explicit bottom clearance.
            Color.clear.frame(
                height: player.hasCurrentTrack
                    ? Theme.Layout.FloatingChrome.fullChromeClearance
                    : Theme.Layout.FloatingChrome.tabBarClearance
            )
        }
    }
}
#endif
