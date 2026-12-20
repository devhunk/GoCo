import AVFoundation
import CryptoKit
import Foundation
import os

// MARK: - Local files as tracks

/// The provider identity of a song read from the user's own files. It lives in
/// the same integer ID space as the platforms, so queues, the watch index and
/// the offline stores keep working unchanged; only `Track.provider` and the
/// source string in offline descriptors need to name it.
public enum LocalTrackSource {
    /// The source string offline descriptors carry for local files.
    public static let sourceName = "local"
    /// Account scope for a local file inside `WatchOfflineStore`.
    public static let watchScope = "watch:local"
}

public extension Track {
    /// A track built from a file the user owns: no platform song, so no
    /// account, source search or network lyric request is needed to play it.
    static func local(
        id: Int,
        title: String,
        artist: String,
        albumTitle: String? = nil,
        duration: TimeInterval,
        artworkURL: URL? = nil,
        watchIdentityKey: String? = nil
    ) -> Track {
        let artists = artist.isEmpty
            ? [ArtistRef(id: 0, name: "未知歌手")]
            : [ArtistRef(id: 0, name: artist)]
        let album = AlbumRef(id: 0, name: albumTitle ?? "本地文件", picUrl: artworkURL?.absoluteString)
        return Track(id: id, localTitle: title, artists: artists, album: album, duration: duration, watchIdentityKey: watchIdentityKey)
    }

    /// The content-derived identity for imported audio, as a negative Int like
    /// the non-NetEase platforms use. The same bytes always produce the same
    /// ID, so re-importing a file dedupes to one track while a tagged copy
    /// with different bytes becomes a new one.
    ///
    /// The ID is masked to 31 bits on EVERY architecture: the watch's `Int`
    /// is 32 bits (`arm64_32`), and its manifest decode compares against
    /// `Track.id`, so a wider phone-side value would make every transfer
    /// arrive as an undecodable manifest.
    static func identifier(forContentHash hash: String) -> Int {
        var number: UInt64 = 0
        var count = 0
        var index = hash.startIndex
        while count < 14, index < hash.endIndex {
            let next = hash.index(index, offsetBy: 2)
            guard let byte = UInt64(hash[index..<next], radix: 16) else { return -1 }
            number = (number << 8) | byte
            count += 1
            index = next
        }
        let value = Int(number & 0x7FFF_FFFF)
        return value == 0 ? -1 : -value
    }
}

// MARK: - Streaming import

/// Default metadata reader backed by `AVURLAsset`.
public struct AVAssetLocalAudioMetadataReader: LocalAudioMetadataReader {
    public init() {}

    public func readMetadata(from url: URL, fallbackTitle: String) async -> LocalAudioImporter.FileMetadata {
        let asset = AVURLAsset(url: url)
        var title = fallbackTitle
        var artist = ""
        var album: String?
        var artworkData: Data?
        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle: title = (try? await item.load(.stringValue)) ?? title
                case .commonKeyArtist: artist = (try? await item.load(.stringValue)) ?? artist
                case .commonKeyAlbumName: album = try? await item.load(.stringValue)
                case .commonKeyArtwork:
                    artworkData = (try? await item.load(.dataValue)) ?? artworkData
                default: break
                }
            }
        }
        let seconds = (try? await asset.load(.duration)).map(\.seconds) ?? 0
        return LocalAudioImporter.FileMetadata(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallbackTitle : title,
            artist: artist,
            album: album,
            duration: seconds.isFinite && seconds > 0 ? seconds : 0,
            artwork: artworkData
        )
    }
}

/// Pluggable metadata reader used by `LocalAudioImporter` so platform targets
/// can register a richer tag reader without adding C++ dependencies to
/// `GoCoMusicKit`.
public protocol LocalAudioMetadataReader: Sendable {
    func readMetadata(from url: URL, fallbackTitle: String) async -> LocalAudioImporter.FileMetadata
}

/// Imports a file the user picked into GoCo's own library: streaming SHA-256,
/// metadata read from the container, and the audio copied into Application
/// Support under a content-addressed name. Every step reads at most one chunk.
public struct LocalAudioImporter: Sendable {
    public struct Imported: Sendable, Equatable {
        public let track: Track
        public let contentHash: String
        public let fileURL: URL
        public let byteCount: Int64
        public let duration: TimeInterval
        public let artworkURL: URL?

        public init(
            track: Track,
            contentHash: String,
            fileURL: URL,
            byteCount: Int64,
            duration: TimeInterval,
            artworkURL: URL?
        ) {
            self.track = track
            self.contentHash = contentHash
            self.fileURL = fileURL
            self.byteCount = byteCount
            self.duration = duration
            self.artworkURL = artworkURL
        }
    }

    public enum Failure: Error, Sendable, Equatable {
        case unsupportedFormat(String)
        case unreadable
        case emptyFile
        case copyFailed
    }

    /// 256KB chunks keep peak memory flat for multi-hundred-MB FLAC files.
    public static let chunkBytes = 256 * 1024

    private static let defaultMetadataReaderLock = OSAllocatedUnfairLock<any LocalAudioMetadataReader>(
        initialState: AVAssetLocalAudioMetadataReader()
    )

    public static func setDefaultMetadataReader(_ reader: any LocalAudioMetadataReader) {
        defaultMetadataReaderLock.withLock { $0 = reader }
    }

    public static func defaultMetadataReader() -> any LocalAudioMetadataReader {
        defaultMetadataReaderLock.withLock { $0 }
    }

    public nonisolated let libraryDirectory: URL
    private let metadataReader: (any LocalAudioMetadataReader)?

    public init(
        libraryDirectory: URL = GoCoPaths.applicationSupport.appendingPathComponent("LocalLibrary", isDirectory: true),
        metadataReader: (any LocalAudioMetadataReader)? = nil
    ) {
        self.libraryDirectory = libraryDirectory
        self.metadataReader = metadataReader
    }

    public static func format(for url: URL) -> OfflineAudioFormat? {
        OfflineAudioFormat(rawValue: url.pathExtension.lowercased())
    }

    /// Streams the file through SHA-256 without loading it whole.
    public static func streamedContentHash(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var bytes = 0
        while let chunk = try handle.read(upToCount: chunkBytes), !chunk.isEmpty {
            hasher.update(data: chunk)
            bytes += chunk.count
        }
        guard bytes > 0 else { throw Failure.emptyFile }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Imports one file. Unreadable or undecodable files fail with a reason
    /// the UI shows per file; callers import the rest of the selection.
    public func importFile(at sourceURL: URL) async throws -> Imported {
        guard let format = Self.format(for: sourceURL) else {
            throw Failure.unsupportedFormat(sourceURL.pathExtension.isEmpty ? "未知格式" : sourceURL.pathExtension.uppercased())
        }
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let hash: String
        do {
            hash = try Self.streamedContentHash(of: sourceURL)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.unreadable
        }
        let trackID = Track.identifier(forContentHash: hash)
        let fileSize = try sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) ?? 0
        let reader = metadataReader ?? Self.defaultMetadataReader()
        let metadata = await reader.readMetadata(from: sourceURL, fallbackTitle: sourceURL.deletingPathExtension().lastPathComponent)
        let destination = audioURL(trackID: trackID, format: format)
        try copyIntoLibrary(sourceURL, to: destination)

        let duration = metadata.duration > 0 ? metadata.duration : 1
        let artworkURL = Self.writeArtwork(metadata.artwork, trackID: trackID, directory: libraryDirectory)
        let track = Track.local(
            id: trackID,
            title: metadata.title,
            artist: metadata.artist,
            albumTitle: metadata.album,
            duration: duration,
            artworkURL: artworkURL,
            watchIdentityKey: "local:\(hash)"
        )
        return Imported(
            track: track,
            contentHash: hash,
            fileURL: destination,
            byteCount: fileSize,
            duration: duration,
            artworkURL: artworkURL
        )
    }

    public func audioURL(trackID: Int, format: OfflineAudioFormat) -> URL {
        libraryDirectory
            .appendingPathComponent("audio", isDirectory: true)
            .appendingPathComponent("\(trackID).\(format.rawValue)")
    }

    private func copyIntoLibrary(_ source: URL, to destination: URL) throws {
        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.excludeFromBackup(directory)
        // Same bytes are stored once; re-importing is a no-op copy.
        guard !FileManager.default.fileExists(atPath: destination.path) else { return }
        let staging = directory.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString)")
        do {
            try FileManager.default.copyItem(at: source, to: staging)
            try FileManager.default.moveItem(at: staging, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw Failure.copyFailed
        }
        try Self.excludeFromBackup(destination)
    }

    static func excludeFromBackup(_ url: URL) throws {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
    }

    // MARK: Metadata

    public struct FileMetadata: Sendable {
        public var title: String
        public var artist: String
        public var album: String?
        public var duration: TimeInterval
        public var artwork: Data?

        public init(
            title: String,
            artist: String,
            album: String? = nil,
            duration: TimeInterval,
            artwork: Data? = nil
        ) {
            self.title = title
            self.artist = artist
            self.album = album
            self.duration = duration
            self.artwork = artwork
        }
    }

    public static func readMetadata(from url: URL, fallbackTitle: String) async -> FileMetadata {
        await defaultMetadataReader().readMetadata(from: url, fallbackTitle: fallbackTitle)
    }

    /// Returns the artwork file for a track when the embedded data is a
    /// JPEG or PNG; other encodings are left for the player to ignore.
    static func writeArtwork(_ data: Data?, trackID: Int, directory: URL) -> URL? {
        guard let data, !data.isEmpty else { return nil }
        let ext: String
        if data.starts(with: [0xFF, 0xD8, 0xFF]) {
            ext = "jpg"
        } else if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            ext = "png"
        } else {
            return nil
        }
        let artworkDirectory = directory.appendingPathComponent("artwork", isDirectory: true)
        let target = artworkDirectory.appendingPathComponent("\(trackID).\(ext)")
        do {
            try FileManager.default.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
            try excludeFromBackup(artworkDirectory)
            try data.write(to: target, options: .atomic)
            try excludeFromBackup(target)
            return target
        } catch {
            return nil
        }
    }
}
