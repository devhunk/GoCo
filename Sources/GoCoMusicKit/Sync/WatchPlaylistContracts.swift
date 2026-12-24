import Foundation

/// The payload GoCo sends to the watch so a playlist can be browsed and played
/// in the order it was arranged, before or after the audio arrives.
///
/// Audio and manifest travel on `transferFile`/`transferUserInfo` and have no
/// cross-task ordering guarantee, so the watch treats this as a *statement of
/// membership*, not a statement of readiness: every member is placed at its
/// `position`, and readiness is recomputed against the store each time either
/// side changes.
public struct WatchPlaylistMember: Codable, Equatable, Sendable, Identifiable {
    public var id: Int { trackID }
    public let trackID: Int
    /// `nil` for a file imported on the iPhone.
    public let provider: MusicProvider?
    /// The version the iPhone expects the watch to hold. `nil` means the
    /// member is not transferable yet (no local file behind the reference).
    public let assetHash: String?
    /// Display text so the row can be shown before the audio exists.
    public let title: String
    public let artistNames: String
    /// Explicit order inside the playlist, starting at 0.
    public let position: Int
    public let stableKey: String?

    public init(
        trackID: Int,
        provider: MusicProvider?,
        assetHash: String?,
        title: String,
        artistNames: String,
        position: Int,
        stableKey: String? = nil
    ) {
        self.trackID = trackID
        self.provider = provider
        self.assetHash = assetHash
        self.title = title
        self.artistNames = artistNames
        self.position = position
        self.stableKey = stableKey
    }

    public init(member: GoCoPlaylistMember, position: Int, clipped: Bool) {
        self.init(
            trackID: member.trackID,
            provider: member.provider,
            assetHash: member.assetHash,
            title: clipped ? Self.clipped(member.title, to: 60) : member.title,
            artistNames: clipped ? Self.clipped(member.artistNames, to: 40) : member.artistNames,
            position: position,
            stableKey: member.stableKey
        )
    }

    private static func clipped(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit))
    }
}

/// A whole playlist in wire form. Versioned so the watch keeps the newest
/// membership and ignores a stale re-send.
public struct WatchPlaylistManifest: Codable, Equatable, Sendable, Identifiable {
    public var id: Int { playlistID }
    public let playlistID: Int
    /// Namespace of the id: GoCo's own playlists are negative; platform
    /// playlists keep their provider so the watch can tell them apart.
    public let kind: WatchPlaylistKind
    public let name: String
    public let version: Int
    public let members: [WatchPlaylistMember]
    /// True when the member list was cut to fit one wire payload. The watch
    /// still has every position up to the cut and reports it back.
    public let isTruncated: Bool
    public let updatedAt: Date

    private enum CodingKeys: String, CodingKey {
        case playlistID, kind, name, version, members, isTruncated, updatedAt
    }

    public init(
        playlistID: Int,
        kind: WatchPlaylistKind,
        name: String,
        version: Int,
        members: [WatchPlaylistMember],
        isTruncated: Bool,
        updatedAt: Date
    ) {
        self.playlistID = playlistID
        self.kind = kind
        self.name = name
        self.version = version
        self.members = members
        self.isTruncated = isTruncated
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try c.decode(Int64.self, forKey: .playlistID)
        playlistID = Int(exactly: rawID) ?? PlatformMusicAPI.watchPlaylistIdentifier(rawID)
        kind = try c.decode(WatchPlaylistKind.self, forKey: .kind)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decode(Int.self, forKey: .version)
        members = try c.decode([WatchPlaylistMember].self, forKey: .members)
        isTruncated = try c.decode(Bool.self, forKey: .isTruncated)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    /// Safety ceiling before the size probe runs. How many members actually
    /// travel depends on the text: the initializer keeps the longest prefix
    /// whose encoded envelope fits `WatchWireEnvelope.maxPayloadBytes`, so a
    /// playlist of long titles carries fewer rows, not a payload the watch
    /// cannot receive.
    public static let maximumMembers = 480

    /// Builds the wire form from the GoCo model. Display text is clipped,
    /// members are in order, and the list is shortened until the whole
    /// envelope fits one wire payload; the tail is sent by a later manifest
    /// version rather than dropped silently (`isTruncated` says so).
    public init(playlist: GoCoPlaylist, maximumMembers: Int = WatchPlaylistManifest.maximumMembers) {
        let isCapped = playlist.members.count > maximumMembers
        let ordered = Array(playlist.members.prefix(maximumMembers))
        func build(_ count: Int, _ clipped: Bool) -> WatchPlaylistManifest {
            WatchPlaylistManifest(
                playlistID: playlist.id,
                kind: .goCo,
                name: playlist.name,
                version: playlist.version,
                members: ordered.prefix(count).enumerated().map { index, member in
                    WatchPlaylistMember(member: member, position: index, clipped: clipped)
                },
                isTruncated: clipped,
                updatedAt: playlist.updatedAt
            )
        }
        let clipped = isCapped || ordered.contains { $0.title.count > 60 || $0.artistNames.count > 40 }
        let full = build(ordered.count, clipped)
        self = full.fittingWirePayload(limit: WatchWireEnvelope.maxPayloadBytes) ?? build(0, true)
    }

    /// The complete wire form, without the per-payload size probe.
    ///
    /// The file channel (a large manifest written to a file and sent with
    /// `transferFile`) has no wire-size ceiling, so a long playlist can travel
    /// whole instead of being cut into a truncated prefix. Titles are still
    /// clipped and the member count still honours `maximumMembers`.
    public static func complete(
        playlist: GoCoPlaylist,
        maximumMembers: Int = Int.max
    ) -> WatchPlaylistManifest {
        let isCapped = playlist.members.count > maximumMembers
        let ordered = Array(playlist.members.prefix(maximumMembers))
        let clipped = isCapped || ordered.contains { $0.title.count > 60 || $0.artistNames.count > 40 }
        return WatchPlaylistManifest(
            playlistID: playlist.id,
            kind: .goCo,
            name: playlist.name,
            version: playlist.version,
            members: ordered.enumerated().map { index, member in
                WatchPlaylistMember(member: member, position: index, clipped: clipped)
            },
            isTruncated: isCapped,
            updatedAt: playlist.updatedAt
        )
    }

    /// The longest prefix of this manifest that encodes within `limit`.
    /// `nil` when even one member does not fit (a pathological title).
    func fittingWirePayload(limit: Int) -> WatchPlaylistManifest? {
        func fits(_ count: Int) -> Bool {
            let candidate = WatchPlaylistManifest(
                playlistID: playlistID,
                kind: kind,
                name: name,
                version: version,
                members: Array(members.prefix(count)),
                isTruncated: true,
                updatedAt: updatedAt
            )
            guard let data = try? WatchWireEnvelope.playlistManifest(candidate).encoded() else { return false }
            return data.count <= limit
        }
        if fits(members.count) { return self }
        guard fits(1) else { return nil }
        // Largest prefix that fits; bodies are monotone in size, so a binary
        // search is exact.
        var low = 1
        var high = members.count
        while low < high {
            let middle = (low + high + 1) / 2
            if fits(middle) { low = middle } else { high = middle - 1 }
        }
        return WatchPlaylistManifest(
            playlistID: playlistID,
            kind: kind,
            name: name,
            version: version,
            members: Array(members.prefix(low)),
            isTruncated: true,
            updatedAt: updatedAt
        )
    }
}

/// Which product owns the playlist id, so the watch never mixes a GoCo
/// playlist with a platform one that happens to share a number.
public enum WatchPlaylistKind: String, Codable, Equatable, Sendable {
    case goCo
    case platform
}

/// Watch → iPhone: how much of one playlist is actually playable on the watch
/// right now. Sent after a manifest is applied and after every import,
/// deletion or quota eviction, so the iPhone's "已在手表 N/M" is the watch's
/// answer rather than the phone's hope.
public struct WatchPlaylistStatus: Codable, Equatable, Sendable, Identifiable {
    public var id: Int { playlistID }
    public let playlistID: Int
    public let version: Int
    public let readyCount: Int
    public let memberCount: Int
    /// Track ids that are placeholders on the watch (not yet stored).
    public let missingTrackIDs: [Int]
    public let updatedAt: Date

    private enum CodingKeys: String, CodingKey {
        case playlistID, version, readyCount, memberCount, missingTrackIDs, updatedAt
    }

    public init(
        playlistID: Int,
        version: Int,
        readyCount: Int,
        memberCount: Int,
        missingTrackIDs: [Int],
        updatedAt: Date = Date()
    ) {
        self.playlistID = playlistID
        self.version = version
        self.readyCount = readyCount
        self.memberCount = memberCount
        self.missingTrackIDs = missingTrackIDs
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try c.decode(Int64.self, forKey: .playlistID)
        playlistID = Int(exactly: rawID) ?? PlatformMusicAPI.watchPlaylistIdentifier(rawID)
        version = try c.decode(Int.self, forKey: .version)
        readyCount = try c.decode(Int.self, forKey: .readyCount)
        memberCount = try c.decode(Int.self, forKey: .memberCount)
        missingTrackIDs = try c.decode([Int].self, forKey: .missingTrackIDs)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }
}
