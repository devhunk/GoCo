import Foundation

/// The descriptor that travels with a 300×300 JPEG on its own `transferFile`.
///
/// `WCSession.transferFile` carries one file, so a cover cannot ride inside
/// the audio transfer. The sidecar names the track and the audio version it
/// belongs to; the watch keeps the JPEG only if that track was stored at that
/// version (or is stored later), and never treats a JPEG alone as readiness.
public struct WatchOfflineArtworkSidecar: Codable, Equatable, Sendable {
    public static let metadataKey = "watch_offline_artwork"

    public let trackID: Int
    /// `local`, a provider name, or `custom` — the same value the audio
    /// manifest carries.
    public let sourceName: String
    /// The audio version (`assetHash`) this cover was made for; a cover for
    /// an older version is ignored by the watch.
    public let trackAssetHash: String?
    /// The name the watch files the JPEG under.
    public let fileName: String
    public let byteCount: Int64
    public let sentAt: Date

    public init(
        trackID: Int,
        sourceName: String,
        trackAssetHash: String?,
        fileName: String,
        byteCount: Int64,
        sentAt: Date = Date()
    ) {
        self.trackID = trackID
        self.sourceName = sourceName
        self.trackAssetHash = trackAssetHash
        self.fileName = fileName
        self.byteCount = byteCount
        self.sentAt = sentAt
    }

    public func toTransferMetadata() throws -> [String: Any] {
        let data = try JSONEncoder().encode(self)
        return [Self.metadataKey: data]
    }

    public static func fromTransferMetadata(_ metadata: [String: Any]?) -> WatchOfflineArtworkSidecar? {
        guard let data = metadata?[metadataKey] as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
