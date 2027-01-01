import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Watch inventory transport")
struct WatchInventoryTransportTests {
    private let timestamp = Date(timeIntervalSinceReferenceDate: 700_000_000.125)

    private func inventory(count: Int) -> WatchOfflineInventorySummary {
        let tracks = (0..<count).map { id in
            WatchStoredTrackSummary(
                trackID: id,
                title: String(repeating: "曲目", count: 16),
                artist: "Artist \(id)",
                sourceName: "local",
                byteCount: 1_024,
                stableKey: "local:\(id)"
            )
        }
        let hashes = Dictionary(uniqueKeysWithValues: tracks.map {
            ($0.trackID, $0.trackID == 0 ? "" : String(repeating: "a", count: 64))
        })
        return WatchOfflineInventorySummary(
            storedHashes: hashes, usedBytes: Int64(count * 1_024), availableBytes: 123_456,
            updatedAt: timestamp, storedTracks: tracks
        )
    }

    @Test("Small and empty inventories use the existing envelope unchanged", arguments: [0, 3])
    func small(count: Int) throws {
        let summary = inventory(count: count)
        guard case .envelope(let data) = try WatchInventoryTransport.prepare(summary) else {
            Issue.record("Unexpected file")
            return
        }
        #expect(try WatchWireEnvelope.decode(data) == .offlineInventory(summary))
    }

    @Test("250 tracks exceeding the wire limit retain all hashes and a display prefix")
    func trimmedEnvelope() throws {
        let summary = inventory(count: 250)
        #expect(throws: WatchWireEnvelope.EnvelopeError.self) {
            try WatchWireEnvelope.offlineInventory(summary).encoded()
        }
        guard case .envelope(let data) = try WatchInventoryTransport.prepare(summary),
              case .offlineInventory(let received) = try WatchWireEnvelope.decode(data) else {
            Issue.record("Expected a compact inventory envelope")
            return
        }
        #expect(data.count <= 48_000)
        #expect(received.storedHashes == summary.storedHashes)
        #expect(received.usedBytes == summary.usedBytes)
        #expect(received.availableBytes == summary.availableBytes)
        #expect(received.updatedAt == summary.updatedAt)
        let rows = try #require(received.storedTracks)
        #expect((1..<250).contains(rows.count))
        #expect(rows == Array((summary.storedTracks ?? []).prefix(rows.count)))
    }

    @Test("A single oversized display row can be omitted without losing its unknown hash")
    func hashesOnly() throws {
        let summary = WatchOfflineInventorySummary(
            storedHashes: [11: ""], usedBytes: 99, availableBytes: nil, updatedAt: timestamp,
            storedTracks: [WatchStoredTrackSummary(
                trackID: 11, title: String(repeating: "a", count: 48_000),
                artist: "Artist", sourceName: "local", byteCount: 99
            )]
        )
        guard case .envelope(let data) = try WatchInventoryTransport.prepare(summary),
              case .offlineInventory(let received) = try WatchWireEnvelope.decode(data) else {
            Issue.record("Expected a hash-only envelope")
            return
        }
        #expect(received.storedHashes == summary.storedHashes)
        #expect(received.updatedAt == timestamp)
        #expect(received.storedTracks == nil)
    }

    @Test("1,000 tracks use a single full JSON file with a dedicated marker")
    func largeFile() throws {
        let summary = inventory(count: 1_000)
        guard case .file(let body) = try WatchInventoryTransport.prepare(summary) else {
            Issue.record("All hashes cannot fit in one envelope")
            return
        }
        #expect(body.count > WatchWireEnvelope.maxPayloadBytes)
        #expect(WatchInventoryTransport.isInventoryFile(WatchInventoryTransport.fileMetadata))
        #expect(!WatchInventoryTransport.isInventoryFile(nil))
        #expect(!WatchInventoryTransport.isInventoryFile([WatchOfflineTransferManifest.metadataKey: body]))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try body.write(to: url)
        #expect(try WatchInventoryTransport.decodeFile(at: url) == summary)
    }

    @Test("Inclusive inline budget and oversized hash-only snapshots", arguments: [48_000, 48_001, 60_000, 60_001])
    func byteBoundary(size: Int) throws {
        func makeSummary(padding: Int) -> WatchOfflineInventorySummary {
            WatchOfflineInventorySummary(
                storedHashes: [1: String(repeating: "a", count: padding)],
                usedBytes: 1, availableBytes: nil, updatedAt: timestamp
            )
        }
        let overhead = try WatchWireEnvelope.offlineInventory(makeSummary(padding: 0)).encoded().count
        let summary = makeSummary(padding: size - overhead)
        switch try WatchInventoryTransport.prepare(summary) {
        case .envelope(let data):
            #expect(size == 48_000)
            #expect(data.count == size)
            #expect(try WatchWireEnvelope.decode(data) == .offlineInventory(summary))
        case .file(let data):
            #expect(size > 48_000)
            #expect(try JSONDecoder().decode(WatchOfflineInventorySummary.self, from: data) == summary)
        }
    }

    @Test("Corrupt, inconsistent and oversized inventory files are rejected")
    func invalidFile() throws {
        // Reuse the same URL to verify that the decoder checks the live size.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let inconsistent = WatchOfflineInventorySummary(
            storedHashes: [:], usedBytes: 0, availableBytes: nil, storedTracks: inventory(count: 1).storedTracks
        )
        let body = try JSONEncoder().encode(inconsistent)
        for data in [Data(), Data(body.dropLast()), body] {
            try data.write(to: url)
            #expect(throws: (any Error).self) { try WatchInventoryTransport.decodeFile(at: url) }
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let size = WatchInventoryTransport.fileLimit + 1
        try handle.truncate(atOffset: UInt64(size))
        #expect(throws: WatchWireEnvelope.EnvelopeError.payloadTooLarge(size)) {
            try WatchInventoryTransport.decodeFile(at: url)
        }
    }
}
