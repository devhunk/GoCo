import Foundation

/// An inventory is authoritative only as a whole. Every route includes all
/// hashes, including the empty ones that identify files of unknown version.
public enum WatchInventoryTransport: Sendable {
    case envelope(Data)
    case file(Data)

    static let inlineLimit = 48_000
    static let fileLimit = 16 * 1_024 * 1_024
    private static let metadataKey = "watch_offline_inventory_file"
    private static let fileVersion = "v1"
    public static let fileMetadata = [metadataKey: fileVersion]

    public static func isInventoryFile(_ metadata: [String: Any]?) -> Bool {
        metadata?[metadataKey] as? String == fileVersion
    }

    public static func prepare(_ summary: WatchOfflineInventorySummary) throws -> Self {
        func inline(_ candidate: WatchOfflineInventorySummary) throws -> Data? {
            do {
                let data = try WatchWireEnvelope.offlineInventory(candidate).encoded()
                return data.count <= inlineLimit ? data : nil
            } catch WatchWireEnvelope.EnvelopeError.payloadTooLarge {
                return nil
            }
        }

        func snapshot(tracks: [WatchStoredTrackSummary]?) -> WatchOfflineInventorySummary {
            WatchOfflineInventorySummary(
                storedHashes: summary.storedHashes,
                usedBytes: summary.usedBytes,
                availableBytes: summary.availableBytes,
                updatedAt: summary.updatedAt,
                storedTracks: tracks
            )
        }

        if let data = try inline(summary) { return .envelope(data) }
        // Check the minimum once before trying display prefixes. If the
        // hashes alone exceed the budget, no amount of trimming can help.
        let minimum = snapshot(tracks: nil)
        if let compact = try inline(minimum) {
            if let tracks = summary.storedTracks {
                var count = tracks.count / 2
                while count > 0 {
                    if let data = try inline(snapshot(tracks: Array(tracks.prefix(count)))) {
                        return .envelope(data)
                    }
                    count /= 2
                }
            }
            return .envelope(compact)
        }

        var body = try JSONEncoder().encode(summary)
        if body.count > fileLimit { body = try JSONEncoder().encode(minimum) }
        guard body.count <= fileLimit else {
            throw WatchWireEnvelope.EnvelopeError.payloadTooLarge(body.count)
        }
        return .file(body)
    }

    /// Read the file while WatchConnectivity still owns the inbox URL.
    public static func decodeFile(at url: URL) throws -> WatchOfflineInventorySummary {
        // URL resource values can cache a previous file's size at the same path.
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.intValue, size > 0 else {
            throw WatchWireEnvelope.EnvelopeError.invalidPayload
        }
        guard size <= fileLimit else { throw WatchWireEnvelope.EnvelopeError.payloadTooLarge(size) }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count == size else { throw WatchWireEnvelope.EnvelopeError.invalidPayload }
        let summary = try JSONDecoder().decode(WatchOfflineInventorySummary.self, from: data)
        guard summary.usedBytes >= 0,
              summary.storedTracks?.allSatisfy({ summary.storedHashes[$0.trackID] != nil }) != false else {
            throw WatchWireEnvelope.EnvelopeError.invalidPayload
        }
        return summary
    }
}
