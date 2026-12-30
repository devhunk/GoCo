import Combine
import GoCoMusicKit
import SwiftUI

enum WatchNowPlayingSubPage: Int, Hashable {
    case controls = 0
    case lyrics = 1
    case queueOutput = 2
}

enum WatchLibraryDestination: Hashable {
    case radio
    case library
    case artists
    case albums
    case artist(id: Int, name: String)
    case album(id: Int, name: String)
    case home
    case playlists
    case search(MusicProvider?)
    case offlineManager
    case accounts
    case plugins
    case feedback
    case feedbackTicket(Int)
    case about
    case playlist(WatchProviderPlaylist)
    case playlistByID(Int)
    /// A playlist arranged on the iPhone, browsed in its sent order. The
    /// manifest may arrive before any of its audio.
    case goCoPlaylist(Int)
}

@MainActor
final class WatchNavigationRouter: ObservableObject {
    /// The front screen's three pages: Home, Library and Settings. Opening the
    /// app lands here; every other page is pushed on top of it.
    @Published var frontPage: WatchDiscoverView.HomePage = .home
    @Published var libraryPath: [WatchLibraryDestination] = []
    @Published var isShowingNowPlaying: Bool = false
    @Published var nowPlayingSubPage: WatchNowPlayingSubPage = .controls

    func openNowPlaying(subPage: WatchNowPlayingSubPage = .controls) {
        nowPlayingSubPage = subPage
        isShowingNowPlaying = true
    }

    func dismissNowPlaying() {
        isShowingNowPlaying = false
    }

    func openHome() {
        isShowingNowPlaying = false
        frontPage = .home
        libraryPath = []
    }

    func openFrontPage(_ page: WatchDiscoverView.HomePage) {
        isShowingNowPlaying = false
        frontPage = page
        libraryPath = []
    }

    func openRadio() {
        isShowingNowPlaying = false
        libraryPath = [.radio]
    }

    func openArtists() {
        isShowingNowPlaying = false
        libraryPath = [.artists]
    }

    func openAlbums() {
        isShowingNowPlaying = false
        libraryPath = [.albums]
    }

    func openOfflineLibrary() {
        isShowingNowPlaying = false
        libraryPath = [.library, .offlineManager]
    }

    func openAccounts() {
        isShowingNowPlaying = false
        libraryPath = [.library, .accounts]
    }

    func openPlugins() {
        isShowingNowPlaying = false
        libraryPath = [.plugins]
    }

    func openAbout() {
        isShowingNowPlaying = false
        libraryPath = [.about]
    }

    func openFeedbackTicket(_ issueNumber: Int) {
        guard issueNumber > 0 else { return }
        isShowingNowPlaying = false
        libraryPath = [.feedback, .feedbackTicket(issueNumber)]
    }

    func openPlaylist(_ playlist: WatchProviderPlaylist) {
        isShowingNowPlaying = false
        libraryPath = [.library, .playlists, .playlist(playlist)]
    }

    func openPlaylist(id: Int) {
        isShowingNowPlaying = false
        libraryPath = [.library, .playlists, .playlistByID(id)]
    }

    func openGoCoPlaylist(playlistID: Int) {
        isShowingNowPlaying = false
        libraryPath = [.library, .playlists, .goCoPlaylist(playlistID)]
    }

    func openSearch(provider: MusicProvider? = nil) {
        isShowingNowPlaying = false
        libraryPath = [.search(provider)]
    }

    func openArtist(id: Int, name: String) {
        isShowingNowPlaying = false
        libraryPath = [.library, .artists, .artist(id: id, name: name)]
    }

    func openAlbum(id: Int, name: String) {
        isShowingNowPlaying = false
        libraryPath = [.library, .albums, .album(id: id, name: name)]
    }

    func handleDeepLink(_ url: URL, coordinator: WatchPlaybackCoordinator) {
        guard url.scheme?.lowercased() == GoCoIdentity.watchURLScheme.lowercased() else { return }
        let host = (url.host ?? "").lowercased()
        let pathComponents = url.pathComponents.filter { $0 != "/" }

        switch host {
        case "nowplaying", "player":
            openNowPlaying(subPage: .controls)

        case "lyrics":
            openNowPlaying(subPage: .lyrics)

        case "queue":
            openNowPlaying(subPage: .queueOutput)

        case "offline":
            Task { @MainActor in
                if WatchOfflineManager.shared.items.isEmpty {
                    await WatchOfflineManager.shared.refreshState()
                }
                if WatchOfflineManager.shared.items.isEmpty {
                    openOfflineLibrary()
                } else {
                    coordinator.playOfflineLibrary()
                    openNowPlaying(subPage: .controls)
                }
            }

        case "daily":
            openNowPlaying(subPage: .controls)
            Task {
                await coordinator.playDailyRecommendations()
            }

        case "fm":
            openNowPlaying(subPage: .controls)
            Task {
                await coordinator.playPersonalFM()
            }

        case "playlist":
            if let idString = pathComponents.first, let id = Int(idString) {
                openPlaylist(id: id)
            }

        default:
            break
        }
    }
}

struct WatchMainView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var router: WatchNavigationRouter
    @ObservedObject private var feedbackPushRouter = FeedbackPushRouter.shared
    @ObservedObject private var updateManager = AppUpdateManager.shared
    @AppStorage(WatchGuide.versionKey) private var guideVersion = 0
    @State private var isShowingOnboarding = false

    private var launchUpdateBinding: Binding<AppReleaseInfo?> {
        Binding(
            get: {
                guard !isShowingOnboarding, guideVersion >= WatchGuide.version else { return nil }
                return router.isShowingNowPlaying ? nil : updateManager.activeLaunchPrompt
            },
            set: { newValue in
                if newValue == nil {
                    updateManager.postponeLaunchUpdate()
                }
            }
        )
    }

    var body: some View {
        WatchLibraryRootView()
            .fullScreenCover(isPresented: $router.isShowingNowPlaying) {
                WatchNowPlayingView()
            }
            .sheet(item: launchUpdateBinding) { release in
                WatchUpdateSheetView(
                    release: release,
                    currentVersion: updateManager.currentVersion,
                    onPostpone: { updateManager.postponeLaunchUpdate() },
                    onSkip: { updateManager.skipVersion(release.version) }
                )
            }
            .fullScreenCover(isPresented: $isShowingOnboarding) {
                WatchOnboardingView(onFinish: { isShowingOnboarding = false })
            }
            .task {
                if guideVersion < WatchGuide.version {
                    isShowingOnboarding = true
                }
            }
            .onChange(of: coordinator.currentTrack?.id) { oldID, newID in
                // Present Now Playing smoothly when playback starts from an empty queue.
                if oldID == nil, newID != nil, !router.isShowingNowPlaying {
                    router.openNowPlaying(subPage: .controls)
                }
            }
            .onReceive(feedbackPushRouter.$pendingIssueNumber.compactMap { $0 }) { issueNumber in
                guard let pending = feedbackPushRouter.consume(), pending == issueNumber else { return }
                router.openFeedbackTicket(pending)
            }
    }
}
