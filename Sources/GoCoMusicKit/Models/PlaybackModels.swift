import Foundation

 public enum RepeatMode: String, CaseIterable, Codable, Sendable {
    case off, all, one

    public var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// Where playback started from — listed under "Recently Played" in the Dock
/// menu, where picking one reloads it and starts playing again.
///
/// This is deliberately separate from `PlaySource`: heartbeat mode plays out
/// of the liked-songs playlist for scrobbling purposes, but as a *place* it is
/// its own thing, and the recents page has no source at all.
 public struct PlayContext: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Reloaded by id.
        case playlist, album, artist
        /// Fixed per-account entry points, each reloaded from its own API.
        case daily, cloud, recents, heartbeat, fm
    }

    public let kind: Kind
    /// Zero for the fixed entry points, which have no id of their own.
    public let id: Int
    public let name: String

    public init(kind: Kind, id: Int, name: String) {
        self.kind = kind
        self.id = id
        self.name = name
    }

    public static func playlist(id: Int, name: String) -> PlayContext {
        .init(kind: .playlist, id: id, name: name)
    }

    public static func album(id: Int, name: String) -> PlayContext {
        .init(kind: .album, id: id, name: name)
    }

    public static func artist(id: Int, name: String) -> PlayContext {
        .init(kind: .artist, id: id, name: name)
    }

    public static var daily: PlayContext { .init(kind: .daily, id: 0, name: String(localized: "每日推荐")) }
    public static var cloud: PlayContext { .init(kind: .cloud, id: 0, name: String(localized: "音乐云盘")) }
    public static var recents: PlayContext { .init(kind: .recents, id: 0, name: String(localized: "最近播放")) }
    public static var heartbeat: PlayContext { .init(kind: .heartbeat, id: 0, name: String(localized: "心动模式")) }
    public static var fm: PlayContext { .init(kind: .fm, id: 0, name: String(localized: "私人漫游")) }

    /// Identity is the place, not its current title — a renamed playlist is
    /// still the same entry in the recents list.
    public static func == (lhs: PlayContext, rhs: PlayContext) -> Bool {
        lhs.kind == rhs.kind && lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(id)
    }
}

/// Where the current queue came from — used for scrobbling and UI affordances.
 public enum PlaySource: Codable, Equatable, Sendable {
    case playlist(Int)
    case album(Int)
    case artist(Int)
    case daily
    case cloud
    case none
    case qishuiFeed(QishuiFeedState, playlistID: Int?)

    public var sourceID: Int {
        switch self {
        case .playlist(let id), .album(let id), .artist(let id): return id
        case .qishuiFeed(_, let playlistID): return playlistID ?? 0
        default: return 0
        }
    }

    public var qishuiFeed: QishuiFeedState? {
        if case .qishuiFeed(let feed, _) = self { return feed }
        return nil
    }

    public func withQishuiFeed(_ feed: QishuiFeedState) -> Self {
        guard case .qishuiFeed(_, let playlistID) = self else { return self }
        return .qishuiFeed(feed, playlistID: playlistID)
    }
}

 public extension PlayContext {
    var source: PlaySource {
        switch kind {
        case .playlist: return .playlist(id)
        case .album: return .album(id)
        case .artist: return .artist(id)
        case .daily: return .daily
        case .cloud: return .cloud
        default: return .none
        }
    }

    /// The saved download collection this place maps to, if it can be one.
    var downloadCollectionID: String? {
        switch kind {
        case .playlist: return "playlist:\(id)"
        case .album: return "album:\(id)"
        default: return nil
        }
    }
}
