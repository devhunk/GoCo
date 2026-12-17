import Foundation

 public extension Notification.Name {
    static let panelDataChanged = Notification.Name("GoCo.panelDataChanged")
}

/// Bridge implemented by `GoCoCore` so `GoCoMusicKit` remains decoupled
/// from app-shell singletons (`AccountStore`, `AggregateMode`, `SettingsManager`).
@MainActor
 public protocol GoCoAccountBridge: AnyObject {
    var provider: MusicProvider { get }
    var isLoggedIn: Bool { get }
    var hasAuthCookie: Bool { get }
    var profile: UserProfile? { get }
    var createdPlaylists: [PlaylistSummary] { get }
    func isSubscribed(playlistID: Int) -> Bool
    func invalidateLibrary()
    func insertCreatedPlaylist(_ summary: PlaylistSummary)
    func removeCreatedPlaylist(id: Int)
    func renameCreatedPlaylist(id: Int, name: String)
    func changeProvider(_ provider: MusicProvider) async
    func logout() async throws
    func setProviderEnabled(_ enabled: Bool, provider: MusicProvider)
    func adoptAggregateBase() async
    func refreshAggregate(force: Bool) async
    func isUsingAccount(_ item: MusicAccount) -> Bool
    func account(of provider: MusicProvider) -> MusicAccount?
}

/// Lightweight runtime hooks and cross-platform events shared between
/// `GoCoMusicKit` and host targets (`GoCoCore`, `GoCoWatch`).
 public enum GoCoMusicKitHooks {
    @MainActor
    public private(set) static var playbackRevision = UUID()

    @MainActor
    public static var onLibraryChanged: @MainActor () -> Void = {}

    @MainActor
    public static var onPlaybackChanged: @MainActor () -> Void = {}

    @MainActor
    public static var accountBridge: (any GoCoAccountBridge)?

    /// Returns the configured custom Qishui signer URL string (empty = built-in default).
    /// Defaults to reading `settings.qishuiSignerURL` from standard UserDefaults.
    public static var qishuiSignerURLProvider: () -> String = {
        UserDefaults.standard.string(forKey: "settings.qishuiSignerURL") ?? ""
    }

    /// Returns the user's preferred platform order for unblock and aggregation.
    @MainActor
    public static var platformOrderProvider: @MainActor () -> [MusicProvider] = {
        let saved = UserDefaults.standard.stringArray(forKey: "music.aggregate.providerOrder") ?? []
        var result: [MusicProvider] = []
        for provider in saved.compactMap(MusicProvider.init(rawValue:)) where MusicProvider.allCases.contains(provider) && !result.contains(provider) {
            result.append(provider)
        }
        return result + MusicProvider.allCases.filter { !result.contains($0) }
    }

    @MainActor
    public static func notifyLibraryChanged() {
        accountBridge?.invalidateLibrary()
        onLibraryChanged()
        NotificationCenter.default.post(name: .panelDataChanged, object: nil)
    }

    @MainActor
    public static func notifyPlaybackChanged() {
        playbackRevision = UUID()
        onPlaybackChanged()
        NotificationCenter.default.post(name: .panelDataChanged, object: nil)
    }
}
