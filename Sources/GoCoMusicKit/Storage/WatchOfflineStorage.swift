import Darwin
import Foundation
import SQLite3

/// Persistent metadata for a single track stored offline for Apple Watch playback.
public struct WatchOfflineItem: Codable, Equatable, Identifiable, Sendable {
    public var id: Int { track.id }
    public let track: Track
    public let provider: MusicProvider
    /// The source the file came from: a provider's name, `custom`, or `local`
    /// for a file imported on the iPhone. Defaults to the provider for items
    /// stored before this field existed.
    public let sourceName: String
    public let quality: String
    public let format: OfflineAudioFormat
    public let byteCount: Int64
    public let duration: TimeInterval
    /// Content identity of the file as sent; receipts match on this.
    public let assetHash: String?
    /// File name under `audio/`. A re-import while an old version is still leased
    /// keeps both files, so the leased one needs its own name to be found again.
    /// Decoding without it derives the name from `format`, older items' shape.
    public let fileName: String
    public var playlistIDs: Set<Int>
    public var isPinned: Bool
    public var lastPlayedAt: Date?
    public let addedAt: Date
    public var hasLyrics: Bool
    /// File name under `artwork/`: the 300×300 JPEG prepared on the iPhone.
    /// `nil` for older receipts and for tracks sent without artwork.
    public var artworkFileName: String?

    public init(
        track: Track,
        provider: MusicProvider? = nil,
        sourceName: String? = nil,
        quality: String,
        format: OfflineAudioFormat,
        byteCount: Int64,
        duration: TimeInterval,
        assetHash: String? = nil,
        playlistIDs: Set<Int> = [],
        isPinned: Bool = true,
        lastPlayedAt: Date? = nil,
        addedAt: Date = Date(),
        hasLyrics: Bool = false,
        fileName: String? = nil,
        artworkFileName: String? = nil
    ) {
        let resolvedProvider = provider ?? track.provider
        self.track = track
        self.provider = resolvedProvider
        self.sourceName = sourceName ?? resolvedProvider.rawValue
        self.quality = quality
        self.assetHash = assetHash
        self.format = format
        self.fileName = fileName ?? "\(track.id).\(format.rawValue)"
        self.byteCount = byteCount
        self.duration = duration
        self.playlistIDs = playlistIDs
        self.isPinned = isPinned
        self.lastPlayedAt = lastPlayedAt
        self.addedAt = addedAt
        self.hasLyrics = hasLyrics
        self.artworkFileName = artworkFileName
    }

    private enum CodingKeys: String, CodingKey {
        case track, provider, sourceName, quality, format, byteCount, duration, assetHash
        case playlistIDs, isPinned, lastPlayedAt, addedAt, hasLyrics, fileName, artworkFileName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        track = try c.decode(Track.self, forKey: .track)
        provider = try c.decode(MusicProvider.self, forKey: .provider)
        sourceName = (try? c.decode(String.self, forKey: .sourceName)) ?? provider.rawValue
        quality = try c.decode(String.self, forKey: .quality)
        format = try c.decode(OfflineAudioFormat.self, forKey: .format)
        fileName = (try? c.decode(String.self, forKey: .fileName)) ?? "\(track.id).\(format.rawValue)"
        byteCount = try c.decode(Int64.self, forKey: .byteCount)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        assetHash = try? c.decode(String.self, forKey: .assetHash)
        playlistIDs = (try? c.decode(Set<Int>.self, forKey: .playlistIDs)) ?? []
        isPinned = (try? c.decode(Bool.self, forKey: .isPinned)) ?? true
        lastPlayedAt = try? c.decode(Date.self, forKey: .lastPlayedAt)
        addedAt = (try? c.decode(Date.self, forKey: .addedAt)) ?? Date()
        hasLyrics = (try? c.decode(Bool.self, forKey: .hasLyrics)) ?? false
        artworkFileName = try? c.decode(String.self, forKey: .artworkFileName)
    }

    public func makeDescriptor() -> OfflineAudioDescriptor {
        let identity = OfflineAudioIdentity(
            accountScope: "watch:\(sourceName)",
            trackID: track.id,
            source: sourceName,
            quality: quality,
            format: format,
            contentMD5: ""
        )
        return OfflineAudioDescriptor(identity: identity, byteCount: byteCount, duration: max(duration, 0.1))
    }
}

/// One member of an ordered playlist plus whether the watch can play it now.
public struct WatchPlaylistMemberReadiness: Equatable, Sendable {
    public let member: WatchPlaylistMember
    public let isReady: Bool

    public init(member: WatchPlaylistMember, isReady: Bool) {
        self.member = member
        self.isReady = isReady
    }
}

/// SQLite-backed offline storage for all 5 `MusicProvider` sources under
/// `GoCoPaths.applicationSupport/WatchOffline/` (`isExcludedFromBackup = true`).
///
/// Guarantees:
/// - Never stores files in `Caches/` or `QishuiAudio.directory`.
/// - Supports APFS copy-on-write (`copyItem`) imports so Qishui decrypted tracks can be saved
///   before `discardWatchPreparation`.
/// - `acquireOfflinePlayback` returns a lease whose release NEVER deletes an active offline file.
/// - Enforces configurable storage quotas with LRU eviction of unpinned tracks only.
/// What the watch's cold-start Mark-and-Sweep found and removed.
public struct WatchOfflineCollectionReport: Equatable, Sendable {
    /// Files whose track has no record but is still named by a playlist
    /// manifest or the playback checkpoint. They were adopted, not removed.
    public let adoptedTrackIDs: [Int]
    /// Files removed because nothing references their track any more.
    public let removedFileNames: [String]
    /// Records whose audio file was missing; the record was dropped so no
    /// playlist keeps a promise the file cannot keep.
    public let droppedTrackIDs: [Int]
    public let reclaimedBytes: Int64

    public init(
        adoptedTrackIDs: [Int],
        removedFileNames: [String],
        droppedTrackIDs: [Int],
        reclaimedBytes: Int64
    ) {
        self.adoptedTrackIDs = adoptedTrackIDs
        self.removedFileNames = removedFileNames
        self.droppedTrackIDs = droppedTrackIDs
        self.reclaimedBytes = reclaimedBytes
    }

    public var isEmpty: Bool {
        adoptedTrackIDs.isEmpty && removedFileNames.isEmpty && droppedTrackIDs.isEmpty
    }
}

public actor WatchOfflineStore {
    public static let defaultMinimumFreeBytes: Int64 = 256_000_000

    public nonisolated let directory: URL
    private let minimumFreeBytes: Int64
    private let validateAudio: @Sendable (URL, OfflineAudioDescriptor) async throws -> Void
    private let freeSpace: @Sendable (URL) throws -> Int64

    private var database: WatchOfflineDatabase?
    private var activeLeases: [UUID: Int] = [:]
    /// User deletions requested while the track was playing: the record and
    /// files go when the last lease ends.
    private var pendingDeletion: Set<Int> = []
    /// File names a lease still reads after a newer import replaced the record.
    /// They are unlinked when the last lease on the track is released, so
    /// repeated re-sends during one playback session never leak old bytes.
    private var previousFiles: [Int: Set<String>] = [:]
    private struct PendingArtwork {
        let expectedAssetHash: String?
        let fileURL: URL
    }

    /// Sidecar covers that arrived before their matching audio version committed.
    /// Kept under `staging/` so orphaned entries are swept on cold start.
    private var pendingArtwork: [Int: PendingArtwork] = [:]

    /// The version the record published before its latest re-import, so a
    /// replaced file is still reported as stored while its lease lasts.
    private var replacedAssetHashes: [Int: String?] = [:]

    public init(
        directory: URL = GoCoPaths.applicationSupport.appendingPathComponent("WatchOffline", isDirectory: true),
        minimumFreeBytes: Int64 = WatchOfflineStore.defaultMinimumFreeBytes,
        validateAudio: @escaping @Sendable (URL, OfflineAudioDescriptor) async throws -> Void = { url, descriptor in
            try await Task.detached(priority: .utility) {
                try OfflineAudioValidator.validate(url: url, descriptor: descriptor)
            }.value
        },
        freeSpace: @escaping @Sendable (URL) throws -> Int64 = { url in
            let values = try FileManager.default.attributesOfFileSystem(forPath: url.path)
            guard let free = values[.systemFreeSize] as? NSNumber else {
                throw OfflineAudioError.insufficientSpace
            }
            return free.int64Value
        }
    ) {
        self.directory = directory
        self.minimumFreeBytes = minimumFreeBytes
        self.validateAudio = validateAudio
        self.freeSpace = freeSpace
    }

    // MARK: - Queries

    /// One a newer import replaced while it was playing stays listed: its
    /// record is still the published version until the lease ends. A track
    /// the user deleted mid-playback is withheld until the lease ends.
    public func allItems() throws -> [WatchOfflineItem] {
        try preparedDatabase().allItems().filter { !pendingDeletion.contains($0.id) }
    }

    public func validateExistingData() throws {
        let database = try preparedDatabase()
        _ = try database.allItems()
        _ = try database.allPlaylists()
    }

    public func playableItems() throws -> [WatchOfflineItem] {
        try allItems().filter { item in
            let file = audioFileURL(for: item)
            guard FileManager.default.isReadableFile(atPath: file.path),
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
            return size > 0 && Int64(size) == item.byteCount
        }
    }

    /// A track whose user deletion still awaits its lease's release reads as
    /// gone; a replaced one still reads as present.
    public func item(trackID: Int) throws -> WatchOfflineItem? {
        guard !pendingDeletion.contains(trackID) else { return nil }
        return try preparedDatabase().item(trackID: trackID)
    }

    public func totalUsedBytes() throws -> Int64 {
        try allItems().reduce(0) { $0 + $1.byteCount }
    }

    public func audioFileURL(for item: WatchOfflineItem) -> URL {
        audioDirectory.appendingPathComponent(item.fileName)
    }

    /// Builds the local path from published metadata without touching the file system.
    public nonisolated func storedArtworkURL(for item: WatchOfflineItem) -> URL? {
        guard let name = item.artworkFileName, !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\0") else { return nil }
        return artworkDirectory.appendingPathComponent(name, isDirectory: false)
    }

    /// The 300×300 JPEG the iPhone prepared for this track, if it sent one.
    public func artworkFileURL(for item: WatchOfflineItem) -> URL? {
        guard let url = storedArtworkURL(for: item) else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func lyrics(for trackID: Int) -> LyricResponse? {
        let url = lyricsURL(trackID: trackID)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LyricResponse.self, from: data)
    }

    // MARK: - Import & Save

    /// Imports an audio file into `WatchOffline/audio/`, validates it, optionally saves lyrics,
    /// and enforces `storageLimit`.
    ///
    /// Pass `copySource: true` for Qishui decrypted temp files so APFS copy-on-write clones the
    /// file safely without touching `QishuiAudio.directory`.
    @discardableResult
    public func importAudio(
        from sourceURL: URL,
        track: Track,
        provider: MusicProvider? = nil,
        sourceName: String? = nil,
        quality: String,
        format: OfflineAudioFormat,
        duration: TimeInterval,
        assetHash: String? = nil,
        lyrics: LyricResponse? = nil,
        artworkFileURL: URL? = nil,
        playlistID: Int? = nil,
        isPinned: Bool = true,
        copySource: Bool = true,
        storageLimit: WatchStorageLimit = .twoGB,
        protectedTrackIDs: Set<Int> = [],
        now: Date = Date()
    ) async throws -> WatchOfflineItem {
        let db = try preparedDatabase()
        try makeDirectory(audioDirectory)
        try makeDirectory(stagingDirectory)
        try makeDirectory(lyricsDirectory)

        let attrs = try sourceURL.resourceValues(forKeys: [.fileSizeKey])
        guard let rawSize = attrs.fileSize, rawSize > 0 else {
            throw OfflineAudioError.incomplete
        }
        let byteCount = Int64(rawSize)
        if minimumFreeBytes > 0 {
            let free = try freeSpace(directory)
            guard free - byteCount >= minimumFreeBytes else {
                throw OfflineAudioError.insufficientSpace
            }
        }

        let resolvedProvider = provider ?? track.provider
        let resolvedSource = sourceName ?? resolvedProvider.rawValue
        guard OfflineAudioIdentity.watchSources.contains(resolvedSource)
            || (resolvedSource == resolvedProvider.rawValue && resolvedProvider == track.provider)
        else { throw OfflineAudioError.invalidResource }
        let resolvedDuration = duration > 0 ? duration : max(track.duration, 1)
        let identity = OfflineAudioIdentity(
            accountScope: "watch:\(resolvedSource)",
            trackID: track.id,
            source: resolvedSource,
            quality: quality.isEmpty ? AudioQuality.standard.rawValue : quality,
            format: format,
            contentMD5: ""
        )
        let descriptor = OfflineAudioDescriptor(identity: identity, byteCount: byteCount, duration: resolvedDuration)
        try descriptor.validateForWatch()

        let staging = stagingDirectory.appendingPathComponent("\(track.id)-\(UUID().uuidString).\(format.rawValue)")
        defer { try? FileManager.default.removeItem(at: staging) }

        if copySource {
            try FileManager.default.copyItem(at: sourceURL, to: staging)
        } else {
            do {
                try FileManager.default.moveItem(at: sourceURL, to: staging)
            } catch {
                try FileManager.default.copyItem(at: sourceURL, to: staging)
                try? FileManager.default.removeItem(at: sourceURL)
            }
        }

        try await validateAudio(staging, descriptor)

        let previous = try db.item(trackID: track.id)
        if let previous, previous.assetHash != nil {
            let existingKey = previous.track.watchIdentityKey ?? previous.track.platformIdentityKey
            let incomingKey = track.watchIdentityKey ?? track.platformIdentityKey
            if let existingKey, let incomingKey, existingKey != incomingKey {
                throw OfflineAudioError.database("歌曲标识冲突，已保留 Apple Watch 上的原文件。")
            }
            if (previous.sourceName == LocalTrackSource.sourceName || previous.track.isGoCoLocal)
                != (resolvedSource == LocalTrackSource.sourceName || track.isGoCoLocal) {
                throw OfflineAudioError.database("歌曲标识冲突，已保留 Apple Watch 上的原文件。")
            }
        }
        if pendingDeletion.contains(track.id) {
            clearPendingArtwork(trackID: track.id)
            throw OfflineAudioError.retained
        }
        // Validation can suspend. Plan from the current inventory now, before
        // publishing any files, and only evict once the new record commits.
        let pinned = isPinned || previous?.isPinned == true
        let evictions = try plannedQuotaEvictions(
            maxBytes: storageLimit.maxBytes,
            protectedTrackIDs: protectedTrackIDs,
            importing: (track.id, byteCount, pinned)
        )
        var playlistIDs = previous?.playlistIDs ?? []
        if let playlistID { playlistIDs.insert(playlistID) }
        // An ordered manifest may have arrived before its audio.
        for playlist in try db.allPlaylists() where playlist.members.contains(where: { $0.trackID == track.id }) {
            playlistIDs.insert(playlist.playlistID)
        }

        // Keep the old files and lease bookkeeping intact until SQLite commits.
        let fileName = "\(track.id)-\(UUID().uuidString).\(format.rawValue)"
        let destination = audioDirectory.appendingPathComponent(fileName)
        try FileManager.default.moveItem(at: staging, to: destination)
        var committed = false
        var newArtwork: URL?
        var stagedLyrics: URL?
        defer {
            if !committed {
                try? FileManager.default.removeItem(at: destination)
                if let newArtwork { try? FileManager.default.removeItem(at: newArtwork) }
            }
            if let stagedLyrics { try? FileManager.default.removeItem(at: stagedLyrics) }
        }
        try protect(destination)
        if let artworkFileURL {
            newArtwork = try storeArtworkFile(from: artworkFileURL, trackID: track.id, preferredName: nil)
        } else if let pending = pendingArtwork[track.id],
                  pending.expectedAssetHash == nil || pending.expectedAssetHash == assetHash {
            newArtwork = try storeArtworkFile(from: pending.fileURL, trackID: track.id, preferredName: nil)
        }
        if let lyrics {
            let url = stagingDirectory.appendingPathComponent("\(fileName).json")
            stagedLyrics = url
            try JSONEncoder().encode(lyrics).write(to: url)
            try protect(url)
        }
        var item = WatchOfflineItem(
            track: track,
            provider: resolvedProvider,
            sourceName: resolvedSource,
            quality: identity.quality,
            format: format,
            byteCount: byteCount,
            duration: resolvedDuration,
            assetHash: assetHash,
            playlistIDs: playlistIDs,
            isPinned: pinned,
            lastPlayedAt: previous?.lastPlayedAt,
            addedAt: now,
            hasLyrics: lyrics != nil || previous?.hasLyrics == true,
            fileName: fileName,
            artworkFileName: newArtwork?.lastPathComponent ?? previous?.artworkFileName
        )
        try db.save(item)
        committed = true
        clearPendingArtwork(trackID: track.id)
        if let previous {
            if activeLeases.values.contains(track.id) {
                previousFiles[track.id, default: []].insert(previous.fileName)
                if let old = previous.assetHash { replacedAssetHashes[track.id] = old }
            } else {
                try? FileManager.default.removeItem(at: audioFileURL(for: previous))
            }
            if newArtwork != nil, let old = previous.artworkFileName {
                try? FileManager.default.removeItem(at: artworkDirectory.appendingPathComponent(old))
            }
        }
        // The watch reads lyrics directly from this stable, per-track path.
        // A same-volume rename publishes the protected file atomically.
        if let stagedLyrics, rename(stagedLyrics.path, lyricsURL(trackID: track.id).path) != 0,
           previous?.hasLyrics != true {
            item.hasLyrics = false
            try db.save(item)
        }
        for id in evictions { try deleteFilesAndRecord(trackID: id) }
        return item
    }

    /// Files a received 300×300 JPEG beside a track. If the audio record is
    /// not yet present or still holds a different version, the cover is staged
    /// under `staging/` and attached when the matching `importAudio` commits.
    /// Returns the updated record only when the JPEG was committed to an existing track.
    @discardableResult
    public func saveArtwork(from sourceURL: URL, trackID: Int, fileName: String, expectedAssetHash: String?) async throws -> WatchOfflineItem? {
        let db = try preparedDatabase()
        guard let item = try db.item(trackID: trackID) else {
            try stagePendingArtwork(from: sourceURL, trackID: trackID, expectedAssetHash: expectedAssetHash)
            return nil
        }
        if let expectedAssetHash, let stored = item.assetHash, stored != expectedAssetHash {
            // Keep staged for a newer version import without replacing the current cover.
            try stagePendingArtwork(from: sourceURL, trackID: trackID, expectedAssetHash: expectedAssetHash)
            return nil
        }
        guard let written = try storeArtworkFile(from: sourceURL, trackID: trackID, preferredName: fileName) else {
            return nil
        }
        var updated = item
        updated.artworkFileName = written.lastPathComponent
        do {
            try db.save(updated)
        } catch {
            try? FileManager.default.removeItem(at: written)
            throw error
        }
        clearPendingArtwork(trackID: trackID)
        if let old = item.artworkFileName, old != written.lastPathComponent {
            try? FileManager.default.removeItem(at: artworkDirectory.appendingPathComponent(old))
        }
        return updated
    }

    private func stagePendingArtwork(from sourceURL: URL, trackID: Int, expectedAssetHash: String?) throws {
        clearPendingArtwork(trackID: trackID)
        try makeDirectory(stagingDirectory)
        let ext = sourceURL.pathExtension.isEmpty ? "jpg" : sourceURL.pathExtension.lowercased()
        let target = stagingDirectory.appendingPathComponent("pending-artwork-\(trackID)-\(UUID().uuidString).\(ext)")
        do {
            try FileManager.default.copyItem(at: sourceURL, to: target)
            try protect(target)
            pendingArtwork[trackID] = PendingArtwork(expectedAssetHash: expectedAssetHash, fileURL: target)
        } catch {
            try? FileManager.default.removeItem(at: target)
        }
    }

    private func clearPendingArtwork(trackID: Int) {
        guard let pending = pendingArtwork.removeValue(forKey: trackID) else { return }
        try? FileManager.default.removeItem(at: pending.fileURL)
    }

    private func storeArtworkFile(from sourceURL: URL, trackID: Int, preferredName: String?) throws -> URL? {
        try makeDirectory(artworkDirectory)
        let ext = sourceURL.pathExtension.isEmpty ? "jpg" : sourceURL.pathExtension.lowercased()
        let name = "\(trackID)-\(UUID().uuidString).\(ext)"
        let target = artworkDirectory.appendingPathComponent(name)
        do {
            try FileManager.default.copyItem(at: sourceURL, to: target)
            try protect(target)
            return target
        } catch {
            try? FileManager.default.removeItem(at: target)
            return nil
        }
    }

    public func saveLyrics(_ lyrics: LyricResponse, for trackID: Int) throws {
        let db = try preparedDatabase()
        try makeDirectory(lyricsDirectory)
        try writeLyrics(lyrics, trackID: trackID)
        if var existing = try db.item(trackID: trackID), !existing.hasLyrics {
            existing.hasLyrics = true
            try db.save(existing)
        }
    }

    // MARK: - Safe Playback Leases

    /// Acquires a read-only playback lease for an offline track and updates `lastPlayedAt`.
    public func acquirePlaybackLease(trackID: Int, now: Date = Date()) throws -> OfflinePlaybackLease? {
        let db = try preparedDatabase()
        // A delete-when-lease-ends request must not hand out a new lease.
        if pendingDeletion.contains(trackID) { return nil }
        // A file replaced under an older lease is still published here: it is
        // the version the watch reports as stored and the player should read.
        guard var item = try db.item(trackID: trackID) else { return nil }
        let fileURL = audioDirectory.appendingPathComponent(item.fileName)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            // The listed file is gone (deleted or replaced elsewhere). Leave
            // the record for `enforceQuota`/an import to repair; removing it
            // here would erase the identity of a file another player holds.
            return nil
        }
        item.lastPlayedAt = now
        try db.save(item)
        let token = UUID()
        activeLeases[token] = trackID
        return OfflinePlaybackLease(token: token, descriptor: item.makeDescriptor(), url: fileURL)
    }

    /// Releases an active offline playback lease.
    ///
    /// NEVER deletes the offline audio file unless the user explicitly requested deletion
    /// while that track was playing. A deletion requested during a newer
    /// import's overlap removes only the older file this lease held.
    public func releasePlaybackLease(_ lease: OfflinePlaybackLease) throws {
        guard let trackID = activeLeases.removeValue(forKey: lease.token) else { return }
        // More players may still be reading this track: nothing goes yet.
        guard !activeLeases.values.contains(trackID) else { return }
        let remaining = previousFiles.removeValue(forKey: trackID) ?? []
        replacedAssetHashes.removeValue(forKey: trackID)
        for name in remaining {
            // The last lease has ended: the version each one read goes now.
            let url = audioDirectory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        guard pendingDeletion.remove(trackID) != nil else { return }
        // The user deleted the track while it was playing: the request stands,
        // whatever file the record points at now.
        try deleteFilesAndRecord(trackID: trackID)
        if FileManager.default.fileExists(atPath: lease.url.path) {
            try? FileManager.default.removeItem(at: lease.url)
        }
    }

    /// The asset version the watch currently publishes for a track, or `nil`
    /// when it holds no playable record (deleted, or gone from the store).
    public func currentAssetVersion(trackID: Int) throws -> String? {
        if let replaced = replacedAssetHashes[trackID] { return replaced }
        guard let item = try preparedDatabase().item(trackID: trackID) else { return nil }
        let url = audioDirectory.appendingPathComponent(item.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return item.assetHash
    }

    /// The file a lease holds, or the currently published file for the track.
    public func fileURL(forTrackID trackID: Int, lease: OfflinePlaybackLease?) throws -> URL? {
        if let lease { return lease.url }
        guard let item = try item(trackID: trackID) else { return nil }
        return audioDirectory.appendingPathComponent(item.fileName)
    }

    // MARK: - Deletion & LRU Quota Eviction

    public func removeTrack(trackID: Int) throws {
        if activeLeases.values.contains(trackID) {
            pendingDeletion.insert(trackID)
            return
        }
        try deleteFilesAndRecord(trackID: trackID)
    }

    // MARK: - Ordered Playlists

    /// Applies a playlist manifest. Membership is versioned: an older manifest
    /// never replaces a newer one, and a repeat of the current version is
    /// idempotent. Audio is never touched — a manifest is a claim about order
    /// and membership, and readiness is computed from the asset index.
    @discardableResult
    public func applyPlaylistManifest(_ manifest: WatchPlaylistManifest) throws -> WatchPlaylistManifest {
        let db = try preparedDatabase()
        if let existing = try db.playlist(id: manifest.playlistID), existing.version > manifest.version {
            return existing
        }
        let ordered = WatchPlaylistManifest(
            playlistID: manifest.playlistID,
            kind: manifest.kind,
            name: manifest.name,
            version: manifest.version,
            members: manifest.members.sorted { $0.position < $1.position },
            isTruncated: manifest.isTruncated,
            updatedAt: manifest.updatedAt
        )
        try db.savePlaylist(ordered)
        // A manifest can land after the audio: tag newly included stored copies
        // and clear the playlist tag from tracks removed in this version.
        let memberIDs = Set(ordered.members.map(\.trackID))
        for var item in try db.allItems() {
            let shouldInclude = memberIDs.contains(item.id)
            let currentlyIncluded = item.playlistIDs.contains(ordered.playlistID)
            if shouldInclude && !currentlyIncluded {
                item.playlistIDs.insert(ordered.playlistID)
                try db.save(item)
            } else if !shouldInclude && currentlyIncluded {
                item.playlistIDs.remove(ordered.playlistID)
                try db.save(item)
            }
        }
        return ordered
    }

    public func playlist(id: Int) throws -> WatchPlaylistManifest? {
        try preparedDatabase().playlist(id: id)
    }

    public func playlists() throws -> [WatchPlaylistManifest] {
        try preparedDatabase().allPlaylists()
    }

    public func removePlaylistRecord(playlistID: Int) throws {
        try preparedDatabase().removePlaylistRecord(playlistID: playlistID)
    }

    /// Which of a playlist's ordered members are currently playable. A member
    /// is ready when its track is stored and the stored version matches the
    /// manifest's `assetHash`; a manifest entry without a hash only needs the
    /// track to be present.
    public func playlistReadiness(playlistID: Int) throws -> [WatchPlaylistMemberReadiness]? {
        guard let playlist = try playlist(id: playlistID) else { return nil }
        let items = try playableItems()
        let stored = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { existing, _ in existing })
        return playlist.members.map { member in
            guard let item = stored[member.trackID] else {
                return WatchPlaylistMemberReadiness(member: member, isReady: false)
            }
            return Self.readiness(of: member, stored: item)
        }
    }

    /// The status the watch reports back for one playlist, or `nil` when it
    /// holds no manifest for it.
    public func playlistStatus(playlistID: Int) throws -> WatchPlaylistStatus? {
        guard let playlist = try playlist(id: playlistID),
              let readiness = try playlistReadiness(playlistID: playlistID) else { return nil }
        return Self.makeStatus(playlist: playlist, readiness: readiness)
    }

    public func playlistStatuses() throws -> [WatchPlaylistStatus] {
        let playlists = try playlists()
        let stored = Dictionary(try playableItems().map { ($0.id, $0) }, uniquingKeysWith: { existing, _ in existing })
        return playlists.compactMap { playlist in
            let readiness = playlist.members.map { member -> WatchPlaylistMemberReadiness in
                guard let item = stored[member.trackID] else {
                    return WatchPlaylistMemberReadiness(member: member, isReady: false)
                }
                return Self.readiness(of: member, stored: item)
            }
            return Self.makeStatus(playlist: playlist, readiness: readiness)
        }
    }

    private static func readiness(of member: WatchPlaylistMember, stored item: WatchOfflineItem)
        -> WatchPlaylistMemberReadiness {
        let knownKey = item.track.watchIdentityKey ?? item.track.platformIdentityKey
        let keyMatches = member.stableKey == nil || knownKey == member.stableKey
            || (knownKey == nil && member.stableKey?.hasPrefix("local:") == true
                && member.assetHash != nil && item.assetHash == member.assetHash)
        let versionMatches = member.assetHash.map { item.assetHash == $0 } ?? true
        return WatchPlaylistMemberReadiness(member: member, isReady: keyMatches && versionMatches)
    }

    private static func makeStatus(
        playlist: WatchPlaylistManifest,
        readiness: [WatchPlaylistMemberReadiness]
    ) -> WatchPlaylistStatus {
        let ready = readiness.filter(\.isReady)
        return WatchPlaylistStatus(
            playlistID: playlist.playlistID,
            version: playlist.version,
            readyCount: ready.count,
            memberCount: playlist.members.count,
            missingTrackIDs: readiness.filter { !$0.isReady }.map(\.member.trackID)
        )
    }

    public func removePlaylist(playlistID: Int) throws {
        let db = try preparedDatabase()
        try db.removePlaylistRecord(playlistID: playlistID)
        for var item in try db.allItems() where item.playlistIDs.contains(playlistID) {
            item.playlistIDs.remove(playlistID)
            if item.playlistIDs.isEmpty {
                try removeTrack(trackID: item.id)
            } else {
                try db.save(item)
            }
        }
    }

    /// A playlist was deleted on the iPhone, or its record here is being
    /// removed. The manifest goes, and so does every stored item's tag for
    /// it: a tag naming a playlist that no longer exists would keep showing
    /// under a group the watch can never open. The audio itself is not
    /// touched — it may still be another playlist's member or the resume
    /// point's current track; the sweep and the quota reclaim it later.
    public func removePlaylistMembership(playlistID: Int) throws {
        let db = try preparedDatabase()
        try db.removePlaylistRecord(playlistID: playlistID)
        for var item in try db.allItems() where item.playlistIDs.contains(playlistID) {
            item.playlistIDs.remove(playlistID)
            try db.save(item)
        }
    }

    @discardableResult
    public func clearUnpinned(protectedTrackIDs: Set<Int> = []) throws -> Int {
        let db = try preparedDatabase()
        var removed = 0
        for item in try db.allItems()
        where !item.isPinned && !protectedTrackIDs.contains(item.id) {
            guard !activeLeases.values.contains(item.id) else { continue }
            try deleteFilesAndRecord(trackID: item.id)
            removed += 1
        }
        return removed
    }

    public func setPinned(_ pinned: Bool, for trackID: Int) throws {
        let db = try preparedDatabase()
        guard var item = try db.item(trackID: trackID) else { return }
        item.isPinned = pinned
        try db.save(item)
    }

    /// Evicts the least-recently-played unpinned tracks until total used bytes fit within `limit`.
    /// Pinned tracks and tracks with active playback leases are never evicted.
    @discardableResult
    public func enforceQuota(
        limit: WatchStorageLimit,
        protectedTrackIDs: Set<Int> = []
    ) throws -> [Int] {
        guard let maxBytes = limit.maxBytes else { return [] }
        return try enforceQuota(maxBytes: maxBytes, protectedTrackIDs: protectedTrackIDs)
    }

    /// Evicts the least-recently-played unpinned tracks until total used bytes <= `maxBytes`.
    @discardableResult
    public func enforceQuota(
        maxBytes: Int64,
        protectedTrackIDs: Set<Int> = []
    ) throws -> [Int] {
        let evictions = try plannedQuotaEvictions(maxBytes: maxBytes, protectedTrackIDs: protectedTrackIDs)
        for id in evictions { try deleteFilesAndRecord(trackID: id) }
        return evictions
    }

    private func plannedQuotaEvictions(
        maxBytes: Int64?,
        protectedTrackIDs: Set<Int>,
        importing incoming: (id: Int, byteCount: Int64, isPinned: Bool)? = nil
    ) throws -> [Int] {
        guard let maxBytes, maxBytes >= 0 else { return [] }
        // Count a replacement only once. Its old record must never be an
        // eviction target, since deleting by ID would remove the new version.
        let items = try preparedDatabase().allItems().filter {
            $0.id != incoming?.id && !pendingDeletion.contains($0.id)
        }
        var total = items.reduce(incoming?.byteCount ?? 0) { $0 + $1.byteCount }
        guard total > maxBytes else { return [] }

        let protectedIDs = protectedTrackIDs.union(activeLeases.values)
        let evictable = items
            .filter { !$0.isPinned && !protectedIDs.contains($0.id) }
            .sorted { lhs, rhs in
                let lhsDate = lhs.lastPlayedAt ?? lhs.addedAt
                let rhsDate = rhs.lastPlayedAt ?? rhs.addedAt
                if lhsDate != rhsDate { return lhsDate < rhsDate }
                return lhs.id < rhs.id
            }

        var evicted: [Int] = []
        for candidate in evictable {
            guard total > maxBytes else { break }
            total -= candidate.byteCount
            evicted.append(candidate.id)
        }
        // Protected tracks may exceed the cache limit. An ordinary import
        // must fit or fail without displacing anything already on the watch.
        if total > maxBytes, let incoming, !incoming.isPinned, !protectedIDs.contains(incoming.id) {
            throw OfflineAudioError.insufficientSpace
        }
        return evicted
    }

    // MARK: - Private Helpers

    private var audioDirectory: URL { directory.appendingPathComponent("audio", isDirectory: true) }
    private var stagingDirectory: URL { directory.appendingPathComponent("staging", isDirectory: true) }
    private var lyricsDirectory: URL { directory.appendingPathComponent("lyrics", isDirectory: true) }
    private nonisolated var artworkDirectory: URL { directory.appendingPathComponent("artwork", isDirectory: true) }

    private func lyricsURL(trackID: Int) -> URL {
        lyricsDirectory.appendingPathComponent("\(trackID).json")
    }

    private func writeLyrics(_ lyrics: LyricResponse, trackID: Int) throws {
        let data = try JSONEncoder().encode(lyrics)
        let url = lyricsURL(trackID: trackID)
        try data.write(to: url, options: .atomic)
        try protect(url)
    }

    /// The file names an active playback lease still reads. A sweep must
    /// never unlink one of these even when its record has not caught up.
    public func leasedFileNames() throws -> Set<String> {
        guard !activeLeases.isEmpty else { return [] }
        let db = try preparedDatabase()
        var names: Set<String> = []
        for trackID in activeLeases.values {
            if let item = try db.item(trackID: trackID) {
                names.insert(item.fileName)
            }
            names.formUnion(previousFiles[trackID] ?? [])
        }
        return names
    }

    // MARK: - Cold-Start Mark-and-Sweep

    /// Sweeps orphan files on a cold start.
    ///
    /// A deletion requested while a track played is finished on the lease's
    /// release; if the app is killed first, the bytes stay behind with no
    /// record. This is the backstop the PLAN asks for: one light pass that
    /// removes audio/artwork/lyrics/staging files nothing references.
    ///
    /// - `keepingTrackIDs`: tracks named by a playlist manifest or the
    ///   playback checkpoint. A file for one of these that has no record is
    ///   adopted (its record is rebuilt from the file name and manifest, with
    ///   a hash of `nil` until the iPhone confirms a version), not deleted.
    /// - `keepingFileNames`: files a running playback lease still reads.
    /// - Leases and pending deletions are never touched.
    ///
    /// A record whose audio file is missing is dropped, so a playlist cannot
    /// keep counting a member the watch cannot play.
    @discardableResult
    public func collectOrphans(
        keepingTrackIDs: Set<Int> = [],
        keepingFileNames: Set<String> = []
    ) throws -> WatchOfflineCollectionReport {
        let db = try preparedDatabase()
        var adopted: [Int] = []
        var removedFiles: [String] = []
        var dropped: [Int] = []
        var reclaimed: Int64 = 0

        // 1. Records without a readable file.
        for item in try db.allItems() where !pendingDeletion.contains(item.id) {
            let url = audioDirectory.appendingPathComponent(item.fileName)
            guard FileManager.default.fileExists(atPath: url.path) else {
                dropped.append(item.id)
                try db.remove(trackID: item.id)
                let lyric = lyricsURL(trackID: item.id)
                if FileManager.default.fileExists(atPath: lyric.path) {
                    try? FileManager.default.removeItem(at: lyric)
                }
                if let artwork = item.artworkFileName {
                    try? FileManager.default.removeItem(
                        at: artworkDirectory.appendingPathComponent(artwork))
                }
                continue
            }
            if item.hasLyrics, !FileManager.default.fileExists(atPath: lyricsURL(trackID: item.id).path) {
                // The lyric file is gone; the record must say so rather than
                // claim a lyric the player cannot show. The audio stays.
                var repaired = item
                repaired.hasLyrics = false
                try db.save(repaired)
            }
        }

        // 2. Files with no record.
        var records = try db.allItems()
        var knownNames = Set(records.map(\.fileName))
        knownNames.formUnion(previousFiles.values.flatMap { $0 })
        knownNames.formUnion(keepingFileNames)
        var recordedIDs = Set(records.map(\.id))
        let manifestMembers = try db.allPlaylists()
            .flatMap(\.members)
            .reduce(into: [Int: WatchPlaylistMember]()) { result, member in
                result[member.trackID] = result[member.trackID] ?? member
            }
        for entry in try fileEntries(in: audioDirectory, filetypes: ["mp3", "m4a", "flac"]) {
            if knownNames.contains(entry.name) { continue }
            guard let trackID = Self.trackID(fromFileName: entry.name) else {
                // A name this store never wrote: not ours to keep.
                try? FileManager.default.removeItem(at: entry.url)
                removedFiles.append(entry.name)
                reclaimed += entry.byteCount
                continue
            }
            if keepingTrackIDs.contains(trackID), !recordedIDs.contains(trackID) {
                // Referenced by a playlist or the checkpoint: adopt it so the
                // player has an index, with an unknown version until the next
                // manifest or receipt names it. The checkpoint names a track
                // no manifest member may carry, so a file it keeps is never
                // deleted for lacking display metadata.
                let member = manifestMembers[trackID]
                let adoptedItem = Self.adoptedItem(
                    trackID: trackID,
                    fileName: entry.name,
                    format: OfflineAudioFormat(rawValue: entry.url.pathExtension.lowercased()) ?? .m4a,
                    byteCount: entry.byteCount,
                    member: member
                )
                try db.save(adoptedItem)
                adopted.append(trackID)
                knownNames.insert(entry.name)
                recordedIDs.insert(trackID)
                records.append(adoptedItem)
                continue
            }
            dropped.append(trackID)
            try? FileManager.default.removeItem(at: entry.url)
            removedFiles.append(entry.name)
            reclaimed += entry.byteCount
        }

        // 3. Artwork and lyrics with no record, and files an interrupted
        //    import left in staging.
        let liveRecords = try db.allItems()
        let liveArtwork = Set(liveRecords.compactMap(\.artworkFileName))
        for entry in try fileEntries(in: artworkDirectory, filetypes: nil) where !liveArtwork.contains(entry.name) {
            try? FileManager.default.removeItem(at: entry.url)
            removedFiles.append(entry.name)
            reclaimed += entry.byteCount
        }
        let liveLyrics = Set(liveRecords.filter(\.hasLyrics).map { "\($0.id).json" })
        for entry in try fileEntries(in: lyricsDirectory, filetypes: nil) where !liveLyrics.contains(entry.name) {
            try? FileManager.default.removeItem(at: entry.url)
            removedFiles.append(entry.name)
            reclaimed += entry.byteCount
        }
        for entry in try fileEntries(in: stagingDirectory, filetypes: nil) {
            try? FileManager.default.removeItem(at: entry.url)
            removedFiles.append(entry.name)
            reclaimed += entry.byteCount
        }

        return WatchOfflineCollectionReport(
            adoptedTrackIDs: adopted,
            removedFileNames: removedFiles,
            droppedTrackIDs: Array(Set(dropped)).sorted(),
            reclaimedBytes: reclaimed
        )
    }

    /// `\<trackID>-<uuid>.<ext>` is how `importAudio` names every file; the
    /// legacy `\<trackID>.<ext>` belongs to records stored before per-version
    /// names, so it is adopted rather than swept.
    ///
    /// A GoCo file import's track ID is negative (`-<hash prefix>`), so the
    /// name starts with `-` and `<id>-<uuid>.<ext>` reads as `--<digits>-…`.
    /// Splitting with `split(separator:)` would drop the empty leading piece
    /// and read `--123-<uuid>` as `123`, so a leading `-` is put back before
    /// the number is parsed.
    static func trackID(fromFileName name: String) -> Int? {
        let base = (name as NSString).deletingPathExtension
        // Split at the separator that follows the whole ID. A negative ID
        // puts a `-` at the start, so the search begins after it.
        let searchStart = base.hasPrefix("-") ? base.index(after: base.startIndex) : base.startIndex
        let end = base[searchStart...].firstIndex(of: "-") ?? base.endIndex
        return Int(base[..<end])
    }

    private struct FileEntry {
        let url: URL
        let name: String
        let byteCount: Int64
    }

    private func fileEntries(in directory: URL, filetypes: [String]?) throws -> [FileEntry] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        var urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )
        if let filetypes {
            urls = urls.filter { filetypes.contains($0.pathExtension.lowercased()) }
        }
        return urls.compactMap { url in
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return FileEntry(url: url, name: url.lastPathComponent, byteCount: Int64(size))
        }
    }

    private static func adoptedItem(
        trackID: Int,
        fileName: String,
        format: OfflineAudioFormat,
        byteCount: Int64,
        member: WatchPlaylistMember?
    ) -> WatchOfflineItem {
        let title = member?.title ?? "未命名曲目"
        let sourceName = member?.provider?.rawValue
            ?? (trackID > 0 ? MusicProvider.netease.rawValue : LocalTrackSource.sourceName)
        let isLocal = sourceName == LocalTrackSource.sourceName
        let resolvedProvider = isLocal ? nil : (member?.provider ?? .netease)
        let artists = member.map { [ArtistRef(id: 0, name: $0.artistNames)] } ?? []
        let album = AlbumRef(id: 0, name: "", picUrl: nil)
        let watchIdentityKey = member?.stableKey
        let track: Track
        if let resolvedProvider, watchIdentityKey == nil,
           let songSource = ProviderSongSource(rawValue: resolvedProvider.rawValue) {
            let song = ProviderSong(
                id: trackID,
                name: title,
                artists: member?.artistNames ?? "",
                album: "",
                coverURL: nil,
                duration: 0,
                source: songSource,
                fee: 0
            )
            track = Track(id: trackID, song: song, artists: artists, album: album)
        } else {
            track = Track(
                id: trackID,
                localTitle: title,
                artists: artists,
                album: album,
                duration: 0,
                watchIdentityKey: watchIdentityKey
            )
        }
        return WatchOfflineItem(
            track: track,
            provider: resolvedProvider,
            sourceName: sourceName,
            quality: AudioQuality.standard.rawValue,
            format: format,
            byteCount: byteCount,
            duration: 0,
            assetHash: nil,
            isPinned: false,
            fileName: fileName
        )
    }

    private func deleteFilesAndRecord(trackID: Int) throws {
        clearPendingArtwork(trackID: trackID)
        let db = try preparedDatabase()
        if let item = try db.item(trackID: trackID) {
            let audio = audioDirectory.appendingPathComponent(item.fileName)
            if FileManager.default.fileExists(atPath: audio.path) {
                try FileManager.default.removeItem(at: audio)
            }
            // The cover travels beside the audio; removing the record must
            // reclaim it too, or every delete leaks one artwork file.
            if let artwork = item.artworkFileName {
                let url = artworkDirectory.appendingPathComponent(artwork)
                if FileManager.default.fileExists(atPath: url.path) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
        replacedAssetHashes.removeValue(forKey: trackID)
        for name in previousFiles.removeValue(forKey: trackID) ?? [] {
            let url = audioDirectory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        let lyric = lyricsURL(trackID: trackID)
        if FileManager.default.fileExists(atPath: lyric.path) {
            try? FileManager.default.removeItem(at: lyric)
        }
        try db.remove(trackID: trackID)
    }

    private func preparedDatabase() throws -> WatchOfflineDatabase {
        if let database { return database }
        try makeDirectory(directory)
        let db = try WatchOfflineDatabase(url: directory.appendingPathComponent("watch-offline.sqlite"))
        database = db
        return db
    }

    private func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try protect(url)
    }

    private func protect(_ url: URL) throws {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
        #if os(iOS) || os(watchOS)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #endif
    }
}

// MARK: - Dedicated SQLite Table for Watch Offline Assets

private final class WatchOfflineDatabase {
    private var handle: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        guard sqlite3_open(url.path, &handle) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Cannot open watch offline index"
            sqlite3_close(handle)
            handle = nil
            throw OfflineAudioError.database(message)
        }
        sqlite3_busy_timeout(handle, 5_000)
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA synchronous=FULL")
        try execute("""
            CREATE TABLE IF NOT EXISTS watch_assets (
                track_id INTEGER PRIMARY KEY,
                provider TEXT NOT NULL,
                is_pinned INTEGER NOT NULL,
                last_played REAL,
                added_at REAL NOT NULL,
                byte_count INTEGER NOT NULL,
                payload BLOB NOT NULL
            )
            """)
        try execute("CREATE INDEX IF NOT EXISTS watch_assets_evict ON watch_assets(is_pinned, last_played, added_at)")
        // Ordered playlist membership. Audio and manifest can arrive in any
        // order, so this lives beside the asset index rather than inside it:
        // a playlist row may list tracks the watch does not hold yet.
        try execute("""
            CREATE TABLE IF NOT EXISTS watch_playlists (
                playlist_id INTEGER PRIMARY KEY,
                kind TEXT NOT NULL,
                name TEXT NOT NULL,
                version INTEGER NOT NULL,
                updated_at REAL NOT NULL,
                payload BLOB NOT NULL
            )
            """)
    }

    deinit {
        sqlite3_close(handle)
    }

    func save(_ item: WatchOfflineItem) throws {
        let data = try JSONEncoder().encode(item)
        try statement("""
            INSERT INTO watch_assets (track_id, provider, is_pinned, last_played, added_at, byte_count, payload)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(track_id) DO UPDATE SET
                provider=excluded.provider,
                is_pinned=excluded.is_pinned,
                last_played=excluded.last_played,
                added_at=excluded.added_at,
                byte_count=excluded.byte_count,
                payload=excluded.payload
            """) { stmt in
            guard sqlite3_bind_int64(stmt, 1, Int64(item.id)) == SQLITE_OK else { throw failure() }
            try bind(item.provider.rawValue, to: stmt, at: 2)
            guard sqlite3_bind_int(stmt, 3, item.isPinned ? 1 : 0) == SQLITE_OK else { throw failure() }
            if let lastPlayed = item.lastPlayedAt {
                guard sqlite3_bind_double(stmt, 4, lastPlayed.timeIntervalSince1970) == SQLITE_OK else { throw failure() }
            } else {
                guard sqlite3_bind_null(stmt, 4) == SQLITE_OK else { throw failure() }
            }
            guard sqlite3_bind_double(stmt, 5, item.addedAt.timeIntervalSince1970) == SQLITE_OK else { throw failure() }
            guard sqlite3_bind_int64(stmt, 6, item.byteCount) == SQLITE_OK else { throw failure() }
            let blobStatus = data.withUnsafeBytes {
                sqlite3_bind_blob(stmt, 7, $0.baseAddress, Int32($0.count), transient)
            }
            guard blobStatus == SQLITE_OK, sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
        }
    }

    func item(trackID: Int) throws -> WatchOfflineItem? {
        try statement("SELECT payload FROM watch_assets WHERE track_id=?") { stmt in
            guard sqlite3_bind_int64(stmt, 1, Int64(trackID)) == SQLITE_OK else { throw failure() }
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { return nil }
            guard step == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw failure() }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
            return try JSONDecoder().decode(WatchOfflineItem.self, from: data)
        }
    }

    func allItems() throws -> [WatchOfflineItem] {
        try statement("SELECT payload FROM watch_assets ORDER BY added_at DESC") { stmt in
            var rows: [WatchOfflineItem] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { return rows }
                guard step == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw failure() }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
                rows.append(try JSONDecoder().decode(WatchOfflineItem.self, from: data))
            }
        }
    }

    func savePlaylist(_ playlist: WatchPlaylistManifest) throws {
        let data = try JSONEncoder().encode(playlist)
        try statement("""
            INSERT INTO watch_playlists (playlist_id, kind, name, version, updated_at, payload)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(playlist_id) DO UPDATE SET
                kind=excluded.kind,
                name=excluded.name,
                version=excluded.version,
                updated_at=excluded.updated_at,
                payload=excluded.payload
            """) { stmt in
            guard sqlite3_bind_int64(stmt, 1, Int64(playlist.playlistID)) == SQLITE_OK else { throw failure() }
            try bind(playlist.kind.rawValue, to: stmt, at: 2)
            try bind(playlist.name, to: stmt, at: 3)
            guard sqlite3_bind_int64(stmt, 4, Int64(playlist.version)) == SQLITE_OK else { throw failure() }
            guard sqlite3_bind_double(stmt, 5, playlist.updatedAt.timeIntervalSince1970) == SQLITE_OK else { throw failure() }
            let blobStatus = data.withUnsafeBytes {
                sqlite3_bind_blob(stmt, 6, $0.baseAddress, Int32($0.count), transient)
            }
            guard blobStatus == SQLITE_OK, sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
        }
    }

    func playlist(id: Int) throws -> WatchPlaylistManifest? {
        try statement("SELECT payload FROM watch_playlists WHERE playlist_id=?") { stmt in
            guard sqlite3_bind_int64(stmt, 1, Int64(id)) == SQLITE_OK else { throw failure() }
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { return nil }
            guard step == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw failure() }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
            return try JSONDecoder().decode(WatchPlaylistManifest.self, from: data)
        }
    }

    func allPlaylists() throws -> [WatchPlaylistManifest] {
        try statement("SELECT payload FROM watch_playlists ORDER BY name ASC") { stmt in
            var rows: [WatchPlaylistManifest] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { return rows }
                guard step == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw failure() }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
                rows.append(try JSONDecoder().decode(WatchPlaylistManifest.self, from: data))
            }
        }
    }

    func removePlaylistRecord(playlistID: Int) throws {
        try statement("DELETE FROM watch_playlists WHERE playlist_id=?") { stmt in
            guard sqlite3_bind_int64(stmt, 1, Int64(playlistID)) == SQLITE_OK else { throw failure() }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
        }
    }

    func remove(trackID: Int) throws {
        try statement("DELETE FROM watch_assets WHERE track_id=?") { stmt in
            guard sqlite3_bind_int64(stmt, 1, Int64(trackID)) == SQLITE_OK else { throw failure() }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
        }
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    private func bind(_ text: String, to stmt: OpaquePointer, at index: Int32) throws {
        guard sqlite3_bind_text(stmt, index, text, -1, transient) == SQLITE_OK else { throw failure() }
    }

    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var pointer: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &pointer, nil) == SQLITE_OK, let pointer else { throw failure() }
        defer { sqlite3_finalize(pointer) }
        return try body(pointer)
    }

    private func failure() -> OfflineAudioError {
        .database(handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Watch offline index is closed")
    }
}
