import Foundation

/// A playlist manifest that travels as a *file* instead of a wire payload.
///
/// Large playlists exceed the 60 KB `sendMessageData`/`transferUserInfo`
/// ceiling; a file transfer has no such limit, and the watch already moves
/// every received file out of Inbox synchronously before parsing it. The
/// metadata is a small descriptor; the body is the encoded manifest.
public struct WatchPlaylistFileEnvelope: Codable, Equatable, Sendable {
    public static let metadataKey = "watch_playlist_file"
    public static let fileExtension = "playlist.json"

    public let playlistID: Int
    public let version: Int
    public let sentAt: Date

    private enum CodingKeys: String, CodingKey {
        case playlistID, version, sentAt
    }

    public init(playlistID: Int, version: Int, sentAt: Date = Date()) {
        self.playlistID = playlistID
        self.version = version
        self.sentAt = sentAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try c.decode(Int64.self, forKey: .playlistID)
        playlistID = Int(exactly: rawID) ?? PlatformMusicAPI.watchPlaylistIdentifier(rawID)
        version = try c.decode(Int.self, forKey: .version)
        sentAt = try c.decode(Date.self, forKey: .sentAt)
    }

    public init(manifest: WatchPlaylistManifest) {
        self.init(playlistID: manifest.playlistID, version: manifest.version, sentAt: Date())
    }

    public func toTransferMetadata() throws -> [String: Any] {
        [Self.metadataKey: try JSONEncoder().encode(self)]
    }

    public static func fromTransferMetadata(_ metadata: [String: Any]?) -> WatchPlaylistFileEnvelope? {
        guard let data = metadata?[metadataKey] as? Data else { return nil }
        return try? JSONDecoder().decode(WatchPlaylistFileEnvelope.self, from: data)
    }

    /// Writes the manifest where it is safe to hand the file to `WCSession`
    /// and returns the URL. The file is named after the playlist and version
    /// so two sends of the same version can never be confused.
    public func stage(_ manifest: WatchPlaylistManifest, in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(
            "playlist-\(manifest.playlistID)-v\(manifest.version)-\(UUID().uuidString).\(Self.fileExtension)")
        try JSONEncoder().encode(manifest).write(to: url, options: .atomic)
        return url
    }

    /// Decodes the body a watch received. The version and id in the envelope
    /// must match the body; a mismatch is a corrupt send, not a manifest.
    public static func readManifest(from fileURL: URL, matching envelope: WatchPlaylistFileEnvelope) -> WatchPlaylistManifest? {
        guard let data = try? Data(contentsOf: fileURL),
              let manifest = try? JSONDecoder().decode(WatchPlaylistManifest.self, from: data),
              manifest.playlistID == envelope.playlistID,
              manifest.version == envelope.version else { return nil }
        return manifest
    }
}
