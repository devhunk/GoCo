import Foundation

/// Wires `GoCoCore` singletons (`AccountStore`, `AggregateMode`, `SettingsManager`,
/// `SidebarResources`) into `GoCoMusicKitHooks`.
@MainActor
final class GoCoCoreAccountBridgeImpl: GoCoAccountBridge {
    static let shared = GoCoCoreAccountBridgeImpl()
    private static var installed = false

    static func installIfNeeded() {
        guard !installed else { return }
        installed = true
        GoCoMusicKitHooks.accountBridge = shared
        GoCoMusicKitHooks.onPlaybackChanged = {
            SidebarResources.invalidateRecents()
        }
        GoCoMusicKitHooks.platformOrderProvider = {
            AggregateMode.shared.order
        }
        GoCoMusicKitHooks.qishuiSignerURLProvider = {
            // Read directly from UserDefaults to stay thread-safe off MainActor;
            // SettingsManager writes through to this key synchronously on didSet.
            UserDefaults.standard.string(forKey: "settings.qishuiSignerURL") ?? ""
        }
        #if os(iOS) || GOCO_STREAMING_TESTS
        ConnectivityFailure.customUnwrapper = { error in
            if let player = error as? AudioPlayerError, case .networkError(.failure(let inner)) = player { return inner }
            if let network = error as? NetworkError, case .failure(let inner) = network { return inner }
            return nil
        }
        #endif
    }

    var provider: MusicProvider { AccountStore.shared.provider }
    var isLoggedIn: Bool { AccountStore.shared.isLoggedIn }
    var hasAuthCookie: Bool { AccountStore.shared.hasAuthCookie }
    var profile: UserProfile? { AccountStore.shared.profile }
    var createdPlaylists: [PlaylistSummary] { AccountStore.shared.createdPlaylists }

    func isSubscribed(playlistID: Int) -> Bool {
        AccountStore.shared.isSubscribed(playlistID: playlistID)
    }

    func invalidateLibrary() {
        AccountStore.shared.invalidateLibrary()
    }

    func insertCreatedPlaylist(_ summary: PlaylistSummary) {
        AccountStore.shared.insertCreatedPlaylist(summary)
    }

    func removeCreatedPlaylist(id: Int) {
        AccountStore.shared.removeCreatedPlaylist(id: id)
    }

    func renameCreatedPlaylist(id: Int, name: String) {
        AccountStore.shared.renameCreatedPlaylist(id: id, name: name)
    }

    func changeProvider(_ provider: MusicProvider) async {
        await AccountStore.shared.changeProvider(provider)
    }

    func logout() async throws {
        try await AccountStore.shared.logout()
    }

    func setProviderEnabled(_ enabled: Bool, provider: MusicProvider) {
        AggregateMode.shared.setEnabled(enabled, provider: provider)
    }

    func adoptAggregateBase() async {
        await AggregateMode.shared.adoptBase()
    }

    func refreshAggregate(force: Bool) async {
        await AggregateMode.shared.refresh(force: force)
    }

    func isUsingAccount(_ item: MusicAccount) -> Bool {
        AggregateMode.shared.isUsing(item)
    }

    func account(of provider: MusicProvider) -> MusicAccount? {
        AggregateMode.shared.account(of: provider)
    }
}
