import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

/// M4's persisted queue, readiness verdicts, capacity pre-check, large
/// manifest file channel, and the watch's cold-start sweep.
@Suite("Watch Transfer Queue, Readiness & Sweep")
struct WatchTransferQueueAndSweepTests {
    private func makeTrack(id: Int, name: String = "Track") -> Track {
        let json: [String: Any] = [
            "id": id,
            "name": name,
            "ar": [["id": 1, "name": "Artist"]],
            "al": ["id": 10, "name": "Album", "picUrl": "https://example.com/cover.jpg"],
            "dt": 180_000,
        ]
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! JSONDecoder().decode(Track.self, from: data)
    }

    private func makeTask(
        id: Int,
        priority: Int = WatchPendingTransfer.Priority.playlist,
        queuedAt: TimeInterval = 0,
        bytes: Int64? = nil,
        playlistID: Int? = nil,
        failureReason: WatchTrackReadinessReason? = nil
    ) -> WatchPendingTransfer {
        WatchPendingTransfer(
            track: makeTrack(id: id, name: "Song \(id)"),
            playlistID: playlistID,
            playlistName: playlistID.map { "Playlist \($0)" },
            assetHash: "aac256-hash-\(id)",
            encoding: "aac256",
            priority: priority,
            queuedAt: Date(timeIntervalSince1970: queuedAt),
            byteCount: bytes,
            failureReason: failureReason
        )
    }

    // MARK: - Snapshot

    @Test("Ordered runs highest priority first, oldest first inside a band")
    func ordering() {
        var snapshot = WatchTransferTaskSnapshot()
        snapshot.upsert(makeTask(id: 3, priority: WatchPendingTransfer.Priority.playlist, queuedAt: 30))
        snapshot.upsert(makeTask(id: 1, priority: WatchPendingTransfer.Priority.userRequest, queuedAt: 10))
        snapshot.upsert(makeTask(id: 2, priority: WatchPendingTransfer.Priority.background, queuedAt: 500))
        snapshot.upsert(makeTask(id: 4, priority: WatchPendingTransfer.Priority.playlist, queuedAt: 20))
        snapshot.upsert(makeTask(id: 5, priority: WatchPendingTransfer.Priority.pinnedPlaylist, queuedAt: 60))

        #expect(snapshot.ordered.map(\.trackID) == [1, 5, 4, 3, 2])
    }

    @Test("Upsert keeps one task per track and a failure joins the queue on retry at its own band")
    func upsertAndRequeue() {
        var snapshot = WatchTransferTaskSnapshot()
        snapshot.upsert(makeTask(id: 7, queuedAt: 5))
        snapshot.upsert(makeTask(id: 8, priority: WatchPendingTransfer.Priority.userRequest, queuedAt: 9))
        snapshot.recordFailure(makeTask(id: 8, priority: WatchPendingTransfer.Priority.userRequest,
                                        queuedAt: 9, failureReason: .sendFailed))
        snapshot.recordFailure(makeTask(id: 9, queuedAt: 1, failureReason: .insufficientSpace))

        // A failure for a queued track moves it out of `tasks`.
        #expect(snapshot.tasks.map(\.trackID) == [7])
        #expect(Set(snapshot.failures.map(\.trackID)) == [8, 9])
        #expect(snapshot.failures.first(where: { $0.trackID == 8 })?.priority
                == WatchPendingTransfer.Priority.userRequest)

        snapshot.requeueFailures(only: [9])
        #expect(snapshot.tasks.map(\.trackID).sorted() == [7, 9])
        #expect(snapshot.tasks.first(where: { $0.trackID == 9 })?.failureReason == nil)
        #expect(snapshot.failures.map(\.trackID) == [8])

        // Removing drops a queued and a failed task alike (the "already
        // stored" skip a fresh receipt triggers).
        snapshot.remove(trackIDs: [7, 8])
        #expect(snapshot.tasks.map(\.trackID) == [9])
        #expect(snapshot.failures.isEmpty)

        snapshot.removeAll()
        #expect(snapshot.tasks.isEmpty && snapshot.failures.isEmpty)
    }

    @Test("A snapshot round-trips through JSON, so a relaunch keeps the queue and its reasons")
    func snapshotRoundTrip() throws {
        var snapshot = WatchTransferTaskSnapshot()
        snapshot.upsert(makeTask(id: 11, priority: WatchPendingTransfer.Priority.pinnedPlaylist,
                                 queuedAt: 42, bytes: 900_000, playlistID: -2))
        snapshot.recordFailure(makeTask(id: 12, queuedAt: 3, bytes: 1_200_000,
                                        failureReason: .insufficientSpace))
        snapshot.failures[0].failureDetail = "需要 2 MB，剩余 800 KB"

        let decoded = try JSONDecoder().decode(
            WatchTransferTaskSnapshot.self,
            from: try JSONEncoder().encode(snapshot)
        )
        #expect(decoded.tasks.map(\.trackID) == [11])
        #expect(decoded.tasks.first?.byteCount == 900_000)
        #expect(decoded.tasks.first?.priority == WatchPendingTransfer.Priority.pinnedPlaylist)
        #expect(decoded.tasks.first?.playlistID == -2)
        #expect(decoded.failures.first?.failureReason == .insufficientSpace)
        #expect(decoded.failures.first?.failureDetail == "需要 2 MB，剩余 800 KB")
    }

    // MARK: - Readiness

    @Test("Every non-ready reason explains itself with an icon, and each names its next step")
    func reasonTexts() {
        for reason in WatchTrackReadinessReason.allCases where reason != .ready {
            #expect(reason.shortText?.isEmpty == false)
            #expect(!reason.symbolName.isEmpty)
        }
        #expect(WatchTrackReadinessReason.ready.shortText == nil)
        #expect(WatchTrackReadinessReason.ready.actionText == nil)
        // A transfer in flight has no action: waiting is the action.
        #expect(WatchTrackReadinessReason.transferring.actionText == nil)
        #expect(WatchTrackReadinessReason.awaitingConfirmation.actionText == nil)
        // Nothing on this device can be sent or retried for a missing file.
        #expect(WatchTrackReadinessReason.noLocalFile.actionText == nil)
        #expect(WatchTrackReadinessReason.insufficientSpace.actionText == "清理 Apple Watch")
        #expect(WatchTrackReadinessReason.notQueued.actionText == "重试")
        #expect(WatchTrackReadinessReason.watchUnavailable.actionText == "检查连接")
    }

    // MARK: - Capacity

    @Test("Capacity pre-check reserves a guard band and counts the bytes already queued")
    func capacity() {
        // 256 MB stays free: 272 MB free admits a 10 MB file and not a 20 MB one.
        #expect(WatchCapacityPrecheck.fits(10_000_000, in: 272_000_000))
        #expect(!WatchCapacityPrecheck.fits(20_000_000, in: 272_000_000))
        // Bytes this queue still waits on come out of the free space.
        #expect(!WatchCapacityPrecheck.fits(10_000_000, in: 272_000_000, queuedBytes: 8_000_000))
        #expect(WatchCapacityPrecheck.fits(8_000_000, in: 272_000_000, queuedBytes: 8_000_000))
        // No report from the watch: nothing blocks a transfer.
        #expect(WatchCapacityPrecheck.fits(10_000_000, in: nil))

        // Budget is 33 MB: 10 + 20 fits, the third entry (35 + 5) does not.
        let precheck = WatchCapacityPrecheck(
            availableBytes: 289_000_000,
            queuedBytes: 0,
            trackBytes: [(id: 2, bytes: 20_000_000), (id: 1, bytes: 10_000_000), (id: 3, bytes: 5_000_000)]
        )
        #expect(precheck.oversizedTrackIDs == [3])
        #expect(!precheck.fits)

        let noReport = WatchCapacityPrecheck(
            availableBytes: nil, queuedBytes: 0,
            trackBytes: [(id: 1, bytes: 1_000_000_000)]
        )
        #expect(noReport.fits)
    }

    // MARK: - Large Manifest File Channel

    @Test("A large playlist manifest stages, transfers and decodes whole, not just its wire-sized prefix")
    func playlistFileEnvelope() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-playlist-file-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Enough members to push the encoded manifest far past 60 KB.
        let members = (0..<1_200).map { index in
            WatchPlaylistMember(
                trackID: index,
                provider: nil,
                assetHash: "aac256-\(String(repeating: "a", count: 32))-\(index)",
                title: "很长的歌名 \(index) \(String(repeating: "长", count: 12))",
                artistNames: "歌手 \(index) \(String(repeating: "名", count: 8))",
                position: index
            )
        }
        let manifest = WatchPlaylistManifest(
            playlistID: -9,
            kind: .goCo,
            name: "长歌单",
            version: 4,
            members: members,
            isTruncated: false,
            updatedAt: Date()
        )
        #expect(try JSONEncoder().encode(manifest).count > WatchWireEnvelope.maxPayloadBytes)

        let envelope = WatchPlaylistFileEnvelope(manifest: manifest)
        let staged = try envelope.stage(manifest, in: root)
        defer { try? FileManager.default.removeItem(at: staged) }
        #expect(staged.lastPathComponent.hasPrefix("playlist--9-v4-"))

        // The descriptor survives the metadata channel it travels on.
        let metadata = try envelope.toTransferMetadata()
        #expect(WatchPlaylistFileEnvelope.fromTransferMetadata(metadata) == envelope)
        #expect(WatchPlaylistFileEnvelope.fromTransferMetadata(nil) == nil)

        let decoded = WatchPlaylistFileEnvelope.readManifest(from: staged, matching: envelope)
        #expect(decoded?.members.count == 1_200)
        #expect(decoded?.members.map(\.position) == Array(0..<1_200))

        // A descriptor naming another version or id must not accept this body.
        let wrongVersion = WatchPlaylistFileEnvelope(playlistID: -9, version: 5, sentAt: Date())
        #expect(WatchPlaylistFileEnvelope.readManifest(from: staged, matching: wrongVersion) == nil)
        let wrongID = WatchPlaylistFileEnvelope(playlistID: -10, version: 4, sentAt: Date())
        #expect(WatchPlaylistFileEnvelope.readManifest(from: staged, matching: wrongID) == nil)
    }

    @Test("Complete keeps the whole ordered list that the wire-sized prefix had to cut")
    func completeManifest() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-playlist-complete-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = GoCoPlaylistStore(directory: root)
        let created = await store.create(name: "完整")
        let ids = Array(1...400)
        let members = ids.map { trackID in
            GoCoPlaylistMember(trackID: trackID, provider: nil, assetHash: "aac256-\(trackID)",
                               title: String(repeating: "长标题", count: 30), artistNames: "A")
        }
        let updated = await store.addMembers(id: created.id, members)
        let playlist = try #require(updated)

        let complete = WatchPlaylistManifest.complete(playlist: playlist)
        #expect(complete.members.map(\.trackID) == ids)
        #expect(complete.members.map(\.position) == Array(0..<400))
        #expect(!complete.isTruncated)
        #expect(complete.version == playlist.version)

        // The wire-size probe cuts the same list to a truncated prefix; the
        // file channel above is what lets the tail travel at all.
        let wire = WatchPlaylistManifest(playlist: playlist)
        #expect(wire.members.count < complete.members.count)
        #expect(wire.isTruncated)
        #expect(wire.members.map(\.position) == Array(0..<wire.members.count))
    }

    // MARK: - Wire Contract

    @Test("The offline transfer state and cleanup request round-trip as envelopes")
    func newEnvelopeKinds() throws {
        let state = WatchWireEnvelope.WatchOfflineTransferState(
            storedTrackIDs: [1, 2, 3],
            checkpointTrackIDs: [3],
            pendingTrackIDs: [4],
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        let stateEnvelope = WatchWireEnvelope.offlineTransferState(state)
        let stateDecoded = try WatchWireEnvelope.decode(stateEnvelope.encoded())
        #expect(stateDecoded == stateEnvelope)

        let cleanup = WatchOfflineCleanupRequest(scope: .unpinned)
        let cleanupEnvelope = WatchWireEnvelope.offlineCleanupRequest(cleanup)
        let cleanupDecoded = try WatchWireEnvelope.decode(cleanupEnvelope.encoded())
        #expect(cleanupDecoded == cleanupEnvelope)

        let deletion = WatchPlaylistDeletion(playlistID: -7)
        let deletionEnvelope = WatchWireEnvelope.playlistDeletion(deletion)
        let deletionDecoded = try WatchWireEnvelope.decode(deletionEnvelope.encoded())
        #expect(deletionDecoded == deletionEnvelope)

        // A receipt's failure kind survives the wire; nil stays nil for
        // receipts from older watch builds.
        let receipt = WatchOfflineReceipt(
            trackID: 5, sourceName: "local", assetHash: "aac256-5",
            status: .failed, failureReason: "空间不足", failureKind: .insufficientSpace
        )
        let receiptEnvelope = WatchWireEnvelope.offlineReceipt(receipt)
        let receiptDecoded = try WatchWireEnvelope.decode(receiptEnvelope.encoded())
        #expect(receiptDecoded == receiptEnvelope)
        let legacy = WatchOfflineReceipt(
            trackID: 6, sourceName: "local", assetHash: nil, status: .failed, failureReason: "x"
        )
        #expect(legacy.failureKind == nil)
    }

    @Test("A handoff command trims a long queue to the wire window around its start index")
    func handoffTrimming() throws {
        let tracks = (1...120).map { makeTrack(id: $0) }
        let command = WatchRemoteCommand.handoffToIPhone(tracks: tracks, startIndex: 80)
        guard case .handoffToIPhone(let capped, let index) = command.fittingPayload() else {
            Issue.record("not a handoff")
            return
        }
        #expect(capped.count == WatchRemotePlaybackState.defaultMaxQueueWindow)
        #expect(capped.indices.contains(index))
        #expect(capped[index].id == 81)

        // The envelope applies the same trim when it encodes.
        let envelope = WatchWireEnvelope.remoteCommand(command)
        let decoded = try WatchWireEnvelope.decode(envelope.encoded())
        #expect(decoded == .remoteCommand(.handoffToIPhone(tracks: capped, startIndex: index)))

        // A short queue travels untouched.
        let short = WatchRemoteCommand.handoffToIPhone(tracks: Array(tracks.prefix(5)), startIndex: 2)
        guard case .handoffToIPhone(let same, let sameIndex) = short.fittingPayload() else {
            Issue.record("short handoff changed")
            return
        }
        #expect(same.count == 5 && sameIndex == 2)
    }

    // MARK: - Cold-Start Sweep

    private func makeOfflineStore(at root: URL) -> WatchOfflineStore {
        WatchOfflineStore(directory: root, minimumFreeBytes: 0, validateAudio: { _, _ in })
    }

    private func audioDirectory(in root: URL) -> URL {
        root.appendingPathComponent("audio", isDirectory: true)
    }

    @discardableResult
    private func storeAudio(
        _ store: WatchOfflineStore, id: Int, hash: String, artwork: Data? = nil
    ) async throws -> WatchOfflineItem {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sweep-audio-\(UUID().uuidString).m4a")
        try Data(repeating: 0x4D, count: 4_096).write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        var artworkURL: URL?
        if let artwork {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("sweep-cover-\(UUID().uuidString).jpg")
            try artwork.write(to: url)
            artworkURL = url
        }
        defer { if let artworkURL { try? FileManager.default.removeItem(at: artworkURL) } }
        return try await store.importAudio(
            from: temp,
            track: makeTrack(id: id, name: "Song \(id)"),
            sourceName: "local",
            quality: "aac256",
            format: .m4a,
            duration: 3,
            assetHash: hash,
            artworkFileURL: artworkURL,
            copySource: false,
            storageLimit: .unlimited
        )
    }

    private func makeMember(trackID: Int, hash: String?) -> WatchPlaylistMember {
        WatchPlaylistMember(trackID: trackID, provider: nil, assetHash: hash,
                            title: "Song \(trackID)", artistNames: "", position: trackID)
    }

    @Test("The sweep drops vanished records, adopts a file a manifest still names, and removes a foreign file")
    func sweepDropsAdoptsSweeps() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-sweep-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeOfflineStore(at: root)
        let audio = audioDirectory(in: root)

        try await storeAudio(store, id: 1, hash: "aac256-1")
        try await storeAudio(store, id: 2, hash: "aac256-2")

        // A manifest keeps 2 and 77 as membership even though 77 has no record.
        try await store.applyPlaylistManifest(
            WatchPlaylistManifest(
                playlistID: -1, kind: .goCo, name: "Sweep", version: 1,
                members: [
                    WatchPlaylistMember(trackID: 2, provider: nil, assetHash: "aac256-2",
                                        title: "Song 2", artistNames: "", position: 0),
                    WatchPlaylistMember(trackID: 77, provider: nil, assetHash: nil,
                                        title: "Orphan", artistNames: "", position: 1),
                ],
                isTruncated: false, updatedAt: Date()
            )
        )

        // Record 1's file disappears (a purge or a failed move): its record
        // must go, not claim a playable track.
        let vanished = try await store.item(trackID: 1)
        let vanishedItem = try #require(vanished)
        try FileManager.default.removeItem(at: audio.appendingPathComponent(vanishedItem.fileName))

        // A file named by track ID with no record, for a kept track: adopt.
        let orphan = audio.appendingPathComponent("77-orphan.m4a")
        try Data(repeating: 0x4D, count: 2_048).write(to: orphan)

        // A file this store never wrote: delete and reclaim.
        let foreign = audio.appendingPathComponent("not-ours.m4a")
        try Data(repeating: 0x4D, count: 1_000).write(to: foreign)

        let report = try await store.collectOrphans(keepingTrackIDs: [2, 77])
        #expect(report.droppedTrackIDs == [1])
        #expect(report.adoptedTrackIDs == [77])
        #expect(report.removedFileNames.contains("not-ours.m4a"))
        #expect(!report.removedFileNames.contains("77-orphan.m4a"))
        #expect(report.reclaimedBytes >= 1_000)

        let dropped = try await store.item(trackID: 1)
        #expect(dropped == nil)
        let adoptedRecord = try await store.item(trackID: 77)
        let adopted = try #require(adoptedRecord)
        #expect(adopted.fileName == "77-orphan.m4a")
        #expect(adopted.assetHash == nil)
        let kept = try await store.item(trackID: 2)
        #expect(kept != nil)
        #expect(!FileManager.default.fileExists(atPath: foreign.path))
        #expect(FileManager.default.fileExists(atPath: orphan.path))
    }

    @Test("A stored record is never an orphan, and a playback lease's file survives the sweep")
    func sweepKeepsStoredAndLeased() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-sweep-keep-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeOfflineStore(at: root)

        try await storeAudio(store, id: 10, hash: "aac256-10")
        try await storeAudio(store, id: 11, hash: "aac256-11")

        // A record with a readable file is not an orphan, whatever the keep
        // set says, so a sweep with no inputs must not delete anything.
        let report = try await store.collectOrphans(keepingTrackIDs: [])
        #expect(report.droppedTrackIDs.isEmpty)
        #expect(report.adoptedTrackIDs.isEmpty)
        #expect(report.removedFileNames.isEmpty)
        let ten = try await store.item(trackID: 10)
        #expect(ten != nil)
        let eleven = try await store.item(trackID: 11)
        #expect(eleven != nil)

        // A file a player still holds a lease on is never unlinked.
        let leased = try await store.acquirePlaybackLease(trackID: 10)
        let lease = try #require(leased)
        _ = try await store.collectOrphans(keepingTrackIDs: [])
        #expect(FileManager.default.fileExists(atPath: lease.url.path))

        try await store.releasePlaybackLease(lease)
        #expect(FileManager.default.fileExists(atPath: lease.url.path))
    }

    @Test("Deleting a track reclaims its cover, so repeated deletes leak no artwork")
    func deleteReclaimsArtwork() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-artwork-delete-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeOfflineStore(at: root)

        try await storeAudio(store, id: 20, hash: "aac256-20",
                             artwork: Data(repeating: 0x11, count: 64))
        let stored = try await store.item(trackID: 20)
        let item = try #require(stored)
        let artworkURL = await store.artworkFileURL(for: item)
        let cover = try #require(artworkURL)
        #expect(FileManager.default.fileExists(atPath: cover.path))

        try await store.removeTrack(trackID: 20)
        let removed = try await store.item(trackID: 20)
        #expect(removed == nil)
        #expect(!FileManager.default.fileExists(atPath: cover.path))
    }

    @Test("trackID(fromFileName:) parses only the names this store writes")
    func fileNameParsing() {
        // `importAudio` writes `<trackID>-<uuid>.<ext>`; records from before
        // per-version names point at `<trackID>.<ext>`.
        #expect(WatchOfflineStore.trackID(fromFileName: "42-a.m4a") == 42)
        #expect(WatchOfflineStore.trackID(fromFileName: "42.mp3") == 42)
        #expect(WatchOfflineStore.trackID(fromFileName: "audio.mp3") == nil)
        #expect(WatchOfflineStore.trackID(fromFileName: "abc.m4a") == nil)
        #expect(WatchOfflineStore.trackID(fromFileName: "not-ours.m4a") == nil)
        // A GoCo import's ID is negative, so the name starts with `-` and the
        // number must not lose its sign (`-123-a.m4a` is not track 123).
        #expect(WatchOfflineStore.trackID(fromFileName: "-123-a.m4a") == -123)
        #expect(WatchOfflineStore.trackID(fromFileName: "-7-uuid.m4a") == -7)
        #expect(WatchOfflineStore.trackID(fromFileName: "-42.mp3") == -42)
    }

    @Test("A file the checkpoint keeps but no manifest lists is adopted, not swept")
    func sweepKeepsCheckpointOnly() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-sweep-checkpoint-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeOfflineStore(at: root)
        let audio = audioDirectory(in: root)

        // A resume point that survives a manifest edit: the track has no
        // playlist membership left, only the checkpoint names it.
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        let orphan = audio.appendingPathComponent("-55-orphan.m4a")
        try Data(repeating: 0x4D, count: 2_048).write(to: orphan)

        let report = try await store.collectOrphans(keepingTrackIDs: [-55])
        #expect(report.adoptedTrackIDs == [-55])
        #expect(!report.removedFileNames.contains("-55-orphan.m4a"))
        let adopted = try #require(try await store.item(trackID: -55))
        #expect(adopted.fileName == "-55-orphan.m4a")
        #expect(FileManager.default.fileExists(atPath: orphan.path))

        // Without the checkpoint naming it, the same file is an orphan.
        let second = audio.appendingPathComponent("-66-orphan.m4a")
        try Data(repeating: 0x4D, count: 1_024).write(to: second)
        _ = try await store.collectOrphans(keepingTrackIDs: [])
        #expect(!FileManager.default.fileExists(atPath: second.path))
    }

    @Test("Pending bytes count each track once, whether queued or already on the wire")
    func pendingBytes() {
        let queued = [makeTask(id: 1, bytes: 10_000), makeTask(id: 2, bytes: 20_000)]
        let inFlight = [
            1: makeTask(id: 1, bytes: 10_000),
            3: makeTask(id: 3, bytes: 40_000),
        ]
        // Track 1 is both queued and on the wire: its 10 KB counts once.
        let bytes = WatchCapacityPrecheck.pendingBytes(tasks: queued, inFlight: inFlight, excluding: 9)
        #expect(bytes == 10_000 + 20_000 + 40_000)
        // The track being checked itself never counts.
        let withoutFirst = WatchCapacityPrecheck.pendingBytes(tasks: queued, inFlight: inFlight, excluding: 1)
        #expect(withoutFirst == 20_000 + 40_000)
    }

    // MARK: - System Handover and Watch Receipts

    @Test("Stale and unversioned receipts leave a known version in flight or awaiting confirmation",
          arguments: [WatchOfflineReceipt.Status.stored, .failed], ["old", nil] as [String?])
    func unrelatedReceipts(status: WatchOfflineReceipt.Status, hash: String?) {
        let task = makeTask(id: 41)
        var snapshot = WatchTransferTaskSnapshot(tasks: [task])
        var inFlight = [41: task]
        var awaiting = WatchAwaitingReceiptTracker()
        let receipt = WatchOfflineReceipt(trackID: 41, sourceName: "local", assetHash: hash, status: status)

        let early = snapshot.settle(receipt, lastSent: task.assetHash, inFlight: &inFlight, awaiting: &awaiting)
        #expect(!early)
        #expect(inFlight == [41: task])
        #expect(snapshot.tasks == [task])

        let handedOff = snapshot.finishHandover(trackID: 41, hash: task.assetHash, errorMessage: nil,
                                                inFlight: &inFlight, awaiting: &awaiting)
        #expect(handedOff)
        let late = snapshot.settle(receipt, lastSent: task.assetHash, inFlight: &inFlight, awaiting: &awaiting)
        #expect(!late)
        #expect(awaiting.entry(for: 41)?.task == task)
        #expect(snapshot.tasks == [task])
        #expect(snapshot.failures.isEmpty)
    }

    @Test("Finishing A releases its slot without handing off or failing the queued replacement B",
          arguments: [false, true])
    func supersededHandover(failed: Bool) {
        var old = makeTask(id: 42)
        old.assetHash = "old"
        let replacement = makeTask(id: 42, queuedAt: 10)
        var snapshot = WatchTransferTaskSnapshot(tasks: [replacement])
        var inFlight = [42: old]
        var awaiting = WatchAwaitingReceiptTracker()
        let error = failed ? "Disconnected" : nil

        let accepted = snapshot.finishHandover(trackID: 42, hash: old.assetHash, errorMessage: error,
                                               inFlight: &inFlight, awaiting: &awaiting)
        #expect(!accepted)
        #expect(inFlight.isEmpty)
        #expect(snapshot.tasks == [replacement])
        #expect(snapshot.failures.isEmpty)
        #expect(awaiting.trackIDs.isEmpty)

        inFlight[42] = replacement
        let duplicate = snapshot.finishHandover(trackID: 42, hash: old.assetHash, errorMessage: error,
                                                inFlight: &inFlight, awaiting: &awaiting)
        #expect(!duplicate)
        #expect(inFlight == [42: replacement])
        #expect(snapshot.tasks == [replacement])
        #expect(snapshot.failures.isEmpty)
        #expect(awaiting.trackIDs.isEmpty)
    }

    @Test("A receipt for the last sent version releases only its own flight while a newer version queues",
          arguments: [WatchOfflineReceipt.Status.stored, .failed])
    func supersededFlightReceipt(status: WatchOfflineReceipt.Status) {
        var old = makeTask(id: 43)
        old.assetHash = "old"
        let replacement = makeTask(id: 43, queuedAt: 10)
        var snapshot = WatchTransferTaskSnapshot(tasks: [replacement])
        var inFlight = [43: old]
        var awaiting = WatchAwaitingReceiptTracker()
        let receipt = WatchOfflineReceipt(trackID: 43, sourceName: "local", assetHash: old.assetHash, status: status)

        let accepted = snapshot.settle(receipt, lastSent: old.assetHash, inFlight: &inFlight, awaiting: &awaiting)
        #expect(!accepted)
        #expect(inFlight.isEmpty)
        #expect(snapshot.tasks == [replacement])
        #expect(snapshot.failures.isEmpty)
    }

    @Test("A system callback after a receipt cannot reopen the request or overwrite a watch failure",
          arguments: [WatchOfflineReceipt.Status.stored, .failed], [false, true])
    func receiptBeforeHandover(status: WatchOfflineReceipt.Status, sendFailed: Bool) {
        let task = makeTask(id: 44)
        var snapshot = WatchTransferTaskSnapshot(tasks: [task])
        var inFlight = [44: task]
        var awaiting = WatchAwaitingReceiptTracker()
        let receipt = WatchOfflineReceipt(trackID: 44, sourceName: "local", assetHash: task.assetHash, status: status)

        let accepted = snapshot.settle(receipt, lastSent: task.assetHash, inFlight: &inFlight, awaiting: &awaiting)
        #expect(accepted)
        #expect(inFlight.isEmpty)
        #expect(snapshot.tasks.isEmpty)
        if status == .failed {
            #expect(snapshot.failures.first?.failureReason == .watchFailed)
        } else {
            #expect(snapshot.failures.isEmpty)
        }

        let settled = snapshot
        let late = snapshot.finishHandover(trackID: 44, hash: task.assetHash,
                                           errorMessage: sendFailed ? "Disconnected" : nil,
                                           inFlight: &inFlight, awaiting: &awaiting)
        #expect(!late)
        #expect(snapshot == settled)
        #expect(awaiting.trackIDs.isEmpty)
    }

    @Test("A successful handover keeps the request until the matching watch receipt settles it",
          arguments: [WatchOfflineReceipt.Status.stored, .failed])
    func matchingReceiptAfterHandover(status: WatchOfflineReceipt.Status) {
        let task = makeTask(id: 45, bytes: 500, playlistID: -2)
        var snapshot = WatchTransferTaskSnapshot(tasks: [task])
        var inFlight = [45: task]
        var awaiting = WatchAwaitingReceiptTracker()
        let handedOff = snapshot.finishHandover(trackID: 45, hash: task.assetHash, errorMessage: nil,
                                                inFlight: &inFlight, awaiting: &awaiting)
        #expect(handedOff)
        #expect(inFlight.isEmpty)
        #expect(snapshot.tasks == [task])
        #expect(awaiting.entry(for: 45)?.task == task)

        let receipt = WatchOfflineReceipt(
            trackID: 45, sourceName: "local", assetHash: task.assetHash, status: status, byteCount: 800,
            failureReason: status == .failed ? "空间不足" : nil,
            failureKind: status == .failed ? .insufficientSpace : nil
        )
        let accepted = snapshot.settle(receipt, lastSent: task.assetHash, inFlight: &inFlight, awaiting: &awaiting)
        #expect(accepted)
        #expect(snapshot.tasks.isEmpty)
        #expect(awaiting.trackIDs.isEmpty)
        if status == .failed {
            var failed = task
            failed.failureReason = .insufficientSpace
            failed.failureDetail = "空间不足"
            failed.byteCount = 800
            #expect(snapshot.failures == [failed])
        } else {
            #expect(snapshot.failures.isEmpty)
        }
    }

    @Test("After relaunch the persisted task can accept a system completion without an in-memory flight",
          arguments: [false, true])
    func handoverAfterRelaunch(sendFailed: Bool) throws {
        let task = makeTask(id: 46, priority: WatchPendingTransfer.Priority.userRequest, playlistID: -2)
        let data = try JSONEncoder().encode(WatchTransferTaskSnapshot(tasks: [task]))
        var snapshot = try JSONDecoder().decode(WatchTransferTaskSnapshot.self, from: data)
        var inFlight: [Int: WatchPendingTransfer] = [:]
        var awaiting = WatchAwaitingReceiptTracker()

        let accepted = snapshot.finishHandover(trackID: 46, hash: task.assetHash,
                                               errorMessage: sendFailed ? "Disconnected" : nil,
                                               inFlight: &inFlight, awaiting: &awaiting)
        #expect(accepted)
        #expect(inFlight.isEmpty)
        if sendFailed {
            var failed = task
            failed.failureReason = .sendFailed
            failed.failureDetail = "Disconnected"
            #expect(snapshot.failures == [failed])
            #expect(snapshot.tasks.isEmpty)
            #expect(awaiting.trackIDs.isEmpty)
        } else {
            #expect(snapshot.tasks == [task])
            #expect(snapshot.failures.isEmpty)
            #expect(awaiting.entry(for: 46)?.task == task)
        }
    }

    // MARK: - Post-Handover Awaiting Receipt Tracking

    @Test("Handover awaiting receipt blocks re-send for same version until receipt, retry, or upgrade")
    func awaitingReceiptBlocksSameVersionResend() {
        var tracker = WatchAwaitingReceiptTracker()
        let handedOffAt = Date(timeIntervalSince1970: 1_000)
        let task = makeTask(id: 101)
        let sameHash = task.assetHash

        tracker.recordHandover(
            trackID: task.trackID,
            assetHash: sameHash,
            task: task,
            handedOffAt: handedOffAt
        )

        // Same version queued right after didFinish(error: nil) must be skipped.
        #expect(tracker.shouldSkip(trackID: task.trackID, assetHash: sameHash, sentVersion: sameHash))
        // Unversioned platform task matching sentTrackVersions must also be skipped.
        #expect(tracker.shouldSkip(trackID: task.trackID, assetHash: nil, sentVersion: sameHash))
        // A different track is unaffected and still drains.
        #expect(!tracker.shouldSkip(trackID: 102, assetHash: "aac256-hash-102", sentVersion: nil))

        // Version upgrade supersedes the handed-off entry and allows re-sending.
        #expect(!tracker.shouldSkip(trackID: task.trackID, assetHash: "aac128-hash-101", sentVersion: sameHash))
        // A newer sentTrackVersions value also prevents skipping an unversioned task.
        #expect(!tracker.shouldSkip(trackID: task.trackID, assetHash: nil, sentVersion: "aac128-hash-101"))

        // Only the exact hash can clear a versioned handover.
        #expect(!tracker.matchesReceipt(trackID: task.trackID, assetHash: "aac128-hash-101"))
        #expect(tracker.matchesReceipt(trackID: task.trackID, assetHash: sameHash))
        #expect(!tracker.matchesReceipt(trackID: task.trackID, assetHash: nil))

        // After clearing (e.g. on .failed receipt or explicit manual retry), drain proceeds.
        tracker.remove(trackID: task.trackID)
        #expect(!tracker.shouldSkip(trackID: task.trackID, assetHash: sameHash, sentVersion: sameHash))
    }

    @Test("Awaiting receipt ignores stale/concurrent inventory and unversioned handovers match properly")
    func awaitingReceiptInventoryAndUnversionedSemantics() {
        var tracker = WatchAwaitingReceiptTracker()
        let handedOffAt = Date(timeIntervalSince1970: 2_000)

        tracker.recordHandover(
            trackID: 201,
            assetHash: "aac256-hash-201",
            task: makeTask(id: 201),
            handedOffAt: handedOffAt
        )

        // Older or concurrent inventory snapshots must not prematurely clear awaiting state.
        #expect(!tracker.isConfirmedByInventory(
            trackID: 201,
            storedHash: "aac256-hash-201",
            inventoryUpdatedAt: handedOffAt.addingTimeInterval(-1)
        ))
        #expect(!tracker.isConfirmedByInventory(
            trackID: 201,
            storedHash: "aac256-hash-201",
            inventoryUpdatedAt: handedOffAt
        ))
        // Post-handover snapshot with a different (older) hash must not clear awaiting state.
        #expect(!tracker.isConfirmedByInventory(
            trackID: 201,
            storedHash: "aac256-old-201",
            inventoryUpdatedAt: handedOffAt.addingTimeInterval(5)
        ))
        // Post-handover snapshot with an empty hash must not clear awaiting state.
        #expect(!tracker.isConfirmedByInventory(
            trackID: 201,
            storedHash: "",
            inventoryUpdatedAt: handedOffAt.addingTimeInterval(5)
        ))
        // Post-handover snapshot confirming the exact hash clears awaiting state.
        #expect(tracker.isConfirmedByInventory(
            trackID: 201,
            storedHash: "aac256-hash-201",
            inventoryUpdatedAt: handedOffAt.addingTimeInterval(5)
        ))

        // Unversioned handover skips unversioned queued task, yields to a versioned one,
        // and only clears on a strictly newer inventory snapshot.
        tracker.recordHandover(
            trackID: 202,
            assetHash: nil,
            task: nil,
            handedOffAt: handedOffAt
        )
        #expect(tracker.shouldSkip(trackID: 202, assetHash: nil, sentVersion: nil))
        #expect(tracker.matchesReceipt(trackID: 202, assetHash: nil))
        #expect(!tracker.shouldSkip(trackID: 202, assetHash: "aac256-hash-202", sentVersion: nil))
        #expect(!tracker.isConfirmedByInventory(
            trackID: 202,
            storedHash: "aac256-hash-202",
            inventoryUpdatedAt: handedOffAt
        ))
        #expect(tracker.isConfirmedByInventory(
            trackID: 202,
            storedHash: "aac256-hash-202",
            inventoryUpdatedAt: handedOffAt.addingTimeInterval(1)
        ))

        // Cancellation removes tracked entries.
        tracker.remove(trackIDs: [201])
        #expect(!tracker.isAwaiting(trackID: 201))
        #expect(tracker.isAwaiting(trackID: 202))
        tracker.removeAll()
        #expect(tracker.trackIDs.isEmpty)
    }
}
