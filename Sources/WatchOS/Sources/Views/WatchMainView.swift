import ComusicMusicKit
import SwiftUI

enum WatchNowPlayingSubPage: Int, Hashable {
    case controls = 0
    case lyrics = 1
    case queueOutput = 2
}

enum WatchLibraryDestination: Hashable {
    case home
    case playlists
    case search
    case offlineManager
    case accounts
    case playlist(WatchProviderPlaylist)
    case playlistByID(Int)
    /// A playlist arranged on the iPhone, browsed in its sent order. The
    /// manifest may arrive before any of its audio.
    case goCoPlaylist(Int)
    case goCoPlaylists
}

@MainActor
final class WatchNavigationRouter: ObservableObject {
    /// Apple Music on watchOS opens directly on "现在就听" (Home),
    /// with the native top-left `<` back button returning to "资料库" (Library).
    @Published var libraryPath: [WatchLibraryDestination] = [.home]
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
        libraryPath = [.home]
    }

    func openOfflineLibrary() {
        isShowingNowPlaying = false
        libraryPath = [.offlineManager]
    }

    func openAccounts() {
        isShowingNowPlaying = false
        libraryPath = [.accounts]
    }

    func openPlaylist(_ playlist: WatchProviderPlaylist) {
        isShowingNowPlaying = false
        libraryPath = [.playlist(playlist)]
    }

    func openPlaylist(id: Int) {
        isShowingNowPlaying = false
        libraryPath = [.playlistByID(id)]
    }

    func openGoCoPlaylist(playlistID: Int) {
        isShowingNowPlaying = false
        libraryPath = [.goCoPlaylist(playlistID)]
    }

    func handleDeepLink(_ url: URL, coordinator: WatchPlaybackCoordinator) {
        guard url.scheme?.lowercased() == ComusicIdentity.watchURLScheme.lowercased() else { return }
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
            if WatchOfflineManager.shared.items.isEmpty {
                openOfflineLibrary()
            } else {
                coordinator.playOfflineLibrary()
                openNowPlaying(subPage: .controls)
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

    var body: some View {
        WatchLibraryRootView()
            .fullScreenCover(isPresented: $router.isShowingNowPlaying) {
                WatchNowPlayingView()
            }
            .onChange(of: coordinator.currentTrack?.id) { oldID, newID in
                // Present Now Playing smoothly when playback starts from an empty queue.
                if oldID == nil, newID != nil, !router.isShowingNowPlaying {
                    router.openNowPlaying(subPage: .controls)
                }
            }
    }
}
