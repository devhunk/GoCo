import Foundation

public struct PluginHomeBlock: Hashable, Sendable {
    public let slot: String
    public let title: String
    public let showsSongRows: Bool
    public let requiresLogin: Bool
    public let isOptional: Bool

    public init(slot: String, title: String, showsSongRows: Bool, requiresLogin: Bool = false, isOptional: Bool = false) {
        self.slot = slot
        self.title = title
        self.showsSongRows = showsSongRows
        self.requiresLogin = requiresLogin
        self.isOptional = isOptional
    }
}

public enum PluginContinuousMix: String, Hashable, Sendable {
    case personalFM
    case guessYouLike
    case scenes
}

/// Metadata for platforms served by installed plugins. The directory lives in
/// GoCoMusicKit so shared networking and watch decoding can resolve provider ids
/// without depending on the plugin UI or on JavaScriptCore.
public struct PluginProviderDescriptor: Hashable, Sendable {
    public let provider: MusicProvider
    public let name: String
    public let shortName: String
    public let features: Set<MusicServiceFeature>
    public let homeModules: [HomeModule]
    public let homeBlocks: [PluginHomeBlock]
    public let continuousMix: PluginContinuousMix?
    public let dailySongsTitle: String
    public let dailyRefreshNote: String?
    public let playlistSectionTitle: String
    public let likedSongsAlwaysAvailable: Bool
    public let followsArtistsByName: Bool
    public let recentPlaysLimit: Int?
    public let palette: [String]
    public let glyph: String?
    public let pluginID: String

    public init(
        provider: MusicProvider,
        name: String,
        shortName: String,
        features: Set<MusicServiceFeature>,
        homeModules: [HomeModule] = [],
        homeBlocks: [PluginHomeBlock] = [],
        continuousMix: PluginContinuousMix? = nil,
        dailySongsTitle: String = "每日推荐",
        dailyRefreshNote: String? = nil,
        playlistSectionTitle: String = "我的歌单",
        likedSongsAlwaysAvailable: Bool = false,
        followsArtistsByName: Bool = false,
        recentPlaysLimit: Int? = nil,
        palette: [String] = [],
        glyph: String? = nil,
        pluginID: String
    ) {
        self.provider = provider
        self.name = name
        self.shortName = shortName
        self.features = features
        self.homeModules = homeModules
        self.homeBlocks = homeBlocks
        self.continuousMix = continuousMix
        self.dailySongsTitle = dailySongsTitle
        self.dailyRefreshNote = dailyRefreshNote
        self.playlistSectionTitle = playlistSectionTitle
        self.likedSongsAlwaysAvailable = likedSongsAlwaysAvailable
        self.followsArtistsByName = followsArtistsByName
        self.recentPlaysLimit = recentPlaysLimit
        self.palette = palette
        self.glyph = glyph
        self.pluginID = pluginID
    }

    public func homeBlock(for slot: String) -> PluginHomeBlock? {
        homeBlocks.first { $0.slot == slot }
    }
}

/// Runtime registry of plugin-provided platforms. Built-in providers are always
/// present and are never replaced by a plugin with the same source id.
public final class PluginSourceDirectory: @unchecked Sendable {
    public static let shared = PluginSourceDirectory()
    public static let didChange = Notification.Name("com.iodevo.goco.plugin-sources-did-change")

    private let lock = NSLock()
    private var descriptors: [String: PluginProviderDescriptor] = [:]
    private var audioSourceNames: [String: String] = [:]

    private init() {}

    public var providers: [MusicProvider] {
        lock.withLock {
            descriptors.values
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map(\.provider)
        }
    }

    public var audioSources: [String] {
        lock.withLock { audioSourceNames.keys.sorted() }
    }

    public func descriptor(for provider: MusicProvider) -> PluginProviderDescriptor? {
        lock.withLock { descriptors[provider.rawValue] }
    }

    public func register(_ descriptor: PluginProviderDescriptor) {
        guard !descriptor.provider.isBuiltIn else { return }
        let prior = lock.withLock { descriptors.updateValue(descriptor, forKey: descriptor.provider.rawValue) }
        if prior != descriptor { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }

    public func remove(_ provider: MusicProvider) {
        let removed = lock.withLock { descriptors.removeValue(forKey: provider.rawValue) }
        if removed != nil { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }

    public func audioSourceName(_ id: String) -> String? {
        lock.withLock { audioSourceNames[id] }
    }

    public func registerAudioSource(_ id: String, name: String? = nil) {
        let displayName = name ?? id
        let prior = lock.withLock { audioSourceNames.updateValue(displayName, forKey: id) }
        if prior != displayName { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }

    public func removeAudioSource(_ id: String) {
        let removed = lock.withLock { audioSourceNames.removeValue(forKey: id) != nil }
        if removed { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }

    public func removeAll() {
        let hadValues = lock.withLock {
            let hadValues = !descriptors.isEmpty || !audioSourceNames.isEmpty
            descriptors.removeAll()
            audioSourceNames.removeAll()
            return hadValues
        }
        if hadValues { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }
}
