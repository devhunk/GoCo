import Foundation

/// One imported local file as the iPhone library remembers it. Paths are
/// stored as file names so the sandbox can move between installs.
public struct LocalTrackRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: Int { track.id }
    public let track: Track
    public let contentHash: String
    public let format: OfflineAudioFormat
    public let byteCount: Int64
    public let duration: TimeInterval
    /// File name inside `LocalLibrary/audio/`, never an absolute sandbox path.
    public let audioFileName: String
    /// File name inside `LocalLibrary/artwork/`.
    public let artworkFileName: String?
    public let addedAt: Date
    /// Preserved original content hash after in-place tag edits so the watch
    /// identity stays stable even as `contentHash` (`assetHash`) advances.
    public let logicalIdentityHash: String?

    public init(
        track: Track,
        contentHash: String,
        format: OfflineAudioFormat,
        byteCount: Int64,
        duration: TimeInterval,
        audioFileName: String,
        artworkFileName: String?,
        addedAt: Date = Date(),
        logicalIdentityHash: String? = nil
    ) {
        self.track = track
        self.contentHash = contentHash
        self.format = format
        self.byteCount = byteCount
        self.duration = duration
        self.audioFileName = audioFileName
        self.artworkFileName = artworkFileName
        self.addedAt = addedAt
        self.logicalIdentityHash = logicalIdentityHash
    }

    public func audioURL(in libraryDirectory: URL) -> URL {
        libraryDirectory.appendingPathComponent("audio", isDirectory: true).appendingPathComponent(audioFileName)
    }

    public func artworkURL(in libraryDirectory: URL) -> URL? {
        artworkFileName.map {
            libraryDirectory.appendingPathComponent("artwork", isDirectory: true).appendingPathComponent($0)
        }
    }

    /// Stable logical identity for watch/playlist references. For files that
    /// have never been edited in place this matches `contentHash`.
    public var identityHash: String { logicalIdentityHash ?? contentHash }

    /// The file version the watch must confirm. Identical bytes keep the same
    /// hash; re-tagging a file changes it and asks the watch to overwrite.
    public var assetHash: String { contentHash }
}

/// JSON index of the files GoCo imported itself, under
/// `Application Support/<namespace>/LocalLibrary/`. It never reads the
/// platform accounts, downloads or playlists of another product.
public actor LocalTrackLibrary {
    public static let shared = LocalTrackLibrary()

    public nonisolated let directory: URL
    private let indexURL: URL
    private var records: [Int: LocalTrackRecord]?
    private var ordering: [Int] = []

    public init(directory: URL = GoCoPaths.applicationSupport.appendingPathComponent("LocalLibrary", isDirectory: true)) {
        self.directory = directory
        self.indexURL = directory.appendingPathComponent("library.json")
    }

    public struct Snapshot: Codable, Sendable {
        public var tracks: [Int]
        public var records: [LocalTrackRecord]
    }

    public func all() -> [LocalTrackRecord] {
        loadIfNeeded()
        return ordering.compactMap { records?[$0] }
    }

    public func record(for trackID: Int) -> LocalTrackRecord? {
        loadIfNeeded()
        return records?[trackID]
    }

    public func record(forContentHash hash: String) -> LocalTrackRecord? {
        loadIfNeeded()
        return ordering.compactMap { records?[$0] }.first { $0.contentHash == hash }
    }

    /// Adds or replaces the record for a freshly imported file.
    @discardableResult
    public func recordImport(_ imported: LocalAudioImporter.Imported, format: OfflineAudioFormat) -> LocalTrackRecord {
        loadIfNeeded()
        let record = LocalTrackRecord(
            track: imported.track,
            contentHash: imported.contentHash,
            format: format,
            byteCount: imported.byteCount,
            duration: imported.duration,
            audioFileName: imported.fileURL.lastPathComponent,
            artworkFileName: imported.artworkURL?.lastPathComponent
        )
        if records?[record.id] == nil {
            ordering.insert(record.id, at: 0)
        }
        records?[record.id] = record
        persist()
        return record
    }

    /// Updates a track's metadata, content hash and optional artwork after an
    /// in-place tag edit while preserving `id`, `identityHash` and
    /// `watchIdentityKey`.
    @discardableResult
    public func updateAfterTagEdit(
        trackID: Int,
        newContentHash: String,
        byteCount: Int64,
        duration: TimeInterval,
        title: String,
        artist: String,
        albumTitle: String?,
        artworkData: Data?,
        replaceArtwork: Bool
    ) -> LocalTrackRecord? {
        loadIfNeeded()
        guard let existing = records?[trackID] else { return nil }

        let identity = existing.identityHash
        let watchIdentityKey = "local:\(identity)"
        let resolvedDuration = duration > 0 ? duration : existing.duration

        let resolvedArtworkFileName: String?
        let resolvedArtworkURL: URL?
        if replaceArtwork {
            let writtenURL = LocalAudioImporter.writeArtwork(artworkData, trackID: existing.id, directory: directory)
            resolvedArtworkFileName = writtenURL?.lastPathComponent
            resolvedArtworkURL = writtenURL
            if let oldFileName = existing.artworkFileName, oldFileName != resolvedArtworkFileName {
                let oldURL = directory
                    .appendingPathComponent("artwork", isDirectory: true)
                    .appendingPathComponent(oldFileName)
                try? FileManager.default.removeItem(at: oldURL)
            }
        } else {
            resolvedArtworkFileName = existing.artworkFileName
            resolvedArtworkURL = existing.artworkURL(in: directory)
        }

        let updatedTrack = Track.local(
            id: existing.id,
            title: title,
            artist: artist,
            albumTitle: albumTitle,
            duration: resolvedDuration,
            artworkURL: resolvedArtworkURL,
            watchIdentityKey: watchIdentityKey
        )
        let updated = LocalTrackRecord(
            track: updatedTrack,
            contentHash: newContentHash,
            format: existing.format,
            byteCount: byteCount,
            duration: resolvedDuration,
            audioFileName: existing.audioFileName,
            artworkFileName: resolvedArtworkFileName,
            addedAt: existing.addedAt,
            logicalIdentityHash: identity
        )
        records?[existing.id] = updated
        persist()
        return updated
    }

    /// Removes an imported track and its audio and artwork. Never touches
    /// files the importer did not create.
    public func remove(trackID: Int) throws {
        loadIfNeeded()
        guard let record = records?.removeValue(forKey: trackID) else { return }
        ordering.removeAll { $0 == trackID }
        persist()
        try? FileManager.default.removeItem(at: record.audioURL(in: directory))
        if let artwork = record.artworkURL(in: directory) {
            try? FileManager.default.removeItem(at: artwork)
        }
    }

    // MARK: Persistence

    private func loadIfNeeded() {
        guard records == nil else { return }
        switch Self.readSnapshot(at: indexURL) {
        case .missing:
            records = [:]
            ordering = []
        case .unreadable:
            // Keep the damaged index beside the library for recovery instead
            // of letting the next import silently overwrite it. The list
            // starts empty, but new imports persist normally.
            Self.quarantineUnreadableIndex(at: indexURL, in: directory)
            records = [:]
            ordering = []
        case .loaded(let snapshot):
            var map: [Int: LocalTrackRecord] = [:]
            var order: [Int] = []
            for record in snapshot.records where map[record.id] == nil {
                map[record.id] = record
                order.append(record.id)
            }
            records = map
            ordering = order
        }
    }

    private func persist() {
        guard let records else { return }
        let snapshot = Snapshot(tracks: ordering, records: ordering.compactMap { records[$0] })
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try LocalAudioImporter.excludeFromBackup(directory)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(snapshot)
            try data.write(to: indexURL, options: .atomic)
            try LocalAudioImporter.excludeFromBackup(indexURL)
        } catch {
            // The audio itself is still on disk; the next import rewrites the index.
        }
    }

    /// Distinguishes "no library yet" from "a library that cannot be read".
    /// Only the first may be overwritten with a fresh index.
    nonisolated private enum SnapshotRead {
        case missing
        case loaded(Snapshot)
        case unreadable
    }

    nonisolated private static func readSnapshot(at url: URL) -> SnapshotRead {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(Snapshot.self, from: data) else {
            return .unreadable
        }
        return .loaded(snapshot)
    }

    /// Moves a damaged index aside so nothing writes over it silently and a
    /// user can still recover the list of files it named.
    nonisolated private static func quarantineUnreadableIndex(at url: URL, in directory: URL) {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let quarantined = directory.appendingPathComponent("library-unreadable-\(stamp).json")
        try? FileManager.default.moveItem(at: url, to: quarantined)
    }
}
