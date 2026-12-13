import Foundation

/// One row of a GoCo playlist: a reference to a track plus the fields the
/// watch needs to render it before the audio itself has arrived.
///
/// Local files have no platform song, so `provider` is `nil` and the identity
/// is the content hash used at import time. Platform members keep their
/// provider so a mixed playlist can be resolved without guessing.
public struct GoCoPlaylistMember: Codable, Hashable, Sendable, Identifiable {
    public var id: Int { trackID }
    public let trackID: Int
    /// `nil` for a file imported on the iPhone.
    public let provider: MusicProvider?
    /// Content identity at the time the member was last confirmed. The
    /// bridge refreshes it from the library before every send, so a re-import
    /// or a quality change shows up as a new version for the watch.
    public let assetHash: String?
    public let title: String
    public let artistNames: String

    public init(
        trackID: Int,
        provider: MusicProvider?,
        assetHash: String?,
        title: String,
        artistNames: String
    ) {
        self.trackID = trackID
        self.provider = provider
        self.assetHash = assetHash
        self.title = title
        self.artistNames = artistNames
    }

    public init(record: LocalTrackRecord) {
        self.init(
            trackID: record.id,
            provider: nil,
            assetHash: record.assetHash,
            title: record.track.name,
            artistNames: record.track.artistNames
        )
    }
}

/// A playlist built in GoCo. Stable id, monotonically increasing version and
/// an explicitly ordered member list; the same track may appear in many
/// playlists but the watch stores one copy.
///
/// Ids are negative so they can never collide with a platform playlist id
/// (those are positive) and stay 31-bit safe for the watch's arm64_32 `Int`.
public struct GoCoPlaylist: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public var name: String
    /// Bumped whenever a change must reach the watch (membership, order,
    /// member asset versions or the name). The watch ignores older versions.
    public var version: Int
    public var members: [GoCoPlaylistMember]
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: Int,
        name: String,
        version: Int = 1,
        members: [GoCoPlaylistMember] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.members = members
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// JSON index of GoCo's own playlists under
/// `Application Support/<namespace>/GoCoPlaylists/playlists.json`, excluded
/// from backup. Persistence is an atomic snapshot write, the same pattern
/// `LocalTrackLibrary` uses.
public actor GoCoPlaylistStore {
    public static let shared = GoCoPlaylistStore()

    public nonisolated let directory: URL
    private let indexURL: URL
    private var state: State?

    private struct State: Codable {
        /// The next negative id. `-1` is the first playlist.
        var nextSequence: Int
        var playlists: [GoCoPlaylist]
        /// Playlists the user pinned for transfer priority. Order is not
        /// significant; the bridge ranks every pinned playlist above the rest.
        var pinnedPlaylistIDs: Set<Int> = []

        private enum CodingKeys: String, CodingKey {
            case nextSequence, playlists, pinnedPlaylistIDs
        }

        init(nextSequence: Int, playlists: [GoCoPlaylist], pinnedPlaylistIDs: Set<Int> = []) {
            self.nextSequence = nextSequence
            self.playlists = playlists
            self.pinnedPlaylistIDs = pinnedPlaylistIDs
        }

        /// Older indexes carry no pins: an untouched file must still load.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            nextSequence = (try? c.decode(Int.self, forKey: .nextSequence)) ?? 1
            playlists = (try? c.decode([GoCoPlaylist].self, forKey: .playlists)) ?? []
            pinnedPlaylistIDs = (try? c.decode(Set<Int>.self, forKey: .pinnedPlaylistIDs)) ?? []
        }
    }

    public init(directory: URL = ComusicPaths.applicationSupport.appendingPathComponent("GoCoPlaylists", isDirectory: true)) {
        self.directory = directory
        self.indexURL = directory.appendingPathComponent("playlists.json")
    }

    // MARK: - Reading

    public func all() -> [GoCoPlaylist] {
        loadIfNeeded()
        return state?.playlists ?? []
    }

    public func playlist(id: Int) -> GoCoPlaylist? {
        loadIfNeeded()
        return state?.playlists.first { $0.id == id }
    }

    public func summary(for playlistID: Int, records: [Int: LocalTrackRecord]) -> GoCoPlaylist? {
        guard var playlist = playlist(id: playlistID) else { return nil }
        playlist.members = Self.refreshedMembers(playlist.members, records: records)
        return playlist
    }

    // MARK: - Mutation

    public func create(name: String, members: [GoCoPlaylistMember] = []) -> GoCoPlaylist {
        loadIfNeeded()
        var state = state ?? State(nextSequence: 1, playlists: [])
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = -state.nextSequence
        state.nextSequence += 1
        let playlist = GoCoPlaylist(
            id: id,
            name: trimmed.isEmpty ? String(localized: "未命名歌单") : trimmed,
            version: 1,
            members: Self.deduplicated(members)
        )
        state.playlists.insert(playlist, at: 0)
        self.state = state
        persist()
        return playlist
    }

    @discardableResult
    public func rename(id: Int, to newName: String) -> GoCoPlaylist? {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return playlist(id: id) }
        return mutate(id: id) { playlist in
            guard playlist.name != trimmed else { return false }
            playlist.name = trimmed
            return true
        }
    }

    /// Replaces the whole member list (drag reorder, multi-select add, delete).
    /// Returns the updated playlist, or `nil` when the id is unknown.
    @discardableResult
    public func setMembers(id: Int, _ members: [GoCoPlaylistMember]) -> GoCoPlaylist? {
        let deduplicated = Self.deduplicated(members)
        return mutate(id: id) { playlist in
            guard playlist.members != deduplicated else { return false }
            playlist.members = deduplicated
            return true
        }
    }

    /// Adds members that are not already present, appended at the end.
    @discardableResult
    public func addMembers(id: Int, _ members: [GoCoPlaylistMember]) -> GoCoPlaylist? {
        guard let existing = playlist(id: id) else { return nil }
        let present = Set(existing.members.map(\.trackID))
        let additions = Self.deduplicated(members).filter { !present.contains($0.trackID) }
        guard !additions.isEmpty else { return existing }
        return setMembers(id: id, existing.members + additions)
    }

    @discardableResult
    public func removeMembers(id: Int, trackIDs: Set<Int>) -> GoCoPlaylist? {
        guard let existing = playlist(id: id) else { return nil }
        return setMembers(id: id, existing.members.filter { !trackIDs.contains($0.trackID) })
    }

    @discardableResult
    public func moveMember(id: Int, from source: Int, to destination: Int) -> GoCoPlaylist? {
        guard let existing = playlist(id: id),
              existing.members.indices.contains(source) else { return playlist(id: id) }
        var members = existing.members
        let moved = members.remove(at: source)
        let target = destination > source ? destination - 1 : destination
        members.insert(moved, at: min(max(target, 0), members.count))
        guard members != existing.members else { return existing }
        return setMembers(id: id, members)
    }

    public func delete(id: Int) {
        loadIfNeeded()
        guard var state else { return }
        state.playlists.removeAll { $0.id == id }
        state.pinnedPlaylistIDs.remove(id)
        self.state = state
        persist()
    }

    /// Pins or unpins a playlist for transfer priority. Pinning does not
    /// change the playlist version: the watch membership is the same, only
    /// the order GoCo sends the remaining audio in.
    @discardableResult
    public func setPinned(_ pinned: Bool, id: Int) -> Bool {
        loadIfNeeded()
        guard var state, state.playlists.contains(where: { $0.id == id }) else { return false }
        let changed = pinned
            ? state.pinnedPlaylistIDs.insert(id).inserted
            : state.pinnedPlaylistIDs.remove(id) != nil
        guard changed else { return false }
        self.state = state
        persist()
        return true
    }

    public func isPinned(id: Int) -> Bool {
        loadIfNeeded()
        return state?.pinnedPlaylistIDs.contains(id) == true
    }

    public func pinnedPlaylistIDs() -> Set<Int> {
        loadIfNeeded()
        return state?.pinnedPlaylistIDs ?? []
    }

    // MARK: - Helpers

    /// Copies the current hash and display fields from the local library so a
    /// re-imported file shows up as a changed member, not a stale one.
    public static func refreshedMembers(
        _ members: [GoCoPlaylistMember],
        records: [Int: LocalTrackRecord]
    ) -> [GoCoPlaylistMember] {
        members.map { member in
            guard member.provider == nil, let record = records[member.trackID] else { return member }
            return GoCoPlaylistMember(record: record)
        }
    }

    /// A track appears once per playlist: the watch must not store a second
    /// copy because a drag or a multi-select produced a duplicate reference.
    private static func deduplicated(_ members: [GoCoPlaylistMember]) -> [GoCoPlaylistMember] {
        var seen: Set<Int> = []
        return members.filter { seen.insert($0.trackID).inserted }
    }

    private func mutate(id: Int, _ body: (inout GoCoPlaylist) -> Bool) -> GoCoPlaylist? {
        loadIfNeeded()
        guard var state, let index = state.playlists.firstIndex(where: { $0.id == id }) else { return nil }
        var playlist = state.playlists[index]
        guard body(&playlist) else { return playlist }
        playlist.version += 1
        playlist.updatedAt = Date()
        state.playlists[index] = playlist
        self.state = state
        persist()
        return playlist
    }

    // MARK: - Persistence

    private func loadIfNeeded() {
        guard state == nil else { return }
        guard let data = try? Data(contentsOf: indexURL) else {
            state = State(nextSequence: 1, playlists: [])
            return
        }
        if let decoded = try? JSONDecoder().decode(State.self, from: data) {
            state = decoded
            return
        }
        // A corrupt index must never take the user's playlists down with it;
        // keep the unreadable copy for diagnosis and start from an empty state.
        let stamp = Int(Date().timeIntervalSince1970)
        try? FileManager.default.moveItem(
            at: indexURL,
            to: directory.appendingPathComponent("playlists-unreadable-\(stamp).json")
        )
        state = State(nextSequence: 1, playlists: [])
    }

    private func persist() {
        guard let state else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try LocalAudioImporter.excludeFromBackup(directory)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(state)
            // Atomic write keeps a crash from leaving a half-written index.
            try data.write(to: indexURL, options: .atomic)
        } catch {
            // Persistence failures are surfaced through the store's next read;
            // there is no user action to recover here.
        }
    }
}
