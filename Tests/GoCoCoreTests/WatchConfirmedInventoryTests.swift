import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite("Watch confirmed inventory")
struct WatchConfirmedInventoryTests {
    private func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSinceReferenceDate: seconds)
    }

    private func inventory(_ hashes: [Int: String], at time: TimeInterval) -> WatchOfflineInventorySummary {
        WatchOfflineInventorySummary(storedHashes: hashes, usedBytes: 0, availableBytes: nil, updatedAt: date(time))
    }

    private func receipt(_ id: Int, _ hash: String?, at time: TimeInterval) -> WatchOfflineReceipt {
        WatchOfflineReceipt(trackID: id, sourceName: "local", assetHash: hash, status: .stored, storedAt: date(time))
    }

    private func task(_ id: Int, _ hash: String?, queuedAt: TimeInterval = 10) -> WatchPendingTransfer {
        let track = Track(
            id: id, localTitle: "Track", artists: [], album: AlbumRef(id: 1, name: "Album", picUrl: nil),
            duration: 180, watchIdentityKey: id < 0 ? "local:\(id)" : "netease:song:\(id)"
        )
        return WatchPendingTransfer(track: track, assetHash: hash, encoding: "aac256", queuedAt: date(queuedAt))
    }

    @Test("A newer complete snapshot replaces membership and older or duplicate snapshots cannot roll it back")
    func completeSnapshots() {
        var state = WatchConfirmedInventory()
        let old = inventory([1: "old", 2: "deleted"], at: 10)
        _ = state.applyInventory(old)
        let replaced = state.applyInventory(inventory([1: "new", 3: ""], at: 20))
        let stale = state.applyInventory(old)
        let duplicate = state.applyInventory(inventory([:], at: 20))

        #expect(replaced)
        #expect(!stale)
        #expect(!duplicate)
        #expect(state.inventoryDate == date(20))
        #expect(state.hashes == [1: "new", 3: ""])
        #expect(state.dates == [1: date(20), 3: date(20)])
    }

    @Test("A delayed checkpoint can update resume IDs without restoring deleted tracks")
    func checkpointAfterDeletion() {
        var state = WatchConfirmedInventory()
        _ = state.applyInventory(inventory([1: "stored"], at: 10))
        _ = state.applyInventory(inventory([:], at: 30))
        let applied = state.applyCheckpoint(.init(storedTrackIDs: [1], checkpointTrackIDs: [1], updatedAt: date(20)))
        let stale = state.applyCheckpoint(.init(storedTrackIDs: [2], checkpointTrackIDs: [2], updatedAt: date(15)))

        #expect(applied)
        #expect(!stale)
        #expect(state.checkpointIDs == [1])
        #expect(state.inventoryDate == date(30))
        #expect(state.hashes.isEmpty)
        #expect(state.dates.isEmpty)
    }

    @Test("An out-of-order snapshot preserves newer receipts including membership with an unknown hash")
    func newerReceiptsSurviveSnapshot() {
        var state = WatchConfirmedInventory()
        _ = state.confirm(receipt(1, "new", at: 30))
        _ = state.confirm(receipt(2, nil, at: 40))
        _ = state.confirm(receipt(3, "deleted", at: 10))
        _ = state.applyInventory(inventory([1: "old", 4: "stored"], at: 20))

        let expected: [Int: String?] = [1: "new", 2: nil, 4: "stored"]
        #expect(state.hashes == expected)
        #expect(state.dates == [1: date(30), 2: date(40), 4: date(20)])
        #expect(state.inventoryDate == date(20))
    }

    @Test("Delayed receipts must be newer than both the full inventory and the last receipt for that ID")
    func receiptsAfterSnapshot() {
        var state = WatchConfirmedInventory()
        _ = state.applyInventory(inventory([:], at: 20))
        let stale = state.confirm(receipt(1, "deleted", at: 10))
        let concurrent = state.confirm(receipt(1, "deleted", at: 20))
        #expect(!stale)
        #expect(!concurrent)
        #expect(state.hashes.isEmpty)

        let accepted = state.confirm(receipt(1, "new", at: 40))
        let superseded = state.confirm(receipt(1, "old", at: 30))
        let failed = state.confirm(.init(
            trackID: 1, sourceName: "local", assetHash: "failed", status: .failed, storedAt: date(50)
        ))
        #expect(accepted)
        #expect(!superseded)
        #expect(!failed)
        #expect(state.hashes == [1: "new"])
        #expect(state.dates == [1: date(40)])
    }

    @Test("Inventory settles only matching versions across queued, failed, in-flight and handed-off requests")
    func independentVersions() {
        let queued = task(1, "new")
        let failed = task(2, "new")
        var queue = WatchTransferTaskSnapshot(tasks: [queued, task(3, "new")], failures: [failed, task(4, "new")])
        var inFlight = [1: task(1, "old"), 3: task(3, "old")]
        var awaiting = WatchAwaitingReceiptTracker()
        for id in [2, 4] {
            awaiting.recordHandover(trackID: id, assetHash: "old", task: task(id, "old"), handedOffAt: date(15))
        }
        let snapshot = inventory([1: "old", 2: "old", 3: "new", 4: "new"], at: 20)
        let confirmed = queue.reconcileInventory(snapshot, dates: [:], inFlight: &inFlight, awaiting: &awaiting)

        #expect(confirmed == [3, 4])
        #expect(queue.tasks == [queued])
        #expect(queue.failures == [failed])
        #expect(inFlight == [3: task(3, "old")])
        #expect(awaiting.trackIDs == [4])
    }

    @Test("Matching hashes cannot override newer receipts or confirm a simultaneous handover")
    func staleVersionEvidence() {
        let requests = [task(1, "a"), task(2, "b"), task(3, "c")]
        var queue = WatchTransferTaskSnapshot(tasks: requests)
        var inFlight = [1: requests[0]]
        var awaiting = WatchAwaitingReceiptTracker()
        awaiting.recordHandover(trackID: 2, assetHash: "b", task: requests[1], handedOffAt: date(15))
        awaiting.recordHandover(trackID: 3, assetHash: "c", task: requests[2], handedOffAt: date(20))
        let snapshot = inventory([1: "a", 2: "b", 3: "c"], at: 20)
        let confirmed = queue.reconcileInventory(
            snapshot, dates: [1: date(30), 2: date(30), 3: date(20)], inFlight: &inFlight, awaiting: &awaiting
        )

        #expect(confirmed.isEmpty)
        #expect(queue.tasks == requests)
        #expect(inFlight == [1: requests[0]])
        #expect(awaiting.trackIDs == [2, 3])
    }

    @Test("Inventory cannot finish a platform request before its version is known")
    func unversionedRequests() {
        let retained = [
            task(-1, nil), task(2, nil, queuedAt: 30), task(3, nil), task(4, nil), task(5, nil), task(6, "known")
        ]
        let replacement = task(7, nil)
        var queue = WatchTransferTaskSnapshot(tasks: retained + [replacement])
        var inFlight = [3: task(3, "old")]
        var awaiting = WatchAwaitingReceiptTracker()
        awaiting.recordHandover(trackID: 4, assetHash: "old", task: task(4, "old"), handedOffAt: date(15))
        let snapshot = inventory([-1: "local", 2: "old", 3: "old", 4: "old", 5: "", 6: "", 7: "stored"], at: 20)
        let confirmed = queue.reconcileInventory(snapshot, dates: [:], inFlight: &inFlight, awaiting: &awaiting)

        #expect(confirmed.isEmpty)
        #expect(queue.tasks == retained + [replacement])
        #expect(inFlight.isEmpty)
        #expect(awaiting.trackIDs.isEmpty)
    }

    @Test("A malformed manifest still returns a failure for the exact version and lets the user retry")
    func unreadableManifestCanBeRetried() throws {
        let request = task(-9, "aac256-expected")
        let manifest = WatchOfflineTransferManifest(track: request.track, sourceName: "local",
                                                    assetHash: request.assetHash, format: .mp3,
                                                    byteCount: 1234, duration: 180)
        let data = try JSONEncoder().encode(manifest)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["format"] = "unknown-to-receiver"
        let metadata = [WatchOfflineTransferManifest.metadataKey: try JSONSerialization.data(withJSONObject: json)]
        #expect(WatchOfflineTransferManifest.fromTransferMetadata(metadata) == nil)
        let failure = try #require(WatchOfflineTransferManifest.failureReceipt(from: metadata, reason: "无法读取"))
        #expect(failure.trackID == request.trackID)
        #expect(failure.assetHash == request.assetHash)
        #expect(failure.failureKind == .unreadable)
        var queue = WatchTransferTaskSnapshot(tasks: [request])
        var awaiting = WatchAwaitingReceiptTracker()
        var inFlight = [request.trackID: request]
        let handedOff = queue.finishHandover(trackID: request.trackID, hash: request.assetHash,
                                              errorMessage: nil, inFlight: &inFlight, awaiting: &awaiting)
        #expect(handedOff)
        let accepted = queue.settle(failure, lastSent: request.assetHash, inFlight: &inFlight, awaiting: &awaiting)
        #expect(accepted)
        #expect(awaiting.trackIDs.isEmpty)
        #expect(queue.failures.first?.failureReason == .watchFailed)
        queue.requeueFailures()
        #expect(queue.tasks == [request])
        #expect(queue.failures.isEmpty)
    }

    @Test("A prior encoding cannot settle a replacement after the previous handover")
    func pendingPlatformReplacement() {
        let old = task(7, "a128-old")
        let replacement = task(7, nil)
        var queue = WatchTransferTaskSnapshot(tasks: [replacement])
        var inFlight = [7: old]
        var awaiting = WatchAwaitingReceiptTracker()
        let accepted = queue.finishHandover(trackID: 7, hash: old.assetHash, errorMessage: nil,
                                             inFlight: &inFlight, awaiting: &awaiting)
        #expect(!accepted)
        let settled = queue.reconcileInventory(inventory([7: "a128-old"], at: 30), dates: [:],
                                                inFlight: &inFlight, awaiting: &awaiting)
        #expect(settled.isEmpty)
        #expect(queue.tasks == [replacement])
    }
}
