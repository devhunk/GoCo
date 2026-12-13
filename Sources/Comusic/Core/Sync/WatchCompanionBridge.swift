#if os(iOS)
import Combine
import ComusicMusicKit
import Foundation
import WatchConnectivity

/// Tracks an in-flight or recently completed `WCSessionFileTransfer` of an offline track to Apple Watch.
///
/// `isFinished` means the system finished handing the file over; `isStored`
/// means the watch confirmed it stored and validated the file. The UI must
/// only call a track ready on the second one.
public struct WatchOfflineTransferStatus: Identifiable, Equatable, Sendable {
    public let id: String
    public let trackID: Int
    public let trackTitle: String
    public let artist: String
    /// File content hash, matched against the watch's receipts.
    public let assetHash: String?
    public var progress: Double
    public var isFinished: Bool
    public var isStored: Bool
    public var errorMessage: String?

    public init(
        id: String,
        trackID: Int,
        trackTitle: String,
        artist: String,
        assetHash: String? = nil,
        progress: Double = 0,
        isFinished: Bool = false,
        isStored: Bool = false,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.trackID = trackID
        self.trackTitle = trackTitle
        self.artist = artist
        self.assetHash = assetHash
        self.progress = progress
        self.isFinished = isFinished
        self.isStored = isStored
        self.errorMessage = errorMessage
    }
}

/// iOS-side WatchConnectivity & CloudSync coordinator.
///
/// Responsibilities:
/// - Pushes `WatchRemotePlaybackState` (<= 40-track capped window, < 60 KB) to Apple Watch on state changes.
/// - Executes incoming `WatchRemoteCommand` actions on `PlayerService.shared` and `AccountStore.shared`.
/// - Proxies `WatchCustomUnblockRequest` using iOS's JavaScriptCore `CustomUnblockSource` when Watch is reachable.
/// - Syncs 5-platform accounts (stripping QQ `refresh_token`/`refresh_key`), `providerOrder`, and `qishuiSignerURL`.
/// - Transfers offline audio + lyrics metadata to Watch via `WCSession.transferFile` with progress/cancel/retry.
@MainActor
public final class WatchCompanionBridge: NSObject, ObservableObject {
    public static let shared = WatchCompanionBridge()

    private static let configDefaultsKey = "comusic.watch.offlineSyncConfig.v1"
    private static let storedStateKey = "comusic.watch.storedTrackHashes.v1"
    private static let storedStateDatesKey = "comusic.watch.storedTrackDates.v1"
    private static let lastInventoryDateKey = "comusic.watch.lastInventoryDate.v1"
    /// The persisted transfer queue: tasks and failures survive a relaunch so
    /// "传到手表" is a request, not something the next app kill forgets.
    private static let transferTasksKey = "comusic.watch.transferTasks.v1"
    /// Tracks the watch said it holds, even without a hash (adopted or
    /// hash-less files). Used for "手表已存 N 首" and the GC keep-set.
    private static let watchStoredIDsKey = "comusic.watch.storedTrackIDs.v1"
    /// Tracks the watch's resume point still names; the sweep keeps their
    /// bytes even when no playlist lists them.
    private static let watchCheckpointIDsKey = "comusic.watch.checkpointTrackIDs.v1"
    /// The version the bridge last put on the wire for each track.
    ///
    /// The playlist manifest and the audio must name the *same* version, or
    /// the watch can never count the member ready. For an imported file that
    /// version is derived from the library hash and the transfer encoding,
    /// not from the transcoded bytes, so it is stable across re-sends.
    private static let sentTrackVersionsKey = "comusic.watch.sentTrackVersions.v1"

    /// Summarize the watch's confirmed state for the UI: a track is only
    /// "已在手表" when a receipt or the inventory matches its `assetHash`.
    ///
    /// A confirmation whose hash this device never learned (an older
    /// receiver's manifest) counts for one transfer, not for every future
    /// version of the file.
    public func isStoredOnWatch(trackID: Int, assetHash: String?) -> Bool {
        guard let entry = persistedStoredState[trackID] else { return false }
        let stored = entry
        // The watch reporting a hash-less stored file (`""`) means "I have
        // this track" only for a sender that also has no hash; an empty
        // string must never excuse a known hash. A confirmed `nil` hash (an
        // older sender) matches only another unknown.
        if let stored, !stored.isEmpty { return stored == assetHash }
        return assetHash == nil
    }
    nonisolated private static let accountsContextKey = "watch_accounts_envelope"
    nonisolated private static let configContextKey = "watch_config_envelope"
    nonisolated private static let legacyEnvelopeKey = "watch_envelope_data"
    /// Ordered playlist manifests ride this key for both `transferUserInfo`
    /// and `applicationContext`.
    nonisolated static let playlistContextKey = "watch_playlist_envelope"

    @Published public private(set) var isSupported = WCSession.isSupported()
    @Published public private(set) var activationState: WCSessionActivationState = .notActivated
    @Published public private(set) var isPaired = false
    @Published public private(set) var isWatchAppInstalled = false
    @Published public private(set) var isReachable = false
    @Published public private(set) var syncConfig: WatchOfflineSyncConfig
    @Published public private(set) var transfers: [WatchOfflineTransferStatus] = []
    @Published public private(set) var isPushingOfflineTracks = false
    @Published public private(set) var lastAccountSyncDate: Date?
    @Published public private(set) var lastSyncError: String?
    /// The last inventory the watch reported: which files it holds and its
    /// free space. `nil` until the watch has answered once.
    @Published public private(set) var watchInventory: WatchOfflineInventorySummary?
    /// Why a specific track is not on the watch, by track ID.
    @Published public private(set) var watchFailures: [Int: String] = [:]
    /// The watch's own answer for each GoCo playlist: version and how many
    /// members it can actually play. "已在手表 N/M" reads from here.
    @Published public private(set) var playlistStatuses: [Int: WatchPlaylistStatus] = [:]
    /// The version of each playlist GoCo last sent, so the UI can tell
    /// "等待手表确认" from "已确认旧版本".
    @Published public private(set) var sentPlaylistVersions: [Int: Int] = [:]
    /// The persisted queue (tasks) and failures, ordered on every read.
    @Published public private(set) var transferTasks: WatchTransferTaskSnapshot = WatchTransferTaskSnapshot()
    /// The watch's membership key set as it last reported it, hash or not.
    /// `watchInventory.storedHashes` carries the hashes; this carries the
    /// count, including a file adopted after a lost receipt.
    @Published public private(set) var watchStoredTrackIDs: Set<Int> = []
    /// The tracks the watch's resume point names. Their playback needs the
    /// files at the next cold start, so they are pinned for the sweep.
    @Published public private(set) var watchCheckpointTrackIDs: Set<Int> = []
    /// `trackID -> version` last sent to the watch, for the per-member
    /// readiness the playlist UI renders. Narrowed to the version the
    /// manifest carries, so a quality change reads as a new row version.
    @Published public private(set) var sentTrackVersions: [Int: String] = [:]

    private var playerSubscriptions: Set<AnyCancellable> = []
    private var lastStatePushDate: Date = .distantPast
    private var activeFileTransfers: [String: WCSessionFileTransfer] = [:]
    private var progressObservations: [String: NSKeyValueObservation] = [:]
    /// The playlist sync that prepares and sends platform tracks.
    private var offlinePushTask: Task<Void, Never>?
    /// The library push the user asked for; kept apart from the sync task so
    /// reading the library cannot cancel an unrelated one in progress.
    private var localPushTask: Task<Void, Never>?
    private var isObservingPlayer = false
    /// `trackID -> assetHash` the watch has confirmed; `nil` hash = unknown.
    private var persistedStoredState: [Int: String?] = [:]
    /// `playlistID -> version` of the manifest the watch has confirmed it
    /// applied, from its own playlist status. A dirty re-send at the same
    /// version is a duplicate delivery, not an edit.
    private var lastAppliedPlaylistVersions: [Int: Int] = [:]
    /// `playlistID -> manifest version still waiting to travel` (an edit made
    /// this launch, or a dirty one re-sent by catch-up).
    private var pendingPlaylistVersions: [Int: Int] = [:]
    /// `playlistID -> version` the watch's status already named while the
    /// manifest's queued delivery may still be in flight: catch-up treats it
    /// as sent rather than creating a second, duplicate delivery.
    private var handedOffPlaylistVersions: [Int: Int] = [:]
    /// `trackID -> storedAt` of the latest stored receipt or inventory applied,
    /// so a late message for an older version cannot overwrite a newer result.
    private var storedStateDates: [Int: Date] = [:]
    /// The `updatedAt` of the latest inventory applied.
    private var lastInventoryDate: Date = .distantPast
    /// Tasks the system is currently carrying, by track id, so a
    /// system-level failure can put the exact request back into the queue.
    private var inFlightTasks: [Int: WatchPendingTransfer] = [:]
    /// True from the moment a drain task starts until it returns. A task
    /// cancelled while an await was suspended still has to notice; new starts
    /// wait for it so two drains never pass the in-flight check together.
    private var isTransferBatchRunning = false
    /// Track ids whose `WCSessionFileTransfer` this bridge cancelled on
    /// purpose. Their `didFinish(error:)` callback is expected, so it must not
    /// become a failure the user sees.
    private var cancelledTrackIDs: Set<Int> = []
    /// A task was refused by the capacity pre-check. The verdict is against
    /// an inventory that is now stale, so the queue must not retry it until
    /// the watch reports movement (an import or cleanup landed).
    private var needsFreshInventoryBeforeRetry = false

    /// The watch reported movement (a receipt or a new inventory): a space
    /// verdict made against the old state may no longer hold, so the tasks it
    /// held back get another turn.
    private func mayRetrySpaceFailures() {
        guard needsFreshInventoryBeforeRetry else { return }
        needsFreshInventoryBeforeRetry = false
        retryFailedTransfers(only: .insufficientSpace)
    }

    /// One request to put a track on the watch. Priority decides which task
    /// the serial queue prepares next; a duplicate request for a track
    /// replaces the older one instead of sending the file twice.
    struct TransferRequest {
        let track: Track
        var playlistID: Int?
        var playlistName: String?
        var priority: Int
    }

    private override init() {
        if let data = UserDefaults.standard.data(forKey: Self.configDefaultsKey),
           let decoded = try? JSONDecoder().decode(WatchOfflineSyncConfig.self, from: data) {
            self.syncConfig = decoded
        } else {
            self.syncConfig = WatchOfflineSyncConfig()
        }
        super.init()
        loadStoredState()
        loadTransferTasks()
        loadWatchStateSnapshot()
        loadDirtyPlaylists()
        loadPlaylistIntent()
    }

    // MARK: - Lifecycle

    public func activate() {
        subscribeToPlayerIfNeeded()
        guard WCSession.isSupported() else {
            isSupported = false
            return
        }
        isSupported = true
        let session = WCSession.default
        session.delegate = self
        if session.activationState != .activated {
            session.activate()
        } else {
            refreshSessionFlags(session)
        }
        reconcileOutstandingTransfers(session)
        cancelStaleOutstandingTransfers(session)
        // A request the user made before quitting resumes here rather than
        // disappearing with the process.
        drainTransferQueue()

        Task {
            if CloudSyncEngine.shared.isEnabled, syncConfig.iCloudAutoSyncEnabled {
                _ = await CloudSyncEngine.shared.checkAvailability()
                if let remoteConfig = try? await CloudSyncEngine.shared.pullOfflineSyncConfig(),
                   remoteConfig.updatedAt > syncConfig.updatedAt {
                    saveLocalConfig(remoteConfig)
                }
            }
        }
    }

    private func refreshSessionFlags(_ session: WCSession) {
        activationState = session.activationState
        isPaired = session.isPaired
        isWatchAppInstalled = session.isWatchAppInstalled
        isReachable = session.isReachable
    }

    // MARK: - Persisted Tasks & Watch State

    private func loadTransferTasks() {
        guard let data = UserDefaults.standard.data(forKey: Self.transferTasksKey),
              let snapshot = try? JSONDecoder().decode(WatchTransferTaskSnapshot.self, from: data) else { return }
        transferTasks = snapshot
        // The persisted failures are what "重试" acts on; the row explanations
        // read from the same list so a relaunch explains the same thing.
        for failure in snapshot.failures {
            if let detail = failure.failureDetail ?? failure.failureReason?.shortText {
                watchFailures[failure.trackID] = detail
            }
        }
    }

    private func persistTransferTasks() {
        transferTasks.savedAt = Date()
        UserDefaults.standard.set(
            try? JSONEncoder().encode(transferTasks),
            forKey: Self.transferTasksKey
        )
    }

    private func loadWatchStateSnapshot() {
        if let data = UserDefaults.standard.data(forKey: Self.watchStoredIDsKey),
           let ids = try? JSONDecoder().decode(Set<Int>.self, from: data) {
            watchStoredTrackIDs = ids
        }
        if let data = UserDefaults.standard.data(forKey: Self.watchCheckpointIDsKey),
           let ids = try? JSONDecoder().decode(Set<Int>.self, from: data) {
            watchCheckpointTrackIDs = ids
        }
        if let data = UserDefaults.standard.data(forKey: Self.sentTrackVersionsKey),
           let versions = try? JSONDecoder().decode([Int: String].self, from: data) {
            sentTrackVersions = versions
        }
        Task { await GoCoPinnedPlaylistCache.refresh() }
    }

    /// Remembers which tracks the watch said it holds (hash or not), so the
    /// keep-set survives a relaunch and the home screen can name them.
    private func persistWatchState() {
        UserDefaults.standard.set(
            try? JSONEncoder().encode(watchStoredTrackIDs),
            forKey: Self.watchStoredIDsKey
        )
        UserDefaults.standard.set(
            try? JSONEncoder().encode(watchCheckpointTrackIDs),
            forKey: Self.watchCheckpointIDsKey
        )
        UserDefaults.standard.set(
            try? JSONEncoder().encode(sentTrackVersions),
            forKey: Self.sentTrackVersionsKey
        )
    }

    // MARK: - Versions & Readiness

    /// The version string a playlist manifest and the audio transfer must
    /// agree on for an imported file.
    ///
    /// Folding the transfer encoding into the identity means a 256k → 128k
    /// switch reads as a new version. The library hash is fixed at import, so
    /// both sides can name this version *before* the transcode runs — which a
    /// hash of the output bytes could not.
    public func watchVersionHash(forLocalAssetHash hash: String) -> String {
        "\(syncConfig.qualityPolicy.transferEncoding.rawValue)-\(hash)"
    }

    /// Why a member is not on the watch yet, for a row. Composed from the
    /// failed task, the queue, the in-flight transfer and the watch's own
    /// confirmed inventory, in that order of specificity.
    public func watchReadiness(
        trackID: Int,
        title: String,
        artist: String,
        localAssetHash: String?
    ) -> WatchTrackReadiness {
        let expectedVersion = localAssetHash.map(watchVersionHash(forLocalAssetHash:))
        let progress = transfers.first { $0.trackID == trackID && !$0.isFinished }?.progress

        func readiness(_ reason: WatchTrackReadinessReason, detail: String? = nil) -> WatchTrackReadiness {
            WatchTrackReadiness(
                trackID: trackID,
                title: title,
                artist: artist,
                reason: reason,
                detail: detail,
                progress: reason == .transferring ? progress : nil,
                assetHash: expectedVersion
            )
        }

        if localAssetHash == nil {
            return readiness(.noLocalFile)
        }
        if let expectedVersion, isStoredOnWatch(trackID: trackID, assetHash: expectedVersion) {
            return readiness(.ready)
        }
        if let failure = transferTasks.failures.first(where: { $0.trackID == trackID }) {
            return readiness(failure.failureReason ?? .sendFailed, detail: failure.failureDetail)
        }
        if progress != nil || inFlightTasks[trackID] != nil {
            return readiness(.transferring)
        }
        if transferTasks.tasks.contains(where: { $0.trackID == trackID }) {
            return readiness(.awaitingConfirmation)
        }
        if persistedStoredState[trackID] != nil {
            // The watch holds a file for this track, but not this version.
            return readiness(.replacingVersion)
        }
        if sentTrackVersions[trackID] != nil {
            // We sent a version the watch no longer reports: deleted or
            // evicted there, or the receipt was never heard.
            return readiness(.evicted)
        }
        if !isPaired || !isWatchAppInstalled {
            return readiness(.watchUnavailable)
        }
        // Nothing queued, no failure on record, no version on the wire: the
        // track was never handed to the watch at all.
        return readiness(.notQueued)
    }

    // MARK: - Stale Transfers

    /// Cancels system file transfers that can no longer be the right file:
    /// the version is already confirmed, or a newer version is what this
    /// bridge intends to send. Their FIFO slots must not delay the queue.
    private func cancelStaleOutstandingTransfers(_ session: WCSession) {
        for transfer in session.outstandingFileTransfers {
            guard let manifest = WatchOfflineTransferManifest.fromTransferMetadata(transfer.file.metadata) else { continue }
            let trackID = manifest.track.id
            let confirmed = manifest.assetHash.map {
                isStoredOnWatch(trackID: trackID, assetHash: $0)
            } ?? false
            // A version the bridge no longer intends (the setting changed, or
            // a newer task was queued) is stale even when unconfirmed.
            let superseded = manifest.assetHash.flatMap { hash in
                sentTrackVersions[trackID].map { $0 != hash }
            } ?? false
            guard confirmed || superseded else { continue }
            transfer.cancel()
            cancelledTrackIDs.insert(trackID)
            activeFileTransfers[transfer.file.fileURL.lastPathComponent]?.cancel()
            activeFileTransfers[transfer.file.fileURL.lastPathComponent] = nil
            inFlightTasks.removeValue(forKey: trackID)
        }
    }

    // MARK: - Account Sync

    /// Syncs all signed-in accounts (stripping QQ refresh tokens), platform order, and Qishui signer URL.
    /// Pushes to iCloud (when enabled) and WatchConnectivity.
    @discardableResult
    public func syncAccountsToWatch(transfer explicitTransfer: WatchAccountTransfer? = nil) async throws -> Int {
        let transfer = try explicitTransfer ?? MusicAccountManager.shared.watchAccountTransfer()
        let bundle = WatchAccountCloudPayload(
            accounts: transfer.accounts,
            providerOrder: AggregateMode.shared.order,
            qishuiSignerURL: transfer.qishuiSignerURL,
            updatedAt: Date()
        ).sanitizedForWatch()

        // Mirror to iCloud Keychain + Private CloudKit when auto-sync is enabled
        // and the product allows cloud sync at all (GoCo does not).
        if CloudSyncEngine.shared.isEnabled, syncConfig.iCloudAutoSyncEnabled {
            Task {
                try? await CloudSyncEngine.shared.pushAccounts(bundle)
            }
        }

        guard WCSession.isSupported() else { throw WatchAccountSender.SyncError.unavailable }
        let session = WCSession.default
        guard session.activationState == .activated else {
            activate()
            throw WatchAccountSender.SyncError.connecting
        }
        refreshSessionFlags(session)
        guard session.isPaired, session.isWatchAppInstalled else {
            throw WatchAccountSender.SyncError.unavailable
        }

        let envelopeData = try WatchWireEnvelope.accountBundle(bundle).encoded()
        // Always update applicationContext under its own key so config edits never clobber unread accounts.
        do {
            try updateContext(envelopeData: envelopeData, forKey: Self.accountsContextKey, on: session)
        } catch {
            try? session.updateApplicationContext([
                Self.accountsContextKey: envelopeData,
                "updated_at": Date().timeIntervalSince1970,
            ])
        }

        if session.isReachable {
            do {
                let count = try await sendAccountPayload(envelopeData, expectedCount: bundle.accounts.count, on: session)
                lastAccountSyncDate = Date()
                lastSyncError = nil
                return count
            } catch WatchAccountSender.SyncError.rejected {
                // Retry once with legacy v1 WatchAccountTransfer format for older Watch builds.
                if let legacyData = try? transfer.encoded() {
                    let count = try await sendAccountPayload(legacyData, expectedCount: transfer.accounts.count, on: session)
                    lastAccountSyncDate = Date()
                    lastSyncError = nil
                    return count
                }
                lastSyncError = WatchAccountSender.SyncError.rejected.localizedDescription
                throw WatchAccountSender.SyncError.rejected
            } catch {
                // If reachability flickered mid-flight (common in Simulator), queue reliable userInfo delivery.
                session.transferUserInfo([Self.accountsContextKey: envelopeData])
                lastAccountSyncDate = Date()
                lastSyncError = nil
                return bundle.accounts.count
            }
        } else {
            // Queue reliable background delivery via transferUserInfo when Watch is paired but not foregrounded.
            session.transferUserInfo([Self.accountsContextKey: envelopeData])
            lastAccountSyncDate = Date()
            lastSyncError = nil
            return bundle.accounts.count
        }
    }

    private func sendAccountPayload(_ data: Data, expectedCount: Int, on session: WCSession) async throws -> Int {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
            session.sendMessageData(data) { reply in
                if let envelope = try? WatchWireEnvelope.decode(reply),
                   case .ack(let outcome) = envelope,
                   outcome.saved, outcome.accountCount == expectedCount {
                    continuation.resume(returning: outcome.accountCount)
                    return
                }
                if let outcome = try? JSONDecoder().decode(WatchAccountTransferReply.self, from: reply),
                   outcome.saved, outcome.accountCount == expectedCount {
                    continuation.resume(returning: outcome.accountCount)
                    return
                }
                continuation.resume(throwing: WatchAccountSender.SyncError.rejected)
            } errorHandler: { _ in
                continuation.resume(throwing: WatchAccountSender.SyncError.unreachable)
            }
        }
    }

    // MARK: - Sync Config & Pin List

    public func updateSyncConfig(_ mutate: (inout WatchOfflineSyncConfig) -> Void) {
        var next = syncConfig
        mutate(&next)
        next.updatedAt = Date()
        saveLocalConfig(next)
        Task { await pushSyncConfig(next) }
    }

    private func saveLocalConfig(_ config: WatchOfflineSyncConfig) {
        syncConfig = config
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.configDefaultsKey)
        }
    }

    public func pushSyncConfig(_ config: WatchOfflineSyncConfig) async {
        if CloudSyncEngine.shared.isEnabled, config.iCloudAutoSyncEnabled {
            try? await CloudSyncEngine.shared.pushOfflineSyncConfig(config)
            try? await CloudSyncEngine.shared.pushPinList(config.pinList)
        }
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        guard let data = try? WatchWireEnvelope.offlineSyncConfig(config).encoded() else { return }
        try? updateContext(envelopeData: data, forKey: Self.configContextKey, on: session)
        if session.isReachable {
            session.sendMessageData(data, replyHandler: nil, errorHandler: nil)
        }
    }

    // MARK: - Offline Audio Push (iPhone -> Watch via transferFile)

    public func startOfflineSyncPush() {
        offlinePushTask?.cancel()
        offlinePushTask = Task { [weak self] in
            await self?.runOfflineSyncPush()
        }
    }

    /// Cancels one transfer row. The task it belonged to leaves the queue
    /// too: a cancelled send is not something the next drain should restart.
    public func cancelTransfer(id: String) {
        let trackID = transfers.first { $0.id == id }?.trackID
        if let transfer = activeFileTransfers[id] {
            transfer.cancel()
            if let trackID { cancelledTrackIDs.insert(trackID) }
        }
        progressObservations[id]?.invalidate()
        progressObservations[id] = nil
        activeFileTransfers[id] = nil
        transfers.removeAll { $0.id == id }
        if let trackID {
            inFlightTasks.removeValue(forKey: trackID)
            transferTasks.remove(trackIDs: [trackID])
            watchFailures[trackID] = nil
            persistTransferTasks()
        }
    }

    /// Drops queued work for these tracks without explaining it as a failure.
    /// The row's own "空间不足" is enough; a cancelled task must not come
    /// back on the next drain.
    public func cancelQueuedTransfers(trackIDs: Set<Int>) {
        guard !trackIDs.isEmpty else { return }
        cancelledTrackIDs.formUnion(trackIDs)
        for id in transfers.filter({ trackIDs.contains($0.trackID) }).map(\.id) {
            activeFileTransfers[id]?.cancel()
            progressObservations[id]?.invalidate()
            progressObservations[id] = nil
            activeFileTransfers[id] = nil
            transfers.removeAll { $0.id == id }
        }
        inFlightTasks = inFlightTasks.filter { !trackIDs.contains($0.key) }
        transferTasks.remove(trackIDs: trackIDs)
        for trackID in trackIDs { watchFailures[trackID] = nil }
        persistTransferTasks()
    }

    /// A playlist was deleted on the iPhone. Only tasks that exist because
    /// of that playlist go; a track another playlist still wants stays queued.
    ///
    /// The intent table says which playlists want a track (a snapshot task
    /// carries only one of them), so it is what decides whether a task outlives
    /// the playlist that queued it.
    public func cancelQueuedTransfers(playlistID: Int) {
        var orphaned: Set<Int> = []
        for trackID in playlistIntent.keys where playlistIntent[trackID]?[playlistID] != nil {
            playlistIntent[trackID]?.removeValue(forKey: playlistID)
            if playlistIntent[trackID]?.isEmpty == true {
                playlistIntent[trackID] = nil
                orphaned.insert(trackID)
            }
        }
        persistPlaylistIntent()
        guard !orphaned.isEmpty else { return }
        let queued = Set(
            transferTasks.tasks.filter { orphaned.contains($0.trackID) }.map(\.trackID)
                + transferTasks.failures.filter { orphaned.contains($0.trackID) }.map(\.trackID)
        )
        guard !queued.isEmpty else { return }
        // A file already confirmed on the watch is not in flight to lose.
        let stored = queued.filter {
            isStoredOnWatch(trackID: $0, assetHash: sentTrackVersions[$0])
        }
        let toCancel = queued.subtracting(stored)
        guard !toCancel.isEmpty else { return }
        cancelQueuedTransfers(trackIDs: toCancel)
    }

    /// GoCo → watch: the playlist is gone from the iPhone. A queued
    /// `transferUserInfo` is the reliable channel; `applicationContext` would
    /// be overwritten by the next manifest push before the watch launched.
    public func sendPlaylistDeletion(playlistID: Int) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard let data = try? WatchWireEnvelope.playlistDeletion(
            WatchPlaylistDeletion(playlistID: playlistID)
        ).encoded() else { return }
        if session.activationState == .activated, session.isReachable {
            session.sendMessageData(data, replyHandler: nil) { _ in
                session.transferUserInfo([Self.legacyEnvelopeKey: data])
            }
        } else {
            session.transferUserInfo([Self.legacyEnvelopeKey: data])
        }
        sentPlaylistVersions.removeValue(forKey: playlistID)
        playlistStatuses.removeValue(forKey: playlistID)
    }

    /// The row says "手表空间不足": ask the watch to drop unpinned files (the
    /// resume point stays), then retry the tasks that failed for that reason
    /// once its fresh inventory shows the freed space.
    public func requestWatchCleanup() async {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let data = try? WatchWireEnvelope.offlineCleanupRequest(WatchOfflineCleanupRequest()).encoded()
        guard let data else { return }
        if session.isReachable {
            session.sendMessageData(data, replyHandler: nil, errorHandler: nil)
        } else {
            session.transferUserInfo([Self.legacyEnvelopeKey: data])
        }
        // The fresh inventory arrives asynchronously. Retrying against the
        // space figure we already hold would fail the pre-check again, so the
        // retry waits for the watch's next inventory, which the cleanup itself
        // sends once the files are gone.
        needsFreshInventoryBeforeRetry = true
    }

    /// The user pinned or unpinned a GoCo playlist. Re-derive the cache the
    /// enqueue path reads, and move tasks already waiting for that playlist
    /// into (or out of) the pinned band so the next drain honors the change.
    public func notePinnedPlaylistsChanged() async {
        await GoCoPinnedPlaylistCache.refresh()
        let pinned = GoCoPinnedPlaylistCache.ids
        for index in transferTasks.tasks.indices {
            guard let playlistID = transferTasks.tasks[index].playlistID,
                  transferTasks.tasks[index].priority < WatchPendingTransfer.Priority.userRequest
            else { continue }
            let isPinned = pinned.contains(playlistID)
            transferTasks.tasks[index].priority = isPinned
                ? WatchPendingTransfer.Priority.pinnedPlaylist
                : WatchPendingTransfer.Priority.playlist
        }
        persistTransferTasks()
        drainTransferQueue()
    }

    public func cancelAllTransfers() {
        offlinePushTask?.cancel()
        localPushTask?.cancel()
        cancelledTrackIDs.formUnion(transferTasks.tasks.map(\.trackID))
        cancelledTrackIDs.formUnion(inFlightTasks.keys)
        transferTasks.removeAll()
        persistTransferTasks()
        for (_, transfer) in activeFileTransfers {
            transfer.cancel()
        }
        inFlightTasks.removeAll()
        for (_, obs) in progressObservations {
            obs.invalidate()
        }
        progressObservations.removeAll()
        activeFileTransfers.removeAll()
        transfers.removeAll { !$0.isFinished }
        isPushingOfflineTracks = false
    }

    /// Puts every stored failure back in the queue at the priority it had.
    /// A failure the user has not asked to retry stays in the snapshot so it
    /// is still explained after a relaunch.
    public func retryFailedTransfers(trackIDs: Set<Int>? = nil) {
        retryFailedTransfers(trackIDs: trackIDs, only: nil)
    }

    /// Retries a subset: the row's own action (all failures) or the space
    /// cleanup, which only moves the tasks whose reason is `insufficientSpace`.
    func retryFailedTransfers(trackIDs: Set<Int>? = nil, only reason: WatchTrackReadinessReason?) {
        let selected = transferTasks.failures.filter { task in
            guard trackIDs?.contains(task.trackID) ?? true else { return false }
            return reason.map { task.failureReason == $0 } ?? true
        }
        guard !selected.isEmpty else { return }
        let ids = Set(selected.map(\.trackID))
        for trackID in ids {
            watchFailures[trackID] = nil
        }
        transferTasks.requeueFailures(only: ids)
        persistTransferTasks()
        drainTransferQueue()
    }

    /// Enqueue one track or playlist for the watch. A request for a track
    /// already queued replaces it: the newest intent (higher priority or a
    /// newer version) wins without sending the file twice.
    func enqueueTransfers(_ requests: [TransferRequest]) async {
        let pinnedPlaylists = GoCoPinnedPlaylistCache.ids
        var seen: Set<Int> = []
        for request in requests where seen.insert(request.track.id).inserted {
            let task = WatchPendingTransfer(
                track: request.track,
                playlistID: request.playlistID,
                playlistName: request.playlistName,
                encoding: syncConfig.qualityPolicy.transferEncoding.rawValue,
                // A pinned playlist outranks an ordinary one; a task the
                // caller marked as a user tap keeps its top band.
                priority: (request.playlistID.map { pinnedPlaylists.contains($0) } == true)
                    ? max(request.priority, WatchPendingTransfer.Priority.pinnedPlaylist)
                    : request.priority,
                failureReason: nil,
                failureDetail: nil
            )
            // The version is computed here, so the capacity pre-check and the
            // skip-if-confirmed below know it before the first drain.
            var stamped = task
            if let record = await LocalTrackLibrary.shared.record(for: task.trackID) {
                stamped.assetHash = watchVersionHash(forLocalAssetHash: record.contentHash)
            }
            // A fresh request overrides an earlier cancellation: "传到手表"
            // tapped after a cancel must send again, not be skipped.
            cancelledTrackIDs.remove(task.trackID)
            transferTasks.upsert(stamped)
            watchFailures[task.trackID] = nil
            // An already-confirmed version does not need another send.
            if let hash = stamped.assetHash, isStoredOnWatch(trackID: task.trackID, assetHash: hash) {
                transferTasks.remove(trackIDs: [task.trackID])
            }
            if let hash = stamped.assetHash {
                notePlaylistIntent(trackID: task.trackID, playlistID: request.playlistID,
                                   version: hash, audioNeeded: !isStoredOnWatch(trackID: task.trackID, assetHash: hash))
            }
        }
        persistTransferTasks()
        drainTransferQueue()
    }

    /// Which playlist(s) want a track's audio, read by the queue's promotion
    /// step; each entry carries the version wanted and whether the file is
    /// still missing on the watch.
    struct PlaylistIntent: Codable, Equatable, Sendable {
        var version: String
        var audioNeeded: Bool
    }

    /// `trackID -> playlistID -> what that playlist wants`, persisted with
    /// the task snapshot so a relaunch still knows which playlist an edit
    /// belongs to and which member's audio is already on the watch.
    private(set) var playlistIntent: [Int: [Int: PlaylistIntent]] = [:]

    private static let playlistIntentKey = "goco.playlistIntent"

    private func notePlaylistIntent(trackID: Int, playlistID: Int?, version: String, audioNeeded: Bool) {
        guard let playlistID else { return }
        var perPlaylist = playlistIntent[trackID] ?? [:]
        perPlaylist[playlistID] = PlaylistIntent(version: version, audioNeeded: audioNeeded)
        playlistIntent[trackID] = perPlaylist
        persistPlaylistIntent()
    }

    private func persistPlaylistIntent() {
        UserDefaults.standard.set(
            try? JSONEncoder().encode(playlistIntent),
            forKey: Self.playlistIntentKey
        )
    }

    private func loadPlaylistIntent() {
        guard let data = UserDefaults.standard.data(forKey: Self.playlistIntentKey),
              let decoded = try? JSONDecoder().decode([Int: [Int: PlaylistIntent]].self, from: data) else { return }
        playlistIntent = decoded
    }

    /// A member left a playlist: forget what that playlist wanted for it, and
    /// drop the queued task when no playlist still needs its audio.
    public func noteMemberRemoved(trackID: Int, from playlistID: Int) {
        forgetPlaylistIntent(trackID: trackID, playlistID: playlistID)
    }

    private func forgetPlaylistIntent(trackID: Int, playlistID: Int) {
        playlistIntent[trackID]?.removeValue(forKey: playlistID)
        if playlistIntent[trackID]?.isEmpty == true {
            playlistIntent[trackID] = nil
        }
        guard playlistIntent[trackID] == nil else { return }
        guard !isStoredOnWatch(
            trackID: trackID,
            assetHash: transferTasks.tasks.first(where: { $0.trackID == trackID })?.assetHash
                ?? sentTrackVersions[trackID]
        ) else {
            // Already stored: there is nothing in flight to stop, and the
            // watch may keep the file for another playlist or the checkpoint.
            return
        }
        guard transferTasks.tasks.contains(where: { $0.trackID == trackID }) else { return }
        cancelQueuedTransfers(trackIDs: [trackID])
    }

    /// The playlists edited since the last drain. The watch keeps them up to
    /// date at the next opportunity anyway; following an edit immediately is
    /// only right while the user is in the app, so a failed send leaves the
    /// change in `dirtyPlaylistIDs` for the next launch or foreground.
    @Published public private(set) var dirtyPlaylistIDs: Set<Int> = []

    private static let dirtyPlaylistsDefaultsKey = "goco.dirtyPlaylistIDs"

    public func markPlaylistDirty(_ playlistID: Int) {
        dirtyPlaylistIDs.insert(playlistID)
        UserDefaults.standard.set(
            dirtyPlaylistIDs.map(String.init).joined(separator: ","),
            forKey: Self.dirtyPlaylistsDefaultsKey
        )
    }

    public func markPlaylistClean(_ playlistID: Int) {
        dirtyPlaylistIDs.remove(playlistID)
        UserDefaults.standard.set(
            dirtyPlaylistIDs.map(String.init).joined(separator: ","),
            forKey: Self.dirtyPlaylistsDefaultsKey
        )
    }

    private func loadDirtyPlaylists() {
        guard let raw = UserDefaults.standard.string(forKey: Self.dirtyPlaylistsDefaultsKey), !raw.isEmpty else { return }
        dirtyPlaylistIDs = Set(raw.split(separator: ",").compactMap { Int($0) })
    }

    /// Foreground / launch catch-up: re-send every playlist edited while the
    /// watchers may not have been running. Audio is only queued where the
    /// intent table says a member's file is still missing.
    public func syncDirtyPlaylists() async {
        // Any playlist whose manifest reached the transfer queue is handed
        // over; each drain then completes in the background.
        drainTransferQueue()
        guard !dirtyPlaylistIDs.isEmpty else { return }
        let all = await GoCoPlaylistStore.shared.all()
        for playlist in all where dirtyPlaylistIDs.contains(playlist.id) {
            let version = await manifestForWatch(playlist).version
            // The watch's status already names this exact version: a queued
            // delivery that landed is no longer an edit to re-send.
            if pendingPlaylistVersions[playlist.id] == nil,
               lastAppliedPlaylistVersions[playlist.id] == version {
                markPlaylistClean(playlist.id)
                continue
            }
            // Still delivering: handing it over again would put two copies
            // into the system's queue. The mark stays for the status receipt.
            if handedOffPlaylistVersions[playlist.id] == version {
                continue
            }
            await pushPlaylistToWatch(playlist, includeAudio: true, catchUp: true)
            handedOffPlaylistVersions[playlist.id] = version
        }
        // A playlist deleted while dirty has no record left to send.
        for missing in dirtyPlaylistIDs.subtracting(Set(all.map(\.id))) {
            markPlaylistClean(missing)
        }
    }

    /// Send the imported library to the watch, one file per track. Tracks
    /// already confirmed with the same version are skipped by the queue.
    /// A selection joins the queue above what is already waiting; it never
    /// discards another playlist's pending work.
    public func pushLocalTracksToWatch(trackIDs: [Int]? = nil) {
        let requested = trackIDs
        localPushTask = Task { [weak self] in
            guard let self else { return }
            let records = await LocalTrackLibrary.shared.all()
            let selected = requested.map { ids in records.filter { ids.contains($0.track.id) } } ?? records
            let attribution = requested == nil ? String(localized: "本地导入") : nil
            await self.enqueueTransfers(selected.map { record in
                TransferRequest(
                    track: record.track,
                    playlistID: nil,
                    playlistName: attribution,
                    priority: WatchPendingTransfer.Priority.userRequest
                )
            })
        }
    }

    /// The tracks the watch may still need, so the iPhone's own cold-start
    /// sweep never deletes a file the watch would resume.
    public func watchKeepTrackIDs() -> Set<Int> {
        var keep = watchCheckpointTrackIDs
        keep.formUnion(transferTasks.tasks.map(\.trackID))
        keep.formUnion(transferTasks.failures.map(\.trackID))
        return keep
    }

    private func runOfflineSyncPush() async {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else {
            lastSyncError = WatchAccountSender.SyncError.unavailable.localizedDescription
            return
        }

        isPushingOfflineTracks = true
        lastSyncError = nil
        defer { isPushingOfflineTracks = false }

        var batch: [TransferRequest] = []
        var seenTrackIDs: Set<Int> = []

        func appendUnique(_ tracks: [Track], playlistID: Int?, playlistName: String?) {
            for track in tracks where seenTrackIDs.insert(track.id).inserted {
                batch.append(TransferRequest(
                    track: track,
                    playlistID: playlistID,
                    playlistName: playlistName,
                    priority: WatchPendingTransfer.Priority.playlist
                ))
            }
        }

        let pinList = syncConfig.pinList

        // 1. Pinned playlists
        for playlist in pinList.pinnedPlaylists {
            guard !Task.isCancelled else { return }
            if let tracks = try? await fetchTracks(for: playlist) {
                appendUnique(tracks, playlistID: playlist.id, playlistName: playlist.name)
            }
        }

        // 2. Liked songs playlist
        if pinList.includeLiked, !Task.isCancelled {
            if let likedPlaylist = AccountStore.shared.likedSongsPlaylist,
               let detail = try? await NeteaseAPI.playlistDetail(id: likedPlaylist.id) {
                appendUnique(detail.playlist.tracks, playlistID: likedPlaylist.id, playlistName: likedPlaylist.name)
            }
        }

        // 3. Recent Top 30
        if pinList.includeRecentTop30, !Task.isCancelled {
            await LocalPlaybackHistory.shared.load()
            let recent = Array(LocalPlaybackHistory.shared.tracks.prefix(30))
            appendUnique(recent, playlistID: nil, playlistName: "最近播放")
        }

        await enqueueTransfers(batch)
    }

    private func fetchTracks(for playlist: WatchPinnedPlaylist) async throws -> [Track] {
        if playlist.provider == .netease {
            return try await NeteaseAPI.playlistDetail(id: playlist.id).playlist.tracks
        }
        return try await MusicProviderContext.scope(playlist.provider) {
            try await NeteaseAPI.playlistDetail(id: playlist.id).playlist.tracks
        }
    }

    private func transferTrackBatch(_ batch: [TransferRequest]) async {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }

        isTransferBatchRunning = true
        isPushingOfflineTracks = true
        defer {
            isPushingOfflineTracks = false
            isTransferBatchRunning = false
            // A batch that started while this one ran has been waiting for
            // the flag; hand it the next turn.
            drainTransferQueue()
        }

        let targetQuality = preferredWatchOfflineQuality()

        for entry in batch {
            guard !Task.isCancelled else { return }
            let trackID = entry.track.id
            // The snapshot this batch was built from can be older than the
            // queue: a cancel (playlist delete, member removal, a row's own
            // cancel) must not be undone by a stale entry re-sending, and an
            // entry whose task another batch already took belongs to that
            // batch, not this one.
            //
            // A cancel also names the version it stopped. If the queued task
            // now carries a different version (a re-encode, or the stale-send
            // sweep cancelling an old file), the cancel does not apply to it.
            if cancelledTrackIDs.contains(trackID) {
                let queued = transferTasks.tasks.first { $0.trackID == trackID }
                let superseded = queued?.assetHash != nil
                    && queued?.assetHash != sentTrackVersions[trackID]
                if superseded {
                    cancelledTrackIDs.remove(trackID)
                } else {
                    continue
                }
            }
            // A track whose request was taken out of the queue belongs to
            // another batch now; only a track whose in-flight send the stale
            // snapshot missed is worth checking against the session.
            if !transferTasks.tasks.contains(where: { $0.trackID == trackID }),
               inFlightTasks[trackID] == nil, sentTrackVersions[trackID] == nil {
                continue
            }
            // The request this loop is acting on leaves the queue now; it
            // comes back (with its failure reason) if anything goes wrong.
            transferTasks.remove(trackIDs: [trackID])
            persistTransferTasks()
            do {
                // One file per track in flight at a time: a second tap while
                // the system is still carrying the first must not start a
                // duplicate transfer the watch would import twice.
                if hasTransferInFlight(for: trackID, session: session) {
                    // The in-flight send is already this task's version (or
                    // an older one the receipt path supersedes); a second file
                    // would make the watch import twice.
                    continue
                }
                let prepared = try await prepareTransfer(for: entry.track, quality: targetQuality)
                let fileURL = prepared.audioURL
                let size = prepared.byteCount
                guard size > 0 else {
                    prepared.cleanUp()
                    continue
                }
                // Capacity pre-check: the watch reported its free space, and
                // queued files have not taken theirs yet. A track that cannot
                // fit waits with a reason instead of failing on the watch
                // after a long Bluetooth send.
                if !WatchCapacityPrecheck.fits(
                    size,
                    in: watchInventory?.availableBytes,
                    queuedBytes: queuedPendingBytes(excluding: trackID)
                ) {
                    var failed = pendingTransfer(for: entry)
                    failed?.byteCount = size
                    failed?.failureReason = .insufficientSpace
                    failed?.failureDetail = "手表剩余空间约 \(Self.formatBytes(watchInventory?.availableBytes))，这首歌需要 \(Self.formatBytes(size))"
                    if let failed { transferTasks.recordFailure(failed) }
                    persistTransferTasks()
                    prepared.cleanUp()
                    // Re-checking against the inventory we already hold would
                    // fail again; only a fresh one can change the verdict. The
                    // watch sends it after it lands an import or finishes a
                    // cleanup, so nothing is asked of it here — the queue
                    // resumes when a new inventory arrives.
                    needsFreshInventoryBeforeRetry = true
                    continue
                }
                let lyrics = await fetchLyrics(for: entry.track)
                var originatesLocally = false
                if entry.track.platformSong == nil {
                    originatesLocally = await LocalTrackLibrary.shared.record(for: entry.track.id) != nil
                }
                // The version the watch must confirm. An imported file folds
                // the encoding into its library hash, which the playlist
                // manifest names too — the hash of the transcoded output
                // cannot be known before the transcode runs, so it can never
                // match a manifest the iPhone sent earlier. A platform track
                // has no such manifest-side version and keeps the output hash.
                let hash: String
                if originatesLocally, let record = await LocalTrackLibrary.shared.record(for: trackID) {
                    hash = watchVersionHash(forLocalAssetHash: record.assetHash)
                } else {
                    hash = prepared.versionHash
                }
                // Already confirmed at this exact version: leave the watch as is.
                if isStoredOnWatch(trackID: trackID, assetHash: hash) {
                    prepared.cleanUp()
                    continue
                }
                let manifest = WatchOfflineTransferManifest(
                    track: entry.track,
                    provider: entry.track.provider,
                    sourceName: originatesLocally ? LocalTrackSource.sourceName : entry.track.provider.rawValue,
                    assetHash: hash,
                    quality: targetQuality.rawValue,
                    format: prepared.format,
                    byteCount: size,
                    duration: prepared.duration > 0 ? prepared.duration : max(entry.track.duration, 1),
                    lyrics: lyrics,
                    // The watch cannot read an iPhone sandbox path; platform
                    // covers keep their CDN URL (the watch fetches it) and
                    // local covers travel as a 300×300 sidecar instead.
                    artworkURL: prepared.artworkURL == nil && !originatesLocally
                        ? entry.track.album.picUrl
                        : nil,
                    artworkName: prepared.artworkURL?.lastPathComponent,
                    playlistID: entry.playlistID,
                    playlistName: entry.playlistName,
                    isPinned: true
                )
                let metadata = try manifest.toTransferMetadata()
                let transfer = session.transferFile(fileURL, metadata: metadata)
                let sidecar: WatchOfflineArtworkSidecar? = prepared.artworkURL.map {
                    WatchOfflineArtworkSidecar(
                        trackID: entry.track.id,
                        sourceName: manifest.sourceName,
                        trackAssetHash: manifest.assetHash,
                        fileName: "artwork-\(entry.track.id)-\(UUID().uuidString).jpg",
                        byteCount: (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                    )
                }
                registerFileTransfer(
                    transfer,
                    track: entry.track,
                    assetHash: manifest.assetHash,
                    artworkSidecar: sidecar,
                    artworkFileURL: prepared.artworkURL,
                    session: session
                )
                // Remember what is on the wire so a system-level failure can
                // put this exact request back into the persisted queue.
                sentTrackVersions[trackID] = hash
                if var sent = pendingTransfer(for: entry, failure: .transferring) {
                    sent.byteCount = size
                    inFlightTasks[trackID] = sent
                    var queued = sent
                    queued.assetHash = hash
                    transferTasks.upsert(queued)
                    persistTransferTasks()
                }
                persistWatchState()
            } catch {
                var failed = pendingTransfer(for: entry, failure: .sendFailed)
                failed?.failureDetail = error.localizedDescription
                if let failed { transferTasks.recordFailure(failed) }
                persistTransferTasks()
                watchFailures[trackID] = error.localizedDescription
                let failedID = "failed-\(entry.track.id)-\(UUID().uuidString)"
                transfers.append(WatchOfflineTransferStatus(
                    id: failedID,
                    trackID: entry.track.id,
                    trackTitle: entry.track.name,
                    artist: entry.track.artistNames,
                    progress: 0,
                    isFinished: true,
                    errorMessage: error.localizedDescription
                ))
            }
        }
    }

    /// The task shape a batch entry turns into, at the band it was queued
    /// under. `nil` only when the track id cannot be represented.
    private func pendingTransfer(for entry: TransferRequest, failure: WatchTrackReadinessReason? = nil) -> WatchPendingTransfer? {
        let pinned = entry.playlistID.map { GoCoPinnedPlaylistCache.ids.contains($0) } ?? false
        let priority = max(
            entry.priority,
            pinned ? WatchPendingTransfer.Priority.pinnedPlaylist : WatchPendingTransfer.Priority.playlist
        )
        return WatchPendingTransfer(
            track: entry.track,
            playlistID: entry.playlistID,
            playlistName: entry.playlistName,
            encoding: syncConfig.qualityPolicy.transferEncoding.rawValue,
            priority: priority,
            queuedAt: Date(),
            failureReason: failure
        )
    }

    /// Bytes the queue is still waiting on, minus the track currently being
    /// checked: the watch has not taken them yet, so they must come out of
    /// the free space before the next track is admitted.
    private func queuedPendingBytes(excluding trackID: Int) -> Int64 {
        WatchCapacityPrecheck.pendingBytes(
            tasks: transferTasks.tasks,
            inFlight: inFlightTasks,
            excluding: trackID
        )
    }

    static func formatBytes(_ bytes: Int64?) -> String {
        guard let bytes else { return String(localized: "未知") }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func preferredWatchOfflineQuality() -> AudioQuality {
        switch syncConfig.qualityPolicy.offlineDownloadQuality {
        case .standard, .higher, .exhigh:
            return syncConfig.qualityPolicy.offlineDownloadQuality
        default:
            // Prefer cost-effective AAC/MP3 quality for Watch storage & Bluetooth transfer speed.
            return .higher
        }
    }

    private func fetchLyrics(for track: Track) async -> LyricResponse? {
        // An imported file has no platform lyric to ask for.
        guard track.platformSong != nil else { return nil }
        PlatformMusicAPI.shared.restore(track)
        let provider = track.provider
        if provider == .netease {
            return try? await MusicProviderContext.scope(.netease) {
                try await NeteaseAPI.lyric(id: track.id)
            }
        }
        return try? await MusicProviderContext.scope(provider) {
            try await PlatformMusicAPI.shared.lyric(id: track.id)
        }
    }

    /// Content identity of the file actually being transferred. An imported
    /// file keeps the hash computed at import; a platform song is hashed as
    /// it is streamed out of the prepared file.
    private func assetHash(for track: Track, fileURL: URL) async -> String? {
        if track.platformSong == nil,
           let record = await LocalTrackLibrary.shared.record(for: track.id) {
            return record.assetHash
        }
        return try? LocalAudioImporter.streamedContentHash(of: fileURL)
    }

    /// Downloads (when needed) and then preprocesses a track for the watch.
    ///
    /// `sourceURL` is the raw file — the library copy for an import, the
    /// downloaded platform file otherwise — and `prepared` is what is sent:
    /// AAC at the configured bitrate, or the original bytes for pass-through,
    /// with a 300×300 JPEG artwork beside it. Callers must delete a prepared
    /// transcoded file; pass-through returns `sourceURL` untouched.
    private struct PreparedTransfer {
        let sourceURL: URL
        let audioURL: URL
        let format: OfflineAudioFormat
        let byteCount: Int64
        let duration: TimeInterval
        let assetHash: String
        let versionHash: String
        let artworkURL: URL?

        func cleanUp() {
            guard audioURL != sourceURL else { return }
            try? FileManager.default.removeItem(at: audioURL)
            if let artworkURL { try? FileManager.default.removeItem(at: artworkURL) }
        }
    }

    private func stageSourceFile(for track: Track, quality: AudioQuality) async throws -> (URL, OfflineAudioFormat, TimeInterval) {
        // An imported song is its own source; it never touches a platform URL.
        if track.platformSong == nil,
           let record = await LocalTrackLibrary.shared.record(for: track.id) {
            let sourceURL = record.audioURL(in: LocalTrackLibrary.shared.directory)
            guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                throw PlaybackSourceResolver.LocalFileError()
            }
            let stagingRoot = FileManager.default.temporaryDirectory.appendingPathComponent("comusic-watch-xfer", isDirectory: true)
            try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            let dest = stagingRoot.appendingPathComponent("\(track.id)-\(UUID().uuidString).\(record.format.rawValue)")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            return (dest, record.format, record.duration > 0 ? record.duration : track.duration)
        }

        PlatformMusicAPI.shared.restore(track)
        let provider = track.provider
        let officialData: SongURLData?
        if provider == .netease {
            officialData = try? await MusicProviderContext.scope(.netease) {
                try await NeteaseAPI.preferredSongURL(
                    id: track.id,
                    quality: quality,
                    alwaysHighest: false
                )
            }
        } else {
            officialData = try? await MusicProviderContext.scope(provider) {
                try await PlatformMusicAPI.shared.songURLs(ids: [track.id], level: quality.rawValue).first
            }
        }

        let officialURL = officialData?.freeTrialInfo == nil
            ? officialData?.url.flatMap { track.playbackURL($0) }
            : nil

        let sourceURL: URL
        if let officialURL {
            sourceURL = officialURL
        } else if let unblocked = await UnblockResolver.resolve(track, quality: quality, purpose: .playback).source?.url {
            sourceURL = unblocked
        } else {
            let resolution = await PlaybackSourceResolver.resolve(track, purpose: .playback)
            guard let fallbackURL = resolution.url else {
                throw WatchAccountSender.SyncError.unavailable
            }
            sourceURL = fallbackURL
        }

        let stagingRoot = FileManager.default.temporaryDirectory.appendingPathComponent("comusic-watch-xfer", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        if sourceURL.isFileURL {
            let ext = sourceURL.pathExtension.lowercased()
            let format = OfflineAudioFormat(rawValue: ext) ?? .m4a
            let dest = stagingRoot.appendingPathComponent("\(track.id)-\(UUID().uuidString).\(format.rawValue)")
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            return (dest, format, track.duration)
        }

        let (tempURL, response) = try await URLSession.shared.download(from: sourceURL)
        let format = inferFormat(from: sourceURL, response: response)
        let dest = stagingRoot.appendingPathComponent("\(track.id)-\(UUID().uuidString).\(format.rawValue)")
        if FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.moveItem(at: tempURL, to: dest)
        return (dest, format, track.duration)
    }

    /// Applies the transfer encoding to whatever `stageSourceFile` produced.
    ///
    /// The raw library file is never modified: an imported FLAC stays on the
    /// iPhone for local playback, and only a transcoded copy goes to the
    /// watch. The `versionHash` folds the encoding into the identity, so
    /// switching 256k → 128k reads as a new version and the watch overwrites
    /// rather than claiming "already on the watch".
    private func prepareTransfer(for track: Track, quality: AudioQuality) async throws -> PreparedTransfer {
        let (sourceURL, format, duration) = try await stageSourceFile(for: track, quality: quality)
        let stagingRoot = FileManager.default.temporaryDirectory.appendingPathComponent("comusic-watch-xfer", isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        WatchTransferPreprocessor.cleanUpStaleArtifacts(in: stagingRoot)
        let artworkSource: URL?
        if track.platformSong == nil,
           let record = await LocalTrackLibrary.shared.record(for: track.id) {
            artworkSource = record.artworkURL(in: LocalTrackLibrary.shared.directory)
        } else {
            artworkSource = nil
        }
        let prepared: WatchTransferPreprocessor.Prepared
        do {
            prepared = try await WatchTransferPreprocessor.prepare(
                sourceURL: sourceURL,
                encoding: syncConfig.qualityPolicy.transferEncoding,
                artworkURL: artworkSource,
                outputDirectory: stagingRoot.appendingPathComponent("prepared", isDirectory: true)
            )
        } catch {
            // A failed transcode on a platform download still leaves a
            // playable file; fall back to the original rather than losing
            // the transfer entirely.
            try? FileManager.default.removeItem(at: sourceURL)
            throw error
        }
        if prepared.isTranscoded {
            // The raw platform download is no longer needed.
            try? FileManager.default.removeItem(at: sourceURL)
        }
        return PreparedTransfer(
            sourceURL: prepared.isTranscoded ? prepared.audioURL : sourceURL,
            audioURL: prepared.audioURL,
            format: prepared.format,
            byteCount: prepared.byteCount,
            duration: prepared.duration > 0 ? prepared.duration : duration,
            assetHash: prepared.assetHash,
            versionHash: prepared.versionHash,
            artworkURL: prepared.artworkURL
        )
    }

    private func inferFormat(from url: URL, response: URLResponse) -> OfflineAudioFormat {
        let ext = url.pathExtension.lowercased()
        if let format = OfflineAudioFormat(rawValue: ext) { return format }
        if let mime = response.mimeType?.lowercased() {
            if mime.contains("mp4") || mime.contains("m4a") || mime.contains("aac") { return .m4a }
            if mime.contains("flac") { return .flac }
        }
        return .mp3
    }

    /// `artworkSidecar` trades the single-file WCSession limit for a cover:
    /// the audio file is registered normally, then a second file carries the
    /// 300×300 JPEG with a small descriptor the watch stores beside the
    /// track. A cover failure never delays the audio.
    private func registerFileTransfer(
        _ transfer: WCSessionFileTransfer,
        track: Track,
        assetHash: String? = nil,
        artworkSidecar: WatchOfflineArtworkSidecar? = nil,
        artworkFileURL: URL? = nil,
        session: WCSession? = nil
    ) {
        let transferID = transfer.file.fileURL.lastPathComponent
        activeFileTransfers[transferID] = transfer
        let status = WatchOfflineTransferStatus(
            id: transferID,
            trackID: track.id,
            trackTitle: track.name,
            artist: track.artistNames,
            assetHash: assetHash,
            progress: transfer.progress.fractionCompleted,
            isFinished: !transfer.isTransferring,
            // A fresh transfer replaces any older confirmation for this file.
            isStored: false,
            errorMessage: nil
        )
        watchFailures[track.id] = nil
        transfers.removeAll { $0.id == transferID }
        transfers.insert(status, at: 0)

        let obs = transfer.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            Task { @MainActor [weak self] in
                guard let self, let index = self.transfers.firstIndex(where: { $0.id == transferID }) else { return }
                self.transfers[index].progress = fraction
            }
        }
        progressObservations[transferID] = obs

        if let artworkSidecar, let artworkFileURL, let session {
            sendArtworkSidecar(artworkSidecar, from: artworkFileURL, session: session)
        }
    }

    /// Sends the 300×300 JPEG as its own tiny `transferFile`. The watch files
    /// it under `artwork/` and only shows it once the audio import succeeded,
    /// so an orphan cover can never make a missing track look ready.
    private func sendArtworkSidecar(_ sidecar: WatchOfflineArtworkSidecar, from url: URL, session: WCSession) {
        let exported = FileManager.default.temporaryDirectory
            .appendingPathComponent("comusic-watch-xfer", isDirectory: true)
            .appendingPathComponent("artwork-\(sidecar.trackID)-\(UUID().uuidString).jpg")
        do {
            try FileManager.default.createDirectory(
                at: exported.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            try FileManager.default.copyItem(at: url, to: exported)
            let metadata = try sidecar.toTransferMetadata()
            _ = session.transferFile(exported, metadata: metadata)
        } catch {
            try? FileManager.default.removeItem(at: exported)
        }
    }

    /// Whether the system is already carrying (or the bridge already started)
    /// a transfer for this track, with or without a matching manifest.
    private func hasTransferInFlight(for trackID: Int, session: WCSession) -> Bool {
        if transfers.contains(where: { $0.trackID == trackID && !$0.isFinished && $0.errorMessage == nil }) {
            return true
        }
        if activeFileTransfers.isEmpty == false,
           activeFileTransfers.values.contains(where: {
               WatchOfflineTransferManifest.fromTransferMetadata($0.file.metadata)?.track.id == trackID
           }) {
            return true
        }
        return session.outstandingFileTransfers.contains {
            WatchOfflineTransferManifest.fromTransferMetadata($0.file.metadata)?.track.id == trackID
        }
    }

    /// Starts the most recent queued push batch. A batch the user asked to
    /// cancel is dropped, not resumed.
    /// Runs the persisted queue in priority order. The watch-facing loop is
    /// serial, so one drain at a time is enough; a drain requested while one
    /// of the same queue is still working is a no-op.
    private func drainTransferQueue() {
        let ordered = transferTasks.ordered
        // Every task left is waiting for room the inventory we hold says it
        // does not have. Re-running it now would only fail it again; the next
        // inventory (the watch's reply after a cleanup or an import) clears
        // the flag and resumes the queue.
        if needsFreshInventoryBeforeRetry, !ordered.isEmpty {
            let failures = transferTasks.failures
            let waitingForSpace = ordered.allSatisfy { task in
                failures.contains { $0.trackID == task.trackID && $0.failureReason == .insufficientSpace }
            }
            if waitingForSpace { return }
        }
        guard !ordered.isEmpty else { return }
        guard !isPushingOfflineTracks, !isTransferBatchRunning else { return }
        startTransferBatch(ordered.map { task in
            TransferRequest(
                track: task.track,
                playlistID: task.playlistID,
                playlistName: task.playlistName,
                priority: task.priority
            )
        })
    }

    /// Runs `batch` only after any batch still winding down has returned.
    /// Cancelling a task suspends it where it awaits, so the old batch can
    /// still be mid-send; starting the new one there would double-send.
    private func startTransferBatch(_ batch: [TransferRequest]) {
        offlinePushTask = Task { [weak self] in
            guard let self else { return }
            await self.waitForRunningBatch()
            guard !Task.isCancelled else { return }
            await self.transferTrackBatch(batch)
        }
    }

    /// Suspends until no batch is winding down. A cancelled batch resumes
    /// where it awaits (a transfer's preparation, a send), so its flag can
    /// still be set while the next batch is about to start. Sleeping (not
    /// bare yielding) keeps the main actor free while that batch finishes.
    private func waitForRunningBatch() async {
        while isTransferBatchRunning, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(120))
        }
    }

    private func reconcileOutstandingTransfers(_ session: WCSession) {
        for transfer in session.outstandingFileTransfers {
            let id = transfer.file.fileURL.lastPathComponent
            guard activeFileTransfers[id] == nil else { continue }
            if let manifest = WatchOfflineTransferManifest.fromTransferMetadata(transfer.file.metadata) {
                registerFileTransfer(transfer, track: manifest.track, assetHash: manifest.assetHash)
            }
        }
    }

    // MARK: - PlayerService Subscription & Remote State Push

    private func subscribeToPlayerIfNeeded() {
        guard !isObservingPlayer else { return }
        isObservingPlayer = true
        let player = PlayerService.shared

        let structuralChanges = Publishers.MergeMany([
            player.$currentTrack.map { _ in () }.eraseToAnyPublisher(),
            player.$isPlaying.map { _ in () }.eraseToAnyPublisher(),
            player.$isBuffering.map { _ in () }.eraseToAnyPublisher(),
            player.$duration.map { _ in () }.eraseToAnyPublisher(),
            player.$queue.map { _ in () }.eraseToAnyPublisher(),
            player.$shuffledQueue.map { _ in () }.eraseToAnyPublisher(),
            player.$currentIndex.map { _ in () }.eraseToAnyPublisher(),
            player.$repeatMode.map { _ in () }.eraseToAnyPublisher(),
            player.$shuffleEnabled.map { _ in () }.eraseToAnyPublisher(),
            player.$volume.map { _ in () }.eraseToAnyPublisher(),
            AccountStore.shared.$likedTrackIDs.map { _ in () }.eraseToAnyPublisher(),
        ])

        structuralChanges
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.pushRemotePlaybackState(force: true)
            }
            .store(in: &playerSubscriptions)

        player.clock.$progress
            .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in
                self?.pushRemotePlaybackState(force: false)
            }
            .store(in: &playerSubscriptions)
    }

    public func currentRemotePlaybackState() -> WatchRemotePlaybackState {
        let player = PlayerService.shared
        let activeQueue = player.shuffleEnabled && !player.shuffledQueue.isEmpty ? player.shuffledQueue : player.queue
        let capped = WatchRemotePlaybackState.cappedWindow(queue: activeQueue, currentIndex: player.currentIndex)
        let isFav = player.currentTrack.map { AccountStore.shared.isLiked($0.id) } ?? false
        return WatchRemotePlaybackState(
            currentTrack: player.currentTrack,
            queue: capped.tracks,
            currentIndex: capped.relativeIndex,
            queueWindowOffset: capped.offset,
            isPlaying: player.isPlaying,
            isBuffering: player.isBuffering,
            elapsed: player.progress,
            duration: player.duration,
            volume: player.volume,
            isFavorite: isFav,
            repeatMode: player.repeatMode,
            isShuffled: player.shuffleEnabled,
            updatedAt: Date()
        ).fittingPayload()
    }

    public func pushRemotePlaybackState(force: Bool = false) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        guard session.isReachable else { return }
        let now = Date()
        if !force, now.timeIntervalSince(lastStatePushDate) < 0.9 { return }
        lastStatePushDate = now

        let state = currentRemotePlaybackState()
        guard let data = try? WatchWireEnvelope.remoteState(state).encoded() else { return }
        session.sendMessageData(data, replyHandler: nil, errorHandler: nil)
    }

    // MARK: - Incoming Watch Envelope Handling

    private func handleIncomingEnvelopeData(_ data: Data) async -> Data? {
        guard let envelope = try? WatchWireEnvelope.decode(data) else { return nil }
        switch envelope {
        case .remoteCommand(let command):
            await executeRemoteCommand(command)
            let state = currentRemotePlaybackState()
            return try? WatchWireEnvelope.remoteState(state).encoded()

        case .customUnblockRequest(let request):
            let response = await resolveCustomUnblock(request)
            return try? WatchWireEnvelope.customUnblockResponse(response).encoded()

        case .syncRequest:
            if let transfer = try? MusicAccountManager.shared.watchAccountTransfer() {
                let bundle = WatchAccountCloudPayload(
                    accounts: transfer.accounts,
                    providerOrder: AggregateMode.shared.order,
                    qishuiSignerURL: transfer.qishuiSignerURL
                ).sanitizedForWatch()
                return try? WatchWireEnvelope.accountBundle(bundle).encoded()
            }
            return try? WatchWireEnvelope.ack(.init(accountCount: 0, saved: false)).encoded()

        case .offlineSyncConfig(let incoming):
            if incoming.updatedAt > syncConfig.updatedAt {
                saveLocalConfig(incoming)
            }
            return try? WatchWireEnvelope.ack(.init(accountCount: 0, saved: true)).encoded()

        case .offlineReceipt(let receipt):
            applyWatchReceipt(receipt)
            mayRetrySpaceFailures()
            return nil

        case .offlineInventory(let summary):
            watchInventory = summary
            reconcileStoredState(with: summary)
            // A verdict made against an older free-space figure is stale now;
            // the tasks held back by it get their turn again.
            mayRetrySpaceFailures()
            return nil

        case .offlineTransferState(let state):
            applyOfflineTransferState(state)
            return nil

        case .playlistStatus(let statuses):
            applyPlaylistStatuses(statuses)
            return nil

        // The watch never sends these back; a cleanup request it echoes is
        // not ours to run.
        case .accountTransfer, .accountBundle, .remoteState, .offlineManifest,
             .customUnblockResponse, .ack, .playlistManifest, .offlineCleanupRequest,
             .playlistDeletion:
            return nil
        }
    }

    /// The watch answered with a fresh readiness report. A status older than
    /// one already applied cannot take the count back.
    private func applyPlaylistStatuses(_ statuses: [WatchPlaylistStatus]) {
        for status in statuses {
            if let known = playlistStatuses[status.playlistID], known.updatedAt > status.updatedAt {
                continue
            }
            playlistStatuses[status.playlistID] = status
            // Applied: neither an edit is waiting to travel nor a handover
            // still pending.
            handedOffPlaylistVersions.removeValue(forKey: status.playlistID)
            lastAppliedPlaylistVersions[status.playlistID] = status.version
            if pendingPlaylistVersions[status.playlistID] == status.version {
                pendingPlaylistVersions.removeValue(forKey: status.playlistID)
            }
            // A durable answer (queued or live) clears a dirty mark even
            // when the app that sent it is no longer reachable.
            if status.version >= (sentPlaylistVersions[status.playlistID] ?? 0) {
                markPlaylistClean(status.playlistID)
            }
        }
    }

    /// Maps the watch's machine-readable failure to the row explanation.
    private static func readinessReason(forFailureKind kind: WatchOfflineReceipt.FailureKind?) -> WatchTrackReadinessReason {
        switch kind {
        case .insufficientSpace: return .insufficientSpace
        case .unreadable: return .watchFailed
        case .other, nil: return .watchFailed
        }
    }

    /// The watch's whole offline story: the files it holds and the resume
    /// point it names. Membership is kept even for a file adopted without a
    /// hash, so the iPhone's sweep keep-set and home counts are right.
    private func applyOfflineTransferState(_ state: WatchWireEnvelope.WatchOfflineTransferState) {
        watchStoredTrackIDs = state.storedTrackIDs
        watchCheckpointTrackIDs = state.checkpointTrackIDs
        persistWatchState()
    }

    /// Sends one playlist's ordered membership to the watch.
    ///
    /// A manifest that fits one wire payload rides `transferUserInfo` (the
    /// only channel for a GoCo→watch payload that is not a file) and is also
    /// mirrored into `applicationContext`, which keeps the newest manifest
    /// until the watch app next launches. A larger manifest goes as a file:
    /// the wire ceiling would otherwise cut its tail, and the file channel
    /// carries the whole ordered list. Audio files are sent separately, so the
    /// watch may see either first and reconciles readiness by track id.
    public func sendPlaylistManifest(_ manifest: WatchPlaylistManifest, markDelivered: Bool = true) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        let payload: Data?
        if let encoded = try? WatchWireEnvelope.playlistManifest(manifest).encoded() {
            payload = encoded
        } else {
            payload = nil
        }
        if let payload, payload.count <= Self.manifestFileThresholdBytes {
            // Merge, never replace: the context also carries the watch's
            // accounts and its sync config, which must not be erased by a
            // manifest push.
            var context = session.applicationContext
            context[Self.playlistContextKey] = payload
            try? session.updateApplicationContext(context)
            if session.activationState == .activated, session.isReachable {
                session.sendMessageData(payload, replyHandler: nil) { _ in
                    session.transferUserInfo([Self.playlistContextKey: payload])
                }
            } else {
                session.transferUserInfo([Self.playlistContextKey: payload])
            }
        } else {
            sendPlaylistFile(manifest, session: session)
        }
        sentPlaylistVersions[manifest.playlistID] = manifest.version
        // A fresh version replaces whatever handover was pending before.
        pendingPlaylistVersions[manifest.playlistID] = manifest.version
        handedOffPlaylistVersions.removeValue(forKey: manifest.playlistID)
        // A queued delivery is not a promise the watch applied it (it may
        // never launch), so the edit stays dirty and the next foreground or
        // launch re-sends it; only a reachable send clears the mark. Even a
        // reachable send is not proof the applicationContext is not needed:
        // a dirty mark is cleared when the watch's own status names the
        // version (`applyPlaylistStatuses`), which is the only real receipt.
        if markDelivered, session.isReachable {
            markPlaylistClean(manifest.playlistID)
        } else {
            markPlaylistDirty(manifest.playlistID)
        }
    }

    /// A manifest payload above this size travels as a file. The system caps
    /// `sendMessageData`/`transferUserInfo` at 60 KB and the envelope adds
    /// some framing; staying well below leaves room for the watch's reply.
    private static let manifestFileThresholdBytes = 48_000

    private func sendPlaylistFile(_ manifest: WatchPlaylistManifest, session: WCSession) {
        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("comusic-watch-xfer", isDirectory: true)
            .appendingPathComponent("playlists", isDirectory: true)
        let envelope = WatchPlaylistFileEnvelope(manifest: manifest)
        do {
            let url = try envelope.stage(manifest, in: stagingRoot)
            let metadata = try envelope.toTransferMetadata()
            _ = session.transferFile(url, metadata: metadata)
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    /// Recomputes member hashes and titles from the library before sending,
    /// pushes the manifest, then asks for each member's audio. Tracks already
    /// stored at this hash are skipped by `transferTrackBatch`, so an
    /// unchanged playlist costs one manifest and no file traffic.
    /// `includeAudio: false` is the follow-the-edit path (a reorder, a rename,
    /// a removal): the membership travels, but no file is queued — every
    /// member that needs audio is already queued or stored from the first
    /// send. The user's explicit "传到手表" passes `true`.
    public func pushPlaylistToWatch(_ playlist: GoCoPlaylist, includeAudio: Bool = true, catchUp: Bool = false) async {
        let refreshed = await refreshedPlaylist(playlist)
        // The whole ordered list, not the wire-sized prefix: a long playlist
        // travels as a file rather than losing its tail.
        let manifest = WatchPlaylistManifest.complete(playlist: refreshed)
        sendPlaylistManifest(manifest)
        guard includeAudio else { return }
        let records = await LocalTrackLibrary.shared.all()
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let requests = refreshed.members.compactMap { member -> TransferRequest? in
            guard let record = byID[member.trackID] else { return nil }
            // Foreground/launch catch-up only queues what the intent table
            // still marks missing and what no queue entry already carries:
            // a file queued this launch needs no second task, and a version
            // that changed since (re-import, re-encode) is one the watch
            // does not have even if the old intent said it did.
            if catchUp {
                let hash = watchVersionHash(forLocalAssetHash: record.contentHash)
                if transferTasks.tasks.contains(where: { $0.trackID == member.trackID && $0.assetHash == hash }) {
                    return nil
                }
                if let wanted = playlistIntent[member.trackID]?[playlist.id],
                   !wanted.audioNeeded, wanted.version == hash {
                    return nil
                }
            }
            return TransferRequest(
                track: record.track,
                playlistID: playlist.id,
                playlistName: playlist.name,
                priority: WatchPendingTransfer.Priority.userRequest
            )
        }
        await enqueueTransfers(requests)
    }

    /// The playlist as the watch must see it: member hashes folded with the
    /// transfer encoding, so the manifest and the audio transfer name the
    /// same version, and titles refreshed from the library.
    public func manifestForWatch(_ playlist: GoCoPlaylist) async -> WatchPlaylistManifest {
        WatchPlaylistManifest.complete(playlist: await refreshedPlaylist(playlist))
    }

    private func refreshedPlaylist(_ playlist: GoCoPlaylist) async -> GoCoPlaylist {
        let records = await LocalTrackLibrary.shared.all()
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        var refreshed = playlist
        refreshed.members = GoCoPlaylistStore.refreshedMembers(playlist.members, records: byID)
        // The manifest must name the same version the audio transfer does.
        // For an imported file that version folds the transfer encoding into
        // the library hash, so both sides can compute it before the transcode.
        refreshed.members = refreshed.members.map { member in
            guard member.provider == nil, let record = byID[member.trackID] else { return member }
            return GoCoPlaylistMember(
                trackID: member.trackID,
                provider: nil,
                assetHash: watchVersionHash(forLocalAssetHash: record.assetHash),
                title: member.title,
                artistNames: member.artistNames
            )
        }
        return refreshed
    }

    /// A receipt is the watch saying the file is really stored and playable;
    /// only then may a transfer read as "已在手表".
    ///
    /// Receipts can arrive late or out of order, so the stored state of a
    /// track only moves forward: an older `storedAt`, or a stored receipt for
    /// a different file version than the one last confirmed (the user may
    /// have re-tagged and re-sent the file), changes nothing.
    private func applyWatchReceipt(_ receipt: WatchOfflineReceipt) {
        let trackID = receipt.trackID
        let knownDate = storedStateDates[trackID] ?? lastInventoryDate
        guard receipt.storedAt >= knownDate else { return }
        switch receipt.status {
        case .stored:
            // The receipt names the exact file version the watch stored. A
            // hash-less receipt (an older watch build) cannot vouch for a
            // version this sender named: adopting it would mark a newer
            // transfer as stored without any evidence.
            if receipt.assetHash == nil, inFlightTasks[trackID] != nil || sentTrackVersions[trackID] != nil {
                return
            }
            watchFailures[trackID] = nil
            for index in transfers.indices where transfers[index].trackID == trackID {
                if let hash = receipt.assetHash, let own = transfers[index].assetHash, hash != own {
                    continue
                }
                transfers[index].isStored = true
                transfers[index].progress = 1
                transfers[index].isFinished = true
            }
            inFlightTasks.removeValue(forKey: trackID)
            transferTasks.remove(trackIDs: [trackID])
            persistedStoredState[trackID] = receipt.assetHash
            watchStoredTrackIDs.insert(trackID)
            if let hash = receipt.assetHash, !hash.isEmpty {
                sentTrackVersions[trackID] = hash
                if var perPlaylist = playlistIntent[trackID] {
                    for (playlistID, wanted) in perPlaylist where wanted.version == hash {
                        perPlaylist[playlistID]?.audioNeeded = false
                    }
                    playlistIntent[trackID] = perPlaylist
                    persistPlaylistIntent()
                }
            }
            persistTransferTasks()
        case .failed:
            watchFailures[trackID] = receipt.failureReason ?? String(localized: "手表未能保存")
            if var failed = inFlightTasks.removeValue(forKey: trackID) ?? transferTasks.tasks.first(where: { $0.trackID == trackID }) {
                failed.assetHash = receipt.assetHash ?? failed.assetHash
                failed.failureReason = Self.readinessReason(forFailureKind: receipt.failureKind)
                failed.failureDetail = receipt.failureReason
                failed.byteCount = receipt.byteCount > 0 ? receipt.byteCount : failed.byteCount
                transferTasks.recordFailure(failed)
                persistTransferTasks()
            }
            // A file the watch stored earlier is removed by its import to make
            // room; confirmation is checked again from the inventory, so the
            // older version is not still claimed as "已在手表".
            persistedStoredState[trackID] = nil
            watchStoredTrackIDs.remove(trackID)
            storedStateDates[trackID] = receipt.storedAt
            persistWatchState()
        }
        storedStateDates[trackID] = receipt.storedAt
        persistStoredState()
        // The user (or an auto-sync) may have asked again while this failure
        // was on its way; the retry path was blocked by the in-flight send.
        drainTransferQueue()
    }

    /// The inventory is the watch's own view of what it can play: the
    /// authoritative list of stored files. Hashes it no longer reports are
    /// gone from the watch (they may have been deleted there, or evicted by
    /// its storage limit), so "已在手表" must not keep claiming them.
    private func reconcileStoredState(with summary: WatchOfflineInventorySummary) {
        // An inventory older than the one already applied is a snapshot from
        // before a newer receipt or a deletion; it cannot take state back.
        guard summary.updatedAt >= lastInventoryDate else { return }
        lastInventoryDate = summary.updatedAt
        let stored = summary.storedHashes
        watchStoredTrackIDs = summary.storedTrackIDs
        persistWatchState()
        for (trackID, hash) in stored {
            // A receipt that arrived after this snapshot was taken named a
            // newer version; a queued inventory must not undo it.
            if let date = storedStateDates[trackID], date > summary.updatedAt {
                continue
            }
            // `""` means the watch holds the track with no known version.
            persistedStoredState[trackID] = hash.isEmpty ? "" : hash
            storedStateDates[trackID] = summary.updatedAt
        }
        for trackID in persistedStoredState.keys where stored[trackID] == nil {
            // A receipt newer than this snapshot said the track is there,
            // even though the snapshot predates its arrival.
            if let date = storedStateDates[trackID], date > summary.updatedAt { continue }
            persistedStoredState.removeValue(forKey: trackID)
            storedStateDates.removeValue(forKey: trackID)
        }
        for index in transfers.indices {
            let trackID = transfers[index].trackID
            guard let storedHash = stored[trackID],
                  storedStateDates[trackID] ?? .distantPast <= summary.updatedAt else {
                // Not on the watch (deleted there or evicted): this row is no
                // longer confirmed, so a re-push is not skipped.
                transfers[index].isStored = false
                continue
            }
            if let own = transfers[index].assetHash {
                // A known hash needs the exact stored version; `""` (stored
                // without a hash) cannot confirm it.
                transfers[index].isStored = own == storedHash
            } else {
                // The sender has no hash either: presence is all there is.
                transfers[index].isStored = true
            }
        }
        persistStoredState()
    }

    private func persistStoredState() {
        let snapshot = persistedStoredState
        UserDefaults.standard.set(try? JSONEncoder().encode(snapshot), forKey: Self.storedStateKey)
        UserDefaults.standard.set(
            try? JSONEncoder().encode(storedStateDates),
            forKey: Self.storedStateDatesKey
        )
        UserDefaults.standard.set(lastInventoryDate, forKey: Self.lastInventoryDateKey)
    }

    private func loadStoredState() {
        if let data = UserDefaults.standard.data(forKey: Self.storedStateDatesKey),
           let dates = try? JSONDecoder().decode([Int: Date].self, from: data) {
            storedStateDates = dates
        }
        if let last = UserDefaults.standard.object(forKey: Self.lastInventoryDateKey) as? Date {
            lastInventoryDate = last
        }
        guard let data = UserDefaults.standard.data(forKey: Self.storedStateKey),
              let snapshot = try? JSONDecoder().decode([Int: String?].self, from: data) else { return }
        persistedStoredState = snapshot
    }

    private func executeRemoteCommand(_ command: WatchRemoteCommand) async {
        let player = PlayerService.shared
        switch command {
        case .play:
            if !player.isPlaying { player.togglePlayPause() }
        case .pause:
            player.pause()
        case .togglePlayPause:
            player.togglePlayPause()
        case .next:
            player.next()
        case .previous:
            player.previous()
        case .seek(let seconds):
            player.seek(to: seconds)
        case .setVolume(let volume):
            player.volume = min(max(volume, 0), 1)
        case .toggleFavorite(let trackID, let desired):
            let currentlyLiked = AccountStore.shared.isLiked(trackID)
            if currentlyLiked != desired {
                await AccountStore.shared.toggleLike(trackID: trackID)
            }
        case .jumpToQueueIndex(let index):
            let activeQueue = player.shuffleEnabled && !player.shuffledQueue.isEmpty ? player.shuffledQueue : player.queue
            if activeQueue.indices.contains(index) {
                player.jumpTo(activeQueue[index])
            }
        case .playTracks(let tracks, let startIndex):
            guard !tracks.isEmpty else { return }
            let startTrack = tracks.indices.contains(startIndex) ? tracks[startIndex] : tracks[0]
            player.play(tracks: tracks, source: .none, startAt: startTrack)
        case .setRepeatMode(let mode):
            player.repeatMode = mode
        case .setShuffle(let enabled):
            if player.shuffleEnabled != enabled {
                player.toggleShuffle()
            }
        case .requestStateSnapshot:
            break
        case .handoffToIPhone(let tracks, let startIndex):
            // The watch had no playable copy; the iPhone plays it instead of
            // the watch showing "还没有传到手表".
            guard !tracks.isEmpty else { return }
            let startTrack = tracks.indices.contains(startIndex) ? tracks[startIndex] : tracks[0]
            player.play(tracks: tracks, source: .none, startAt: startTrack)
        }
    }

    private func resolveCustomUnblock(_ request: WatchCustomUnblockRequest) async -> WatchCustomUnblockResponse {
        #if canImport(JavaScriptCore)
        let source = CustomUnblockSource()
        guard await source.isAvailable() else {
            return WatchCustomUnblockResponse(
                requestID: request.requestID,
                streamURL: nil,
                errorMessage: "iPhone 未启用自定义音源。"
            )
        }
        do {
            let query = UnblockQuery(track: request.track)
            if let stream = try await source.resolve(query, quality: request.quality) {
                return WatchCustomUnblockResponse(
                    requestID: request.requestID,
                    streamURL: stream.url,
                    quality: stream.quality,
                    bitrate: stream.bitrate,
                    sourceName: stream.title ?? AudioSourceID.custom.displayName,
                    errorMessage: nil
                )
            }
            return WatchCustomUnblockResponse(
                requestID: request.requestID,
                streamURL: nil,
                errorMessage: "自定义音源未匹配到可播放地址。"
            )
        } catch {
            return WatchCustomUnblockResponse(
                requestID: request.requestID,
                streamURL: nil,
                errorMessage: error.localizedDescription
            )
        }
        #else
        return WatchCustomUnblockResponse(
            requestID: request.requestID,
            streamURL: nil,
            errorMessage: "当前设备不支持自定义音源解析。"
        )
        #endif
    }

    private func updateContext(envelopeData: Data, forKey key: String, on session: WCSession) throws {
        var context = session.applicationContext
        context[key] = envelopeData
        context["updated_at"] = Date().timeIntervalSince1970
        try session.updateApplicationContext(context)
    }
}

/// The pinned GoCo playlists, cached on the main actor so the transfer loop
/// can rank a task without awaiting the store for every file.
@MainActor
enum GoCoPinnedPlaylistCache {
    static private(set) var ids: Set<Int> = []

    static func refresh() async {
        ids = await GoCoPlaylistStore.shared.pinnedPlaylistIDs()
    }
}

// MARK: - WCSessionDelegate

extension WatchCompanionBridge: WCSessionDelegate {
    nonisolated public func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor in
            self.refreshSessionFlags(session)
            if let error {
                self.lastSyncError = error.localizedDescription
            }
            if activationState == .activated {
                self.reconcileOutstandingTransfers(session)
                self.pushRemotePlaybackState(force: true)
            }
        }
    }

    nonisolated public func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated public func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated public func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.refreshSessionFlags(session)
        }
    }

    nonisolated public func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.refreshSessionFlags(session)
            if session.isReachable {
                self.pushRemotePlaybackState(force: true)
            }
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        Task { @MainActor in
            _ = await self.handleIncomingEnvelopeData(messageData)
        }
    }

    nonisolated public func session(
        _ session: WCSession,
        didReceiveMessageData messageData: Data,
        replyHandler: @escaping (Data) -> Void
    ) {
        Task { @MainActor in
            let reply = await self.handleIncomingEnvelopeData(messageData) ?? Data()
            replyHandler(reply)
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let payloads = [Self.accountsContextKey, Self.configContextKey, Self.legacyEnvelopeKey, Self.playlistContextKey]
            .compactMap { userInfo[$0] as? Data }
        guard !payloads.isEmpty else { return }
        Task { @MainActor in
            for data in payloads {
                _ = await self.handleIncomingEnvelopeData(data)
            }
        }
    }

    nonisolated public func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        let id = fileTransfer.file.fileURL.lastPathComponent
        let fileURL = fileTransfer.file.fileURL
        let message = error?.localizedDescription
        let manifest = WatchOfflineTransferManifest.fromTransferMetadata(fileTransfer.file.metadata)
        Task { @MainActor in
            self.progressObservations[id]?.invalidate()
            self.progressObservations[id] = nil
            self.activeFileTransfers[id] = nil
            try? FileManager.default.removeItem(at: fileURL)
            if let index = self.transfers.firstIndex(where: { $0.id == id }) {
                self.transfers[index].progress = error == nil ? 1.0 : self.transfers[index].progress
                self.transfers[index].isFinished = true
                self.transfers[index].errorMessage = message
            }
            // A system-level failure never reaches the watch, so no receipt
            // will arrive to explain it: put the exact request back into the
            // persisted failures and say why in the row and the badge.
            if let error, let manifest {
                let trackID = manifest.track.id
                let wasCancelled = self.cancelledTrackIDs.remove(trackID) != nil
                guard !wasCancelled else {
                    // A send this bridge cancelled on purpose (stale version,
                    // explicit cancel) is not a failure to explain.
                    self.drainTransferQueue()
                    return
                }
                self.watchFailures[trackID] = error.localizedDescription
                // Keep the band the task was queued under: a user tap or a
                // pinned playlist must not drop to the ordinary band because
                // the system failed the send.
                let queuedPriority = self.transferTasks.tasks
                    .first(where: { $0.trackID == trackID })?.priority
                    ?? WatchPendingTransfer.Priority.playlist
                let request = self.pendingTransfer(
                    for: TransferRequest(
                        track: manifest.track,
                        playlistID: manifest.playlistID,
                        playlistName: manifest.playlistName,
                        priority: queuedPriority
                    ),
                    failure: .sendFailed
                )
                if var failed = request {
                    failed.assetHash = manifest.assetHash
                    failed.failureDetail = error.localizedDescription
                    failed.byteCount = manifest.byteCount > 0 ? manifest.byteCount : nil
                    self.transferTasks.recordFailure(failed)
                    self.persistTransferTasks()
                }
                self.inFlightTasks.removeValue(forKey: trackID)
            }
            self.drainTransferQueue()
        }
    }
}
#endif
