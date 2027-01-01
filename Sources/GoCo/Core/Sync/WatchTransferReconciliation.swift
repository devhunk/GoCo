import Foundation
import GoCoMusicKit

/// Only receipts and complete inventories establish membership. A checkpoint
/// may arrive in the same application context, with an older copy of the IDs.
struct WatchConfirmedInventory {
    var hashes: [Int: String?] = [:]
    var dates: [Int: Date] = [:]
    var inventoryDate: Date = .distantPast
    var checkpointDate: Date = .distantPast
    var checkpointIDs: Set<Int> = []

    mutating func applyCheckpoint(_ state: WatchWireEnvelope.WatchOfflineTransferState) -> Bool {
        guard state.updatedAt > checkpointDate else { return false }
        checkpointDate = state.updatedAt
        checkpointIDs = state.checkpointTrackIDs
        return true
    }

    mutating func confirm(_ receipt: WatchOfflineReceipt) -> Bool {
        let id = receipt.trackID
        guard receipt.status == .stored, receipt.storedAt > inventoryDate,
              receipt.storedAt > (dates[id] ?? .distantPast) else { return false }
        // The outer optional represents membership, the inner one an unknown version.
        hashes.updateValue(receipt.assetHash, forKey: id)
        dates[id] = receipt.storedAt
        return true
    }

    /// Overlay newer individual receipts on a full snapshot. Absence from a
    /// newer snapshot is a deletion, including after a restart.
    mutating func applyInventory(_ snapshot: WatchOfflineInventorySummary) -> Bool {
        guard snapshot.updatedAt > inventoryDate else { return false }
        inventoryDate = snapshot.updatedAt
        var next: [Int: String?] = snapshot.storedHashes.mapValues { $0 }
        var nextDates = snapshot.storedHashes.mapValues { _ in snapshot.updatedAt }
        for (id, date) in dates where date > snapshot.updatedAt {
            next[id] = hashes[id]
            nextDates[id] = date
        }
        hashes = next
        dates = nextDates
        return true
    }
}

/// A system transfer, the current queue entry and a pending receipt can all
/// refer to different versions of one track. Settle each one independently.
extension WatchTransferTaskSnapshot {
    func currentRequest(for id: Int) -> WatchPendingTransfer? {
        tasks.first { $0.trackID == id } ?? failures.first { $0.trackID == id }
    }

    /// The system can finish A after B is queued. Release only A's slot.
    /// A prior receipt may already have settled the entire request.
    mutating func finishHandover(trackID id: Int, hash: String?, errorMessage: String?,
                                 inFlight: inout [Int: WatchPendingTransfer],
                                 awaiting: inout WatchAwaitingReceiptTracker) -> Bool {
        let flight = inFlight[id]
        if let flight, flight.assetHash != hash { return false }
        inFlight[id] = nil
        let queued = tasks.first { $0.trackID == id }
        guard var request = queued ?? flight, request.assetHash == hash,
              !failures.contains(where: { $0.trackID == id }) else { return false }
        if let errorMessage {
            request.failureReason = .sendFailed
            request.failureDetail = errorMessage
            recordFailure(request)
        } else {
            awaiting.recordHandover(trackID: id, assetHash: hash, task: request)
        }
        return true
    }

    /// True when the receipt belongs to the current request. A failed import
    /// leaves any previously confirmed, playable version on the watch intact.
    mutating func settle(_ receipt: WatchOfflineReceipt, lastSent: String?,
                         inFlight: inout [Int: WatchPendingTransfer],
                         awaiting: inout WatchAwaitingReceiptTracker) -> Bool {
        let id = receipt.trackID
        let hash = receipt.assetHash
        let pending = currentRequest(for: id)
        let flight = inFlight[id]
        let handover = awaiting.entry(for: id)
        let request = pending ?? flight ?? handover?.task
        let expected = request?.assetHash ?? handover?.assetHash ?? lastSent
        if let flight, flight.assetHash == hash { inFlight[id] = nil }
        if awaiting.matchesReceipt(trackID: id, assetHash: hash) { awaiting.remove(trackID: id) }

        guard expected == nil || expected == hash else { return false }
        if let request, request.assetHash != hash { return false }
        switch receipt.status {
        case .stored:
            if pending != nil { remove(trackIDs: [id]) }
        case .failed:
            guard var failed = request else { return false }
            failed.failureReason = receipt.failureKind == .insufficientSpace ? .insufficientSpace : .watchFailed
            failed.failureDetail = receipt.failureReason
            if receipt.byteCount > 0 { failed.byteCount = receipt.byteCount }
            recordFailure(failed)
        }
        return true
    }

    /// Remove only requests actually confirmed by this inventory. In
    /// particular, the last *sent* version cannot stand in for a queued one.
    mutating func reconcileInventory(_ inventory: WatchOfflineInventorySummary,
                                     dates: [Int: Date], inFlight: inout [Int: WatchPendingTransfer],
                                     awaiting: inout WatchAwaitingReceiptTracker) -> Set<Int> {
        let time = inventory.updatedAt
        var confirmed: Set<Int> = []
        for request in tasks + failures {
            let id = request.trackID
            // A platform request has no version until preparation finishes.
            // Only then can the bridge compare it with the stored file.
            guard (dates[id] ?? .distantPast) <= time,
                  let hash = inventory.storedHashes[id], !hash.isEmpty,
                  request.assetHash == hash else { continue }
            if let entry = awaiting.entry(for: id), entry.assetHash == hash,
               time <= entry.handedOffAt { continue }
            confirmed.insert(id)
        }
        for (id, task) in inFlight where (dates[id] ?? .distantPast) <= time {
            if let hash = inventory.storedHashes[id], !hash.isEmpty, task.assetHash == hash {
                inFlight.removeValue(forKey: id)
            }
        }
        for id in awaiting.trackIDs where (dates[id] ?? .distantPast) <= time {
            guard let entry = awaiting.entry(for: id), time > entry.handedOffAt else { continue }
            if let hash = inventory.storedHashes[id],
               !awaiting.isConfirmedByInventory(trackID: id, storedHash: hash, inventoryUpdatedAt: time) { continue }
            awaiting.remove(trackID: id)
        }
        if !confirmed.isEmpty { remove(trackIDs: confirmed) }
        return confirmed
    }
}
