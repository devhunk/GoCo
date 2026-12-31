import Foundation

/// Where a gray track's replacement audio can come from: the user's imported
/// custom sources, or one of the app's own platforms other than the track's own.
public struct AudioSourceID: RawRepresentable, CaseIterable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init?(rawValue: String) {
        guard !rawValue.isEmpty, rawValue.count <= 64 else { return nil }
        self.rawValue = rawValue
    }

    private init(known rawValue: String) { self.rawValue = rawValue }

    public static let custom = AudioSourceID(known: "custom")
    public static let netease = AudioSourceID(known: "netease")
    public static let qq = AudioSourceID(known: "qq")
    public static let kugou = AudioSourceID(known: "kugou")
    public static let qishui = AudioSourceID(known: "qishui")

    public static var allCases: [AudioSourceID] {
        [.custom, .netease, .qq, .kugou, .qishui]
            + PluginSourceDirectory.shared.audioSources.compactMap(AudioSourceID.init(rawValue:))
    }

    public var description: String { rawValue }

    /// Bodian has no unblock source of its own.
     public init?(platform: MusicProvider) {
        if platform == .netease { self = .netease }
        else if platform == .qq { self = .qq }
        else if platform == .kugou { self = .kugou }
        else if platform == .qishui { self = .qishui }
        else if !platform.isBuiltIn { self.init(rawValue: platform.rawValue) }
        else { return nil }
    }

     public var platform: MusicProvider? {
        if self == .netease { return .netease }
        if self == .qq { return .qq }
        if self == .kugou { return .kugou }
        if self == .qishui { return .qishui }
        if self == .custom { return nil }
        if let provider = MusicProvider(rawValue: rawValue),
           PluginSourceDirectory.shared.descriptor(for: provider) != nil {
            return provider
        }
        return nil
    }

     public var displayName: String {
        if self == .custom { return "自定义音源" }
        if let platform { return platform.name }
        if let provider = MusicProvider(rawValue: rawValue),
           let descriptor = PluginSourceDirectory.shared.descriptor(for: provider) {
            return descriptor.name
        }
        return PluginSourceDirectory.shared.audioSourceName(rawValue) ?? rawValue
    }

    /// Imported sources: no account, tried before the platforms.
     public var isImported: Bool { platform == nil }
}

/// A playable stream and the tier it actually serves, when known.
 public struct UnblockStream: Sendable, Equatable {
     public let url: URL
     public let quality: AudioQuality?
    /// Bits per second, when the source reports it.
     public var bitrate: Int? = nil
    /// The unified quality title, with the reported or estimated bitrate.
     public var title: String? = nil

     public init(url: URL, quality: AudioQuality?, bitrate: Int? = nil, title: String? = nil) {
        self.url = url
        self.quality = quality
        self.bitrate = bitrate
        self.title = title
    }
}

 public struct ResolvedAudioSource: Sendable {
     public let id: AudioSourceID
     public let url: URL
     public let quality: AudioQuality?
    /// Bits per second, when the source reports it.
     public let bitrate: Int?
    /// The unified quality title, with the reported or estimated bitrate.
     public let title: String?

     public var displayName: String { id.displayName }

     public init(id: AudioSourceID, stream: UnblockStream) {
        self.id = id
        url = stream.url
        quality = stream.quality
        bitrate = stream.bitrate
        title = stream.title
    }
}

/// The platform-neutral description of the song being looked for.
 public struct UnblockQuery: Sendable, Hashable {
     public let origin: MusicProvider
     public let title: String
     public let artists: [String]
     public let album: String
     public let durationMS: Int
    /// The NetEase song ID when the track itself comes from NetEase.
     public let neteaseID: Int?
    /// The track's own IDs on QQ Music or KuGou, for sources that take them directly.
     public var platformSongID: Int? = nil
     public var platformHandle: String? = nil
     var platformData: PluginData?
     public var qqMid: String? = nil
     public var qqMediaMid: String? = nil
     public var kugouHash: String? = nil
     public var kugouAlbumAudioID: String? = nil
    /// Bodian serves Kuwo's catalog under the same music IDs.
     public var kuwoID: String? = nil

     public init(track: Track) {
        let platform = track.platformSong.map { MusicProvider(rawValue: $0.source.rawValue) ?? .netease } ?? .netease
        origin = platform
        title = track.name
        artists = track.artists.map(\.name).filter { !$0.isEmpty }
        album = track.album.name
        durationMS = track.durationMS
        neteaseID = platform == .netease && track.id > 0 ? track.id : nil
        if let song = track.platformSong {
            platformSongID = song.id
            #if canImport(JavaScriptCore)
            platformHandle = PluginModels.platformHandle(song)
            platformData = PluginModels.data(of: song)
            #endif
            qqMid = song.qqMid
            qqMediaMid = song.qqMediaMid
            kugouHash = song.kugouHash
            kugouAlbumAudioID = song.kugouAlbumAudioId
            kuwoID = song.bodian?.musicID
        }
    }

     public init(origin: MusicProvider, title: String, artists: [String], album: String, durationMS: Int, neteaseID: Int? = nil) {
        self.origin = origin
        self.title = title
        self.artists = artists
        self.album = album
        self.durationMS = durationMS
        self.neteaseID = neteaseID
    }

     public var keyword: String {
        "\(title) \(artists.first ?? "")".trimmingCharacters(in: .whitespaces)
    }
}

/// One search hit on another platform, reduced to what matching needs.
 public struct UnblockCandidate<Payload> {
     public let title: String
     public let artist: String
     public let album: String
     public let durationMS: Int
     public let payload: Payload
}

 public protocol UnblockSource: Sendable {
    var id: AudioSourceID { get }
    /// Whether the source can be tried at all right now (e.g. has an account).
    func isAvailable() async -> Bool
    /// Whether a signed-in account backs this source; signed-in sources go first.
    func isSignedIn() async -> Bool
    /// A full-length stream of the same recording, or nil when there is none.
    func resolve(_ query: UnblockQuery, quality: AudioQuality) async throws -> UnblockStream?
    /// Every tier this source serves for the recording, titled like the platform menus.
    func qualityOptions(_ query: UnblockQuery) async throws -> [AudioQualityOption]
}
