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
    public let stableKey: String?
    /// Full provider metadata belongs to the iPhone library, outside the wire manifest.
    public let platformTrack: Track?

    public init(
        trackID: Int,
        provider: MusicProvider?,
        assetHash: String?,
        title: String,
        artistNames: String,
        stableKey: String? = nil,
        platformTrack: Track? = nil
    ) {
        self.trackID = trackID
        self.provider = provider
        self.assetHash = assetHash
        self.title = title
        self.artistNames = artistNames
        self.stableKey = stableKey
        self.platformTrack = platformTrack
    }

    public init(record: LocalTrackRecord) {
        self.init(
            trackID: record.id,
            provider: nil,
            assetHash: record.assetHash,
            title: record.track.name,
            artistNames: record.track.artistNames,
            stableKey: "local:\(record.identityHash)"
        )
    }

    public init(platformTrack: Track) {
        let projected = platformTrack.projectedForWatch()
        self.init(trackID: projected.id, provider: platformTrack.provider, assetHash: nil,
                  title: platformTrack.name, artistNames: platformTrack.artistNames,
                  stableKey: platformTrack.platformIdentityKey, platformTrack: platformTrack)
    }
}

public struct GoCoFollowedPlaylist: Codable, Equatable, Sendable {
    public let provider: MusicProvider
    public let playlistID: Int
    public let accountID: String?

    public init(provider: MusicProvider, playlistID: Int, accountID: String?) {
        self.provider = provider
        self.playlistID = playlistID
        self.accountID = accountID
    }
}

/// Pure diff result when comparing an existing followed playlist against a
/// newly fetched platform snapshot.
public struct GoCoFollowedPlaylistDiff: Equatable, Sendable {
    public let added: [GoCoPlaylistMember]
    public let removed: [GoCoPlaylistMember]
    public let orderChanged: Bool
    public let titleChanged: Bool
    public let isIncompleteSnapshot: Bool

    public var hasChanges: Bool {
        !isIncompleteSnapshot && (!added.isEmpty || !removed.isEmpty || orderChanged || titleChanged)
    }

    public var needsAudioSync: Bool {
        !isIncompleteSnapshot && !added.isEmpty
    }

    public var manifestOnly: Bool {
        !isIncompleteSnapshot && added.isEmpty && removed.isEmpty && (orderChanged || titleChanged)
    }

    public static func compute(
        previousTitle: String,
        previousMembers: [GoCoPlaylistMember],
        fetchedTitle: String,
        fetchedMembers: [GoCoPlaylistMember]
    ) -> GoCoFollowedPlaylistDiff {
        if fetchedMembers.isEmpty && !previousMembers.isEmpty {
            return GoCoFollowedPlaylistDiff(
                added: [],
                removed: [],
                orderChanged: false,
                titleChanged: false,
                isIncompleteSnapshot: true
            )
        }
        let previousIDs = Set(previousMembers.map(\.trackID))
        let fetchedIDs = Set(fetchedMembers.map(\.trackID))
        let added = fetchedMembers.filter { !previousIDs.contains($0.trackID) }
        let removed = previousMembers.filter { !fetchedIDs.contains($0.trackID) }
        let orderChanged = previousMembers.map(\.trackID) != fetchedMembers.map(\.trackID)
        let trimmedTitle = fetchedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleChanged = !trimmedTitle.isEmpty && trimmedTitle != previousTitle
        return GoCoFollowedPlaylistDiff(
            added: added,
            removed: removed,
            orderChanged: orderChanged,
            titleChanged: titleChanged,
            isIncompleteSnapshot: false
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
    public var followedSource: GoCoFollowedPlaylist?

    public init(
        id: Int,
        name: String,
        version: Int = 1,
        members: [GoCoPlaylistMember] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        followedSource: GoCoFollowedPlaylist? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.members = members
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.followedSource = followedSource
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
        // Recovery metadata is deliberately excluded from the persisted keys.
        var needsBackup = false

        private enum CodingKeys: String, CodingKey {
            case nextSequence, playlists, pinnedPlaylistIDs
        }

        init(nextSequence: Int, playlists: [GoCoPlaylist], pinnedPlaylistIDs: Set<Int> = []) {
            self.nextSequence = nextSequence
            self.playlists = playlists
            self.pinnedPlaylistIDs = pinnedPlaylistIDs
        }

        private struct PlaylistID: Decodable { let id: Int }

        /// Read each row independently and reserve readable IDs even if other
        /// fields are damaged, so new playlists cannot replace them on the watch.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let savedSequence = try? c.decode(Int.self, forKey: .nextSequence)
            nextSequence = savedSequence ?? 1
            playlists = []
            var rows = try c.nestedUnkeyedContainer(forKey: .playlists)
            var ids: Set<Int> = []
            var firstUnused = 1
            while !rows.isAtEnd {
                let row = try rows.superDecoder()
                let playlist = try? GoCoPlaylist(from: row)
                if let id = playlist?.id ?? (try? PlaylistID(from: row))?.id,
                   id < 0, id > -Int(Int32.max) {
                    firstUnused = max(firstUnused, 1 - id)
                }
                guard let playlist, ids.insert(playlist.id).inserted else {
                    needsBackup = true
                    continue
                }
                playlists.append(playlist)
            }
            if savedSequence == nil || nextSequence < firstUnused || nextSequence > Int(Int32.max) {
                needsBackup = true
                nextSequence = firstUnused
            }
            // Older indexes carry no pins.
            if c.contains(.pinnedPlaylistIDs) {
                if let pins = try? c.decode(Set<Int>.self, forKey: .pinnedPlaylistIDs) {
                    pinnedPlaylistIDs = pins.intersection(ids)
                } else {
                    needsBackup = true
                }
            }
        }

        mutating func allocateID() -> Int {
            let limit = Int(Int32.max)
            while playlists.contains(where: { $0.id == -nextSequence }) {
                nextSequence = nextSequence == limit ? 1 : nextSequence + 1
            }
            let id = -nextSequence
            nextSequence = nextSequence == limit ? 1 : nextSequence + 1
            return id
        }
    }

    public init(directory: URL = GoCoPaths.applicationSupport.appendingPathComponent("GoCoPlaylists", isDirectory: true)) {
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

    public func create(name: String, members: [GoCoPlaylistMember] = [],
                       followedSource: GoCoFollowedPlaylist? = nil) -> GoCoPlaylist {
        createAndSave(name: name, members: members, followedSource: followedSource).playlist
    }

    /// Only a committed playlist may be published to the watch.
    public func createIfPossible(name: String, members: [GoCoPlaylistMember] = [],
                                 followedSource: GoCoFollowedPlaylist? = nil) -> GoCoPlaylist? {
        let result = createAndSave(name: name, members: members, followedSource: followedSource)
        return result.saved ? result.playlist : nil
    }

    private func createAndSave(name: String, members: [GoCoPlaylistMember],
                               followedSource: GoCoFollowedPlaylist?) -> (playlist: GoCoPlaylist, saved: Bool) {
        loadIfNeeded()
        var state = state ?? State(nextSequence: 1, playlists: [])
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = GoCoPlaylist(
            id: state.allocateID(),
            name: trimmed.isEmpty ? String(localized: "未命名播放列表") : trimmed,
            version: 1,
            members: Self.deduplicated(members),
            followedSource: followedSource
        )
        state.playlists.insert(playlist, at: 0)
        return (playlist, persist(state))
    }

    public func refreshFollowed(id: Int, title: String, members: [GoCoPlaylistMember]) -> GoCoPlaylist? {
        mutate(id: id) { playlist in
            let ordered = Self.deduplicated(members)
            guard playlist.followedSource != nil,
                  !(ordered.isEmpty && !playlist.members.isEmpty) else { return false }
            let nextTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = nextTitle.isEmpty ? playlist.name : nextTitle
            guard playlist.name != resolvedTitle || playlist.members != ordered else { return false }
            playlist.name = resolvedTitle
            playlist.members = ordered
            return true
        }
    }

    @discardableResult
    public func unfollow(id: Int) -> GoCoPlaylist? {
        mutate(id: id) { playlist in
            guard playlist.followedSource != nil else { return false }
            playlist.followedSource = nil
            return true
        }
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

    @discardableResult
    public func delete(id: Int) -> Bool {
        loadIfNeeded()
        guard var state, state.playlists.contains(where: { $0.id == id }) else { return false }
        state.playlists.removeAll { $0.id == id }
        state.pinnedPlaylistIDs.remove(id)
        return persist(state)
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
        return persist(state)
    }

    public func isPinned(id: Int) -> Bool {
        loadIfNeeded()
        return state?.pinnedPlaylistIDs.contains(id) == true
    }

    public func pinnedPlaylistIDs() -> Set<Int> {
        loadIfNeeded()
        return state?.pinnedPlaylistIDs ?? []
    }

    /// Updates display fields and `assetHash` for a local track across every
    /// playlist containing it, preserving `trackID` and `stableKey`.
    /// Returns the IDs (`Int`) of playlists that changed.
    @discardableResult
    public func refreshLocalMember(_ record: LocalTrackRecord) -> [Int] {
        loadIfNeeded()
        guard var state else { return [] }
        var modifiedIDs: [Int] = []
        let now = Date()

        for playlistIndex in state.playlists.indices {
            var changed = false
            for memberIndex in state.playlists[playlistIndex].members.indices {
                let member = state.playlists[playlistIndex].members[memberIndex]
                guard member.provider == nil, member.trackID == record.id else { continue }
                let nextTitle = record.track.name
                let nextArtists = record.track.artistNames
                let nextAssetHash = record.assetHash
                guard member.title != nextTitle
                    || member.artistNames != nextArtists
                    || member.assetHash != nextAssetHash else { continue }

                state.playlists[playlistIndex].members[memberIndex] = GoCoPlaylistMember(
                    trackID: member.trackID,
                    provider: member.provider,
                    assetHash: nextAssetHash,
                    title: nextTitle,
                    artistNames: nextArtists,
                    stableKey: member.stableKey,
                    platformTrack: member.platformTrack
                )
                changed = true
            }
            if changed {
                state.playlists[playlistIndex].version += 1
                state.playlists[playlistIndex].updatedAt = now
                modifiedIDs.append(state.playlists[playlistIndex].id)
            }
        }

        if !modifiedIDs.isEmpty, !persist(state) { return [] }
        return modifiedIDs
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
        return persist(state) ? playlist : nil
    }

    // MARK: - Persistence

    private func loadIfNeeded() {
        guard state == nil else { return }
        let data: Data
        do {
            data = try Data(contentsOf: indexURL)
        } catch CocoaError.fileReadNoSuchFile {
            state = State(nextSequence: 1, playlists: [])
            return
        } catch {
            // A locked or temporarily unavailable index must be retried.
            GoCoRunLog.error(.storage, "无法读取播放列表，已暂停写入")
            return
        }
        let decoded = try? JSONDecoder().decode(State.self, from: data)
        var recovered = decoded ?? State(nextSequence: 1, playlists: [])
        if decoded == nil || recovered.needsBackup {
            // Keep the original in place until the repaired snapshot is committed.
            let backup = directory.appendingPathComponent("playlists-unreadable-\(UUID().uuidString).json")
            do {
                try data.write(to: backup, options: .withoutOverwriting)
                recovered.needsBackup = false
            } catch {
                GoCoRunLog.error(.storage, "无法备份受损的播放列表，已暂停写入")
                return
            }
        }
        state = recovered
        if decoded == nil || decoded?.needsBackup == true { persist(recovered) }
    }

    @discardableResult
    private func persist(_ candidate: State) -> Bool {
        guard state != nil else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try LocalAudioImporter.excludeFromBackup(directory)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(candidate)
            // Atomic write keeps a crash from leaving a half-written index.
            try data.write(to: indexURL, options: .atomic)
            state = candidate
            return true
        } catch {
            GoCoRunLog.error(.storage, "无法保存播放列表，已保留原索引")
            return false
        }
    }
}
