import Foundation

/// Where a gray track's replacement audio can come from: the user's imported
/// custom sources, or one of the app's own platforms other than the track's own.
 public enum AudioSourceID: String, CaseIterable, Hashable, Sendable {
    case custom
    case netease
    case qq
    case kugou
    case qishui

    /// Bodian has no unblock source of its own.
     public init?(platform: MusicProvider) {
        switch platform {
        case .netease: self = .netease
        case .qq: self = .qq
        case .kugou: self = .kugou
        case .qishui: self = .qishui
        case .bodian: return nil
        }
    }

     public var platform: MusicProvider? {
        switch self {
        case .custom: return nil
        case .netease: return .netease
        case .qq: return .qq
        case .kugou: return .kugou
        case .qishui: return .qishui
        }
    }

     public var displayName: String {
        switch self {
        case .custom: return "自定义音源"
        default: return platform?.name ?? rawValue
        }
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
