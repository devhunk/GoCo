import Foundation
import GoCoMusicKit

/// Tracks files whose `WCSessionFileTransfer` system handover completed
/// (`didFinish(error: nil)`) while awaiting the Watch's validation receipt
/// (`.stored` / `.failed`) or a post-handover inventory confirmation.
///
/// Keeping this separate from `persistedStoredState` preserves the invariant
/// that only a Watch receipt or inventory reconciliation marks a track stored,
/// while preventing `drainTransferQueue()` from immediately re-sending the
/// same handed-off version in a loop.
struct WatchAwaitingReceiptTracker {
    struct Entry: Equatable, Sendable {
        let assetHash: String?
        let handedOffAt: Date
        let task: WatchPendingTransfer?
    }

    private(set) var entries: [Int: Entry] = [:]

    var trackIDs: Set<Int> { Set(entries.keys) }

    func entry(for trackID: Int) -> Entry? {
        entries[trackID]
    }

    func isAwaiting(trackID: Int) -> Bool {
        entries[trackID] != nil
    }

    mutating func recordHandover(
        trackID: Int,
        assetHash: String?,
        task: WatchPendingTransfer?,
        handedOffAt: Date = Date()
    ) {
        entries[trackID] = Entry(
            assetHash: assetHash,
            handedOffAt: handedOffAt,
            task: task
        )
    }

    @discardableResult
    mutating func remove(trackID: Int) -> Entry? {
        entries.removeValue(forKey: trackID)
    }

    mutating func remove(trackIDs: Set<Int>) {
        guard !trackIDs.isEmpty else { return }
        for trackID in trackIDs {
            entries.removeValue(forKey: trackID)
        }
    }

    mutating func removeAll() {
        entries.removeAll()
    }

    /// Whether a queued transfer should be skipped because the same version
    /// has already been handed off and is awaiting Watch confirmation.
    func shouldSkip(trackID: Int, assetHash: String?, sentVersion: String?) -> Bool {
        guard let entry = entries[trackID] else { return false }
        if let queuedHash = assetHash {
            return entry.assetHash == queuedHash
        }
        if let awaitingHash = entry.assetHash {
            if let sentVersion {
                return sentVersion == awaitingHash
            }
            return true
        }
        return true
    }

    /// Whether a Watch receipt applies to the awaiting handover (matching
    /// version, or unversioned on either side).
    func matchesReceipt(trackID: Int, assetHash: String?) -> Bool {
        guard let entry = entries[trackID] else { return false }
        guard let receiptHash = assetHash, let awaitingHash = entry.assetHash else {
            return true
        }
        return receiptHash == awaitingHash
    }

    /// Whether a Watch inventory snapshot confirms the awaiting handover.
    /// Snapshots older than or concurrent with `handedOffAt` are ignored so
    /// an in-progress import on the Watch cannot prematurely clear tracking.
    func isConfirmedByInventory(
        trackID: Int,
        storedHash: String,
        inventoryUpdatedAt: Date
    ) -> Bool {
        guard !storedHash.isEmpty,
              let entry = entries[trackID],
              inventoryUpdatedAt > entry.handedOffAt else {
            return false
        }
        if let awaitingHash = entry.assetHash {
            return awaitingHash == storedHash
        }
        return true
    }
}

#if os(iOS)
import Combine
import os
import UIKit
import WatchConnectivity

public enum WatchTransferError: LocalizedError, Equatable {
    case networkUnavailable(String)
    case sourceUnavailable(String)
    case downloadHTTPStatus(Int)
    case localFileMissing

    public var errorDescription: String? {
        switch self {
        case .networkUnavailable(let detail):
            return detail.isEmpty ? "当前无网络连接，请检查网络后重试。" : detail
        case .sourceUnavailable(let detail):
            return detail.isEmpty ? "未找到可传输的音源。" : detail
        case .downloadHTTPStatus(let code):
            return "下载音频失败（HTTP \(code)）。"
        case .localFileMissing:
            return "找不到本地音频文件，请重新导入。"
        }
    }
}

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
/// - Proxies `WatchCustomUnblockRequest` using iOS's plugin and cross-platform unblock sources when Watch is reachable.
/// - Syncs 5-platform accounts (stripping QQ `refresh_token`/`refresh_key`), `providerOrder`, and `qishuiSignerURL`.
/// - Transfers offline audio + lyrics metadata to Watch via `WCSession.transferFile` with progress/cancel/retry.
@MainActor
public final class WatchCompanionBridge: NSObject, ObservableObject {
    public static let shared = WatchCompanionBridge()

    // These stored keys are shared with earlier GoCo releases.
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
    /// The current plugin source metadata is safe to mirror to Watch. Plugin
    /// packages and credentials remain on iPhone.
    nonisolated static let pluginCatalogContextKey = "watch_plugin_catalog"
    nonisolated static let feedbackContextKey = "watch_feedback_snapshot"
    nonisolated static let transferStateContextKey = "watch_transfer_state_envelope"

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
    /// Discovers pinned/liked/recent tracks for watch sync separately from
    /// `offlinePushTask` so discovery cannot cancel an active drain or block it.
    private var offlineDiscoveryTask: Task<Void, Never>?
    private var isPreparingOfflineBatch = false
    private var isSyncingDirtyPlaylists = false
    private var didCleanStaleArtifactsThisLaunch = false
    private static let maxConcurrentAudioTransfers = 2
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
    /// Tasks whose system file handover finished (`didFinish(error: nil)`)
    /// and are awaiting a Watch receipt or post-handover inventory snapshot.
    /// Prevents `drainTransferQueue()` from immediately re-sending the same
    /// version while keeping `persistedStoredState` untouched until confirmed.
    private var awaitingReceiptTasks = WatchAwaitingReceiptTracker()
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
    /// Set when any persisted WatchCompanionBridge snapshot existed on disk
    /// during launch but failed to decode (e.g. partial/corrupt legacy data).
    /// Prevents automatic destructive overwrites until repaired or reconciled.
    @Published public private(set) var hasLegacyDecodeError = false
    private var blockedLegacyPersistenceKeys: Set<String> = []
    private var pluginSourceObserver: NSObjectProtocol?
    private var feedbackTicketObserver: NSObjectProtocol?
    private var pluginCatalogCancellables: Set<AnyCancellable> = []
    private var accountSyncCancellables: Set<AnyCancellable> = []
    private var autoAccountSyncTask: Task<Void, Never>?
    private var autoFeedbackPushTask: Task<Void, Never>?
    private var lastAutoSyncedAccountFingerprint: String?
    private var cloudAccountPushTask: Task<Void, Never>?
    private var pendingCloudAccountBundle: WatchAccountCloudPayload?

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
        pluginSourceObserver = NotificationCenter.default.addObserver(
            forName: PluginSourceDirectory.didChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.pushPluginCatalog() }
        }
        feedbackTicketObserver = NotificationCenter.default.addObserver(
            forName: FeedbackTicketStore.updatedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleFeedbackPush() }
        }
        PluginManager.shared.$plugins
            .dropFirst()
            .sink { [weak self] _ in self?.pushPluginCatalog() }
            .store(in: &pluginCatalogCancellables)
        PluginManager.shared.$states
            .dropFirst()
            .sink { [weak self] _ in self?.pushPluginCatalog() }
            .store(in: &pluginCatalogCancellables)
        MusicAccountManager.shared.$accounts
            .map { Self.accountSyncFingerprint(accounts: $0, order: AggregateMode.shared.order) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.scheduleAutoAccountSync() }
            .store(in: &accountSyncCancellables)
        AggregateMode.shared.$order
            .map { Self.accountSyncFingerprint(accounts: MusicAccountManager.shared.accounts, order: $0) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.scheduleAutoAccountSync() }
            .store(in: &accountSyncCancellables)
    }

    private static func accountSyncFingerprint(accounts: [MusicAccount], order: [MusicProvider]) -> String {
        let accountParts = accounts
            .filter { MusicProvider.legacy.contains($0.provider) && !$0.credentials.isEmpty }
            .map { account in
                let creds = account.credentials
                    .filter { key, _ in !(account.provider == .qq && (key == "refresh_key" || key == "refresh_token")) }
                    .sorted { $0.key < $1.key }
                    .map { "\($0.key)=\($0.value)" }
                    .joined(separator: "&")
                return "\(account.provider.rawValue)|\(account.userID)|\(account.nickname)|\(creds)"
            }
            .sorted()
            .joined(separator: "\n")
        let orderPart = order.map(\.rawValue).joined(separator: ",")
        return orderPart + "\n---\n" + accountParts
    }

    private func scheduleAutoAccountSync() {
        autoAccountSyncTask?.cancel()
        autoAccountSyncTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            guard WCSession.isSupported() else { return }
            let session = WCSession.default
            guard session.activationState == .activated,
                  session.isPaired,
                  session.isWatchAppInstalled else { return }
            guard !MusicAccountManager.shared.isSwitching else { return }
            let fingerprint = Self.accountSyncFingerprint(
                accounts: MusicAccountManager.shared.accounts,
                order: AggregateMode.shared.order
            )
            guard fingerprint != self.lastAutoSyncedAccountFingerprint else { return }
            do {
                _ = try await self.syncAccountsToWatch(allowEmpty: true)
                self.lastAutoSyncedAccountFingerprint = fingerprint
            } catch {
                GoCoRunLog.debug(.sync, "跳过自动同步 reason=\(GoCoRunLog.describe(error))")
            }
        }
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
            replayReceivedApplicationContext(session)
            pushPluginCatalog()
            reconcileOutstandingTransfers(session)
            if !hasLegacyDecodeError {
                cancelStaleOutstandingTransfers(session)
                cleanStaleTransferArtifactsIfNeeded(session: session)
                // A request the user made before quitting resumes here rather than
                // disappearing with the process.
                drainTransferQueue()
            }
        }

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
        guard let data = UserDefaults.standard.data(forKey: Self.transferTasksKey) else { return }
        guard let snapshot = try? JSONDecoder().decode(WatchTransferTaskSnapshot.self, from: data) else {
            blockedLegacyPersistenceKeys.insert(Self.transferTasksKey)
            hasLegacyDecodeError = true
            return
        }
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
        guard !blockedLegacyPersistenceKeys.contains(Self.transferTasksKey) else { return }
        transferTasks.savedAt = Date()
        UserDefaults.standard.set(
            try? JSONEncoder().encode(transferTasks),
            forKey: Self.transferTasksKey
        )
    }

    private func loadWatchStateSnapshot() {
        if let data = UserDefaults.standard.data(forKey: Self.watchStoredIDsKey) {
            if let ids = try? JSONDecoder().decode(Set<Int>.self, from: data) {
                watchStoredTrackIDs = ids
            } else {
                blockedLegacyPersistenceKeys.insert(Self.watchStoredIDsKey)
                hasLegacyDecodeError = true
            }
        }
        if let data = UserDefaults.standard.data(forKey: Self.watchCheckpointIDsKey) {
            if let ids = try? JSONDecoder().decode(Set<Int>.self, from: data) {
                watchCheckpointTrackIDs = ids
            } else {
                blockedLegacyPersistenceKeys.insert(Self.watchCheckpointIDsKey)
                hasLegacyDecodeError = true
            }
        }
        if let data = UserDefaults.standard.data(forKey: Self.sentTrackVersionsKey) {
            if let versions = try? JSONDecoder().decode([Int: String].self, from: data) {
                sentTrackVersions = versions
            } else {
                blockedLegacyPersistenceKeys.insert(Self.sentTrackVersionsKey)
                hasLegacyDecodeError = true
            }
        }
        Task { await GoCoPinnedPlaylistCache.refresh() }
    }

    /// Remembers which tracks the watch said it holds (hash or not), so the
    /// keep-set survives a relaunch and the home screen can name them.
    private func persistWatchState() {
        if !blockedLegacyPersistenceKeys.contains(Self.watchStoredIDsKey) {
            UserDefaults.standard.set(
                try? JSONEncoder().encode(watchStoredTrackIDs),
                forKey: Self.watchStoredIDsKey
            )
        }
        if !blockedLegacyPersistenceKeys.contains(Self.watchCheckpointIDsKey) {
            UserDefaults.standard.set(
                try? JSONEncoder().encode(watchCheckpointTrackIDs),
                forKey: Self.watchCheckpointIDsKey
            )
        }
        if !blockedLegacyPersistenceKeys.contains(Self.sentTrackVersionsKey) {
            UserDefaults.standard.set(
                try? JSONEncoder().encode(sentTrackVersions),
                forKey: Self.sentTrackVersionsKey
            )
        }
    }

    public func clearLegacyDecodeGuardAndResync() {
        blockedLegacyPersistenceKeys.removeAll()
        hasLegacyDecodeError = false
        if WCSession.isSupported() {
            cancelStaleOutstandingTransfers(WCSession.default)
        }
        drainTransferQueue()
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
        localAssetHash: String?,
        isLocal: Bool = true
    ) -> WatchTrackReadiness {
        let expectedVersion = localAssetHash.map(watchVersionHash(forLocalAssetHash:)) ?? sentTrackVersions[trackID]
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

        if isLocal && localAssetHash == nil {
            return readiness(.noLocalFile)
        }
        if isLocal {
            if let expectedVersion, isStoredOnWatch(trackID: trackID, assetHash: expectedVersion) {
                return readiness(.ready)
            }
        } else if persistedStoredState[trackID] != nil || watchStoredTrackIDs.contains(trackID) {
            return readiness(.ready)
        }
        if let failure = transferTasks.failures.first(where: { $0.trackID == trackID }) {
            return readiness(failure.failureReason ?? .sendFailed, detail: failure.failureDetail)
        }
        if progress != nil || inFlightTasks[trackID] != nil {
            return readiness(.transferring)
        }
        if awaitingReceiptTasks.shouldSkip(
            trackID: trackID,
            assetHash: expectedVersion,
            sentVersion: sentTrackVersions[trackID]
        ) || transferTasks.tasks.contains(where: { $0.trackID == trackID }) {
            return readiness(.awaitingConfirmation)
        }
        if isLocal && persistedStoredState[trackID] != nil {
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
            let transferID = transfer.file.fileURL.lastPathComponent
            transfer.cancel()
            cancelledTrackIDs.insert(trackID)
            progressObservations[transferID]?.invalidate()
            progressObservations[transferID] = nil
            activeFileTransfers[transferID]?.cancel()
            activeFileTransfers[transferID] = nil
            transfers.removeAll { $0.id == transferID }
            inFlightTasks.removeValue(forKey: trackID)
            if confirmed || (manifest.assetHash != nil && awaitingReceiptTasks.entry(for: trackID)?.assetHash == manifest.assetHash) {
                awaitingReceiptTasks.remove(trackID: trackID)
            }
        }
    }

    // MARK: - Account Sync

    /// Syncs all signed-in accounts (stripping QQ refresh tokens), platform order, and Qishui signer URL.
    /// Pushes to iCloud (when enabled) and WatchConnectivity.
    @discardableResult
    public func syncAccountsToWatch(
        transfer explicitTransfer: WatchAccountTransfer? = nil,
        allowEmpty: Bool = false
    ) async throws -> (count: Int, confirmed: Bool) {
        let transfer: WatchAccountTransfer
        do {
            transfer = try explicitTransfer ?? MusicAccountManager.shared.watchAccountTransfer(allowEmpty: allowEmpty)
        } catch {
            trackSyncResult(
                type: "watch_accounts",
                direction: "push",
                outcome: "failed",
                errorCategory: TelemetryErrorClassifier.classifyNetwork(error),
                itemCount: 0
            )
            throw error
        }
        let bundle = WatchAccountCloudPayload(
            accounts: transfer.accounts,
            providerOrder: AggregateMode.shared.order,
            qishuiSignerURL: transfer.qishuiSignerURL,
            updatedAt: Date()
        ).sanitizedForWatch()
        let accountCount = bundle.accounts.count
        guard allowEmpty || accountCount > 0 else {
            trackSyncResult(
                type: "watch_accounts",
                direction: "push",
                outcome: "failed",
                errorCategory: TelemetryErrorClassifier.classifyNetwork(WatchAccountSender.SyncError.empty),
                itemCount: 0
            )
            throw WatchAccountSender.SyncError.empty
        }

        // Mirror to iCloud Keychain + Private CloudKit when auto-sync is enabled
        // and the signing profile enables cloud sync. Coalesce concurrent pushes.
        if CloudSyncEngine.shared.isEnabled, syncConfig.iCloudAutoSyncEnabled {
            enqueueCloudAccountPush(bundle)
        }

        guard WCSession.isSupported() else {
            trackSyncResult(type: "watch_accounts", direction: "push", outcome: "failed", errorCategory: "unavailable", itemCount: accountCount)
            throw WatchAccountSender.SyncError.unavailable
        }
        let session = WCSession.default
        guard session.activationState == .activated else {
            activate()
            trackSyncResult(type: "watch_accounts", direction: "push", outcome: "failed", errorCategory: "unavailable", itemCount: accountCount)
            throw WatchAccountSender.SyncError.connecting
        }
        refreshSessionFlags(session)
        guard session.isPaired, session.isWatchAppInstalled else {
            trackSyncResult(type: "watch_accounts", direction: "push", outcome: "failed", errorCategory: "unavailable", itemCount: accountCount)
            throw WatchAccountSender.SyncError.unavailable
        }

        pushPluginCatalog()

        let envelopeData: Data
        do {
            envelopeData = try WatchWireEnvelope.accountBundle(bundle).encoded()
        } catch {
            trackSyncResult(type: "watch_accounts", direction: "push", outcome: "failed", errorCategory: TelemetryErrorClassifier.classifyNetwork(error), itemCount: accountCount)
            throw error
        }
        // Always update applicationContext under its own key so config edits never clobber unread accounts.
        do {
            try updateContext(envelopeData: envelopeData, forKey: Self.accountsContextKey, on: session)
        } catch {
            GoCoRunLog.error(.sync, "更新账户上下文失败 reason=\(GoCoRunLog.describe(error))")
        }

        if session.isReachable {
            do {
                let count = try await sendAccountPayload(envelopeData, expectedCount: bundle.accounts.count, on: session)
                lastAccountSyncDate = Date()
                lastSyncError = nil
                GoCoRunLog.info(.sync, "已同步账户至 Apple Watch count=\(count) confirmed=true")
                trackSyncResult(type: "watch_accounts", direction: "push", outcome: "success", itemCount: count)
                return (count, true)
            } catch WatchAccountSender.SyncError.rejected {
                // Retry once with legacy v1 WatchAccountTransfer format for older Watch builds.
                let sanitizedTransfer = WatchAccountTransfer(
                    accounts: bundle.accounts,
                    qishuiSignerURL: bundle.qishuiSignerURL
                )
                if !sanitizedTransfer.accounts.isEmpty, let legacyData = try? sanitizedTransfer.encoded() {
                    do {
                        let count = try await sendAccountPayload(legacyData, expectedCount: sanitizedTransfer.accounts.count, on: session)
                        lastAccountSyncDate = Date()
                        lastSyncError = nil
                        GoCoRunLog.info(.sync, "已同步账户至 Apple Watch（兼容格式） count=\(count) confirmed=true")
                        trackSyncResult(type: "watch_accounts", direction: "push", outcome: "success", itemCount: count)
                        return (count, true)
                    } catch {
                        trackSyncResult(type: "watch_accounts", direction: "push", outcome: "failed", errorCategory: TelemetryErrorClassifier.classifyNetwork(error), itemCount: accountCount)
                        throw error
                    }
                }
                lastSyncError = WatchAccountSender.SyncError.rejected.localizedDescription
                GoCoRunLog.error(.sync, "Apple Watch 拒绝账户同步 count=\(bundle.accounts.count)")
                trackSyncResult(type: "watch_accounts", direction: "push", outcome: "failed", errorCategory: TelemetryErrorClassifier.classifyNetwork(WatchAccountSender.SyncError.rejected), itemCount: accountCount)
                throw WatchAccountSender.SyncError.rejected
            } catch {
                // If reachability flickered mid-flight (common in Simulator), queue reliable userInfo delivery.
                session.transferUserInfo([Self.accountsContextKey: envelopeData])
                lastSyncError = nil
                GoCoRunLog.info(.sync, "账户同步已回退至后台队列 count=\(bundle.accounts.count) reason=\(GoCoRunLog.describe(error))")
                trackSyncResult(type: "watch_accounts", direction: "push", outcome: "queued", itemCount: accountCount)
                return (bundle.accounts.count, false)
            }
        } else {
            // Queue reliable background delivery via transferUserInfo when Watch is paired but not foregrounded.
            session.transferUserInfo([Self.accountsContextKey: envelopeData])
            lastSyncError = nil
            GoCoRunLog.info(.sync, "账户同步已入队等待确认 count=\(bundle.accounts.count) confirmed=false")
            trackSyncResult(type: "watch_accounts", direction: "push", outcome: "queued", itemCount: accountCount)
            return (bundle.accounts.count, false)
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

    private func enqueueCloudAccountPush(_ bundle: WatchAccountCloudPayload) {
        pendingCloudAccountBundle = bundle
        guard cloudAccountPushTask == nil else { return }
        cloudAccountPushTask = Task { @MainActor [weak self] in
            defer { self?.cloudAccountPushTask = nil }
            while let self, let next = self.pendingCloudAccountBundle {
                self.pendingCloudAccountBundle = nil
                try? await CloudSyncEngine.shared.pushAccounts(next)
            }
        }
    }

    public func startOfflineSyncPush() {
        offlineDiscoveryTask?.cancel()
        offlineDiscoveryTask = Task { [weak self] in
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
            awaitingReceiptTasks.remove(trackID: trackID)
            transferTasks.remove(trackIDs: [trackID])
            watchFailures[trackID] = nil
            persistTransferTasks()
        }
        drainTransferQueue()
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
        awaitingReceiptTasks.remove(trackIDs: trackIDs)
        transferTasks.remove(trackIDs: trackIDs)
        for trackID in trackIDs { watchFailures[trackID] = nil }
        persistTransferTasks()
        drainTransferQueue()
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
        cancelledTrackIDs.formUnion(awaitingReceiptTasks.trackIDs)
        transferTasks.removeAll()
        persistTransferTasks()
        for (_, transfer) in activeFileTransfers {
            transfer.cancel()
        }
        inFlightTasks.removeAll()
        awaitingReceiptTasks.removeAll()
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
            awaitingReceiptTasks.remove(trackID: trackID)
        }
        transferTasks.requeueFailures(only: ids)
        GoCoRunLog.info(.transfer, "重试传输任务 count=\(ids.count)")
        persistTransferTasks()
        drainTransferQueue()
    }

    /// Enqueues an arbitrary selection of local and/or platform tracks for Watch transfer.
    public func enqueueTracksForWatch(
        _ tracks: [Track],
        playlistID: Int? = nil,
        playlistName: String? = nil,
        priority: Int = WatchPendingTransfer.Priority.userRequest
    ) async {
        let requests = tracks.map {
            TransferRequest(
                track: $0,
                playlistID: playlistID,
                playlistName: playlistName,
                priority: priority
            )
        }
        await enqueueTransfers(requests)
    }

    /// Enqueue one track or playlist for the watch. A request for a track
    /// already queued replaces it: the newest intent (higher priority or a
    /// newer version) wins without sending the file twice.
    func enqueueTransfers(_ requests: [TransferRequest]) async {
        let pinnedPlaylists = GoCoPinnedPlaylistCache.ids
        var seen: Set<Int> = []
        var didMutateIntent = false
        for request in requests {
            let canonical = request.track.resolvedForCurrentDevice()
            let localRecord: LocalTrackRecord? = canonical.isGoCoLocal
                ? await LocalTrackLibrary.shared.record(for: canonical.id)
                : nil
            let watchTrack = canonical.projectedForWatch(localContentHash: localRecord?.identityHash)
            guard seen.insert(watchTrack.id).inserted else { continue }

            let task = WatchPendingTransfer(
                track: watchTrack,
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
            if let localRecord {
                stamped.assetHash = watchVersionHash(forLocalAssetHash: localRecord.assetHash)
            }
            // A fresh request overrides an earlier cancellation: "传到手表"
            // tapped after a cancel must send again, not be skipped.
            cancelledTrackIDs.remove(task.trackID)
            let existingQueued = transferTasks.tasks.first { $0.trackID == task.trackID }
            let alreadyQueuedEquivalent = existingQueued.map {
                $0.encoding == stamped.encoding
                    && $0.assetHash == stamped.assetHash
                    && $0.priority >= stamped.priority
                    && $0.playlistID == stamped.playlistID
            } ?? false
            let alreadyInFlightEquivalent = inFlightTasks[task.trackID].map {
                $0.encoding == stamped.encoding && $0.assetHash == stamped.assetHash
            } ?? false
            // Explicit user re-enqueue or a version change clears any prior
            // handover wait so the requested transfer can proceed.
            if stamped.priority >= WatchPendingTransfer.Priority.userRequest
                || !awaitingReceiptTasks.shouldSkip(
                    trackID: task.trackID,
                    assetHash: stamped.assetHash,
                    sentVersion: sentTrackVersions[task.trackID]
                ) {
                awaitingReceiptTasks.remove(trackID: task.trackID)
            }
            // An already-confirmed version does not need another send.
            if let hash = stamped.assetHash, isStoredOnWatch(trackID: task.trackID, assetHash: hash) {
                transferTasks.remove(trackIDs: [task.trackID])
                GoCoRunLog.info(.transfer, "跳过传输（版本已确认） trackID=\(task.trackID)")
            } else if !canonical.isGoCoLocal,
                      (persistedStoredState[task.trackID] != nil || watchStoredTrackIDs.contains(task.trackID)) {
                transferTasks.remove(trackIDs: [task.trackID])
                GoCoRunLog.info(.transfer, "跳过传输（已保存） trackID=\(task.trackID)")
            } else if !alreadyQueuedEquivalent && !alreadyInFlightEquivalent {
                transferTasks.upsert(stamped)
                watchFailures[task.trackID] = nil
                GoCoRunLog.info(
                    .transfer,
                    "已加入传输队列 trackID=\(task.trackID) priority=\(task.priority) playlist=\(request.playlistID.map(String.init) ?? "none")"
                )
            }
            if let hash = stamped.assetHash {
                if recordPlaylistIntent(trackID: task.trackID, playlistID: request.playlistID,
                                        version: hash, audioNeeded: !isStoredOnWatch(trackID: task.trackID, assetHash: hash)) {
                    didMutateIntent = true
                }
            } else if let key = canonical.platformIdentityKey {
                let stored = persistedStoredState[task.trackID] != nil || watchStoredTrackIDs.contains(task.trackID)
                if recordPlaylistIntent(trackID: task.trackID, playlistID: request.playlistID,
                                        version: key, audioNeeded: !stored) {
                    didMutateIntent = true
                }
            }
        }
        if didMutateIntent { persistPlaylistIntent() }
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

    private func recordPlaylistIntent(trackID: Int, playlistID: Int?, version: String, audioNeeded: Bool) -> Bool {
        guard let playlistID else { return false }
        var perPlaylist = playlistIntent[trackID] ?? [:]
        let next = PlaylistIntent(version: version, audioNeeded: audioNeeded)
        guard perPlaylist[playlistID] != next else { return false }
        perPlaylist[playlistID] = next
        playlistIntent[trackID] = perPlaylist
        return true
    }

    private func notePlaylistIntent(trackID: Int, playlistID: Int?, version: String, audioNeeded: Bool) {
        if recordPlaylistIntent(trackID: trackID, playlistID: playlistID, version: version, audioNeeded: audioNeeded) {
            persistPlaylistIntent()
        }
    }

    private func persistPlaylistIntent() {
        guard !blockedLegacyPersistenceKeys.contains(Self.playlistIntentKey) else { return }
        UserDefaults.standard.set(
            try? JSONEncoder().encode(playlistIntent),
            forKey: Self.playlistIntentKey
        )
    }

    private func loadPlaylistIntent() {
        guard let data = UserDefaults.standard.data(forKey: Self.playlistIntentKey) else { return }
        guard let decoded = try? JSONDecoder().decode([Int: [Int: PlaylistIntent]].self, from: data) else {
            blockedLegacyPersistenceKeys.insert(Self.playlistIntentKey)
            hasLegacyDecodeError = true
            return
        }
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
        guard !isSyncingDirtyPlaylists, !dirtyPlaylistIDs.isEmpty else { return }
        isSyncingDirtyPlaylists = true
        defer { isSyncingDirtyPlaylists = false }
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

        guard !isPreparingOfflineBatch else { return }
        isPreparingOfflineBatch = true
        lastSyncError = nil
        defer { isPreparingOfflineBatch = false }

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
        let playlistID = Int(playlist.rawPlaylistID)
        if playlist.provider == .netease {
            return try await NeteaseAPI.playlistDetail(id: playlistID).playlist.tracks
        }
        return try await MusicProviderContext.scope(playlist.provider) {
            try await NeteaseAPI.playlistDetail(id: playlistID).playlist.tracks
        }
    }

    private func transferTrackBatch(_ batch: [TransferRequest]) async {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }

        isTransferBatchRunning = true
        isPushingOfflineTracks = true
        var shouldResumeDrain = true
        defer {
            isPushingOfflineTracks = false
            isTransferBatchRunning = false
            // A batch that started while this one ran has been waiting for
            // the flag; hand it the next turn (only if capacity allows and we
            // did not stop due to offline/background expiration/cap).
            if shouldResumeDrain {
                drainTransferQueue()
            }
        }

        cleanStaleTransferArtifactsIfNeeded(session: session)
        let targetQuality = preferredWatchOfflineQuality()

        for entry in batch {
            guard !Task.isCancelled else { return }
            if activeAudioTransferCount(in: session) >= Self.maxConcurrentAudioTransfers {
                shouldResumeDrain = false
                break
            }
            let canonicalTrack = entry.track.resolvedForCurrentDevice()
            let originatesLocally = canonicalTrack.isGoCoLocal
            let localRecord: LocalTrackRecord? = originatesLocally
                ? await LocalTrackLibrary.shared.record(for: canonicalTrack.id)
                : nil
            let watchTrack = canonicalTrack.projectedForWatch(localContentHash: localRecord?.identityHash)
            let trackID = watchTrack.id

            let queuedTask = transferTasks.tasks.first { $0.trackID == trackID }
            if cancelledTrackIDs.contains(trackID) {
                let superseded = queuedTask?.assetHash != nil
                    && queuedTask?.assetHash != sentTrackVersions[trackID]
                if superseded {
                    cancelledTrackIDs.remove(trackID)
                } else {
                    continue
                }
            }
            if queuedTask == nil,
               inFlightTasks[trackID] == nil, sentTrackVersions[trackID] == nil {
                continue
            }
            // One file per track in flight (or handed off awaiting receipt) at
            // a time: check BEFORE mutating transferTasks so a concurrent
            // re-drain never erases an in-flight persisted task needed for
            // crash recovery or re-sends a handed-off file.
            if hasTransferInFlight(for: trackID, assetHash: queuedTask?.assetHash, session: session) {
                continue
            }
            let bgTaskLock = OSAllocatedUnfairLock<UIBackgroundTaskIdentifier>(initialState: .invalid)
            let bgExpired = OSAllocatedUnfairLock<Bool>(initialState: false)
            let startedTaskID = UIApplication.shared.beginBackgroundTask(withName: "WatchTransferPrepare") {
                bgExpired.withLock { $0 = true }
                let idToEnd = bgTaskLock.withLock { state -> UIBackgroundTaskIdentifier in
                    let current = state
                    state = .invalid
                    return current
                }
                if idToEnd != .invalid {
                    UIApplication.shared.endBackgroundTask(idToEnd)
                }
            }
            bgTaskLock.withLock { $0 = startedTaskID }
            defer {
                let idToEnd = bgTaskLock.withLock { state -> UIBackgroundTaskIdentifier in
                    let current = state
                    state = .invalid
                    return current
                }
                if idToEnd != .invalid {
                    UIApplication.shared.endBackgroundTask(idToEnd)
                }
            }
            if bgExpired.withLock({ $0 }) {
                shouldResumeDrain = false
                break
            }
            do {
                let prepared = try await prepareTransfer(for: canonicalTrack, quality: targetQuality)
                let fileURL = prepared.audioURL
                let size = prepared.byteCount
                guard size > 0 else {
                    awaitingReceiptTasks.remove(trackID: trackID)
                    transferTasks.remove(trackIDs: [trackID])
                    persistTransferTasks()
                    prepared.cleanUp()
                    continue
                }
                if !WatchCapacityPrecheck.fits(
                    size,
                    in: watchInventory?.availableBytes,
                    queuedBytes: queuedPendingBytes(excluding: trackID)
                ) {
                    var failed = pendingTransfer(for: TransferRequest(
                        track: watchTrack,
                        playlistID: entry.playlistID,
                        playlistName: entry.playlistName,
                        priority: entry.priority
                    ))
                    failed?.byteCount = size
                    failed?.failureReason = .insufficientSpace
                    failed?.failureDetail = "Apple Watch 可用空间约 \(Self.formatBytes(watchInventory?.availableBytes))，此歌曲需要 \(Self.formatBytes(size))"
                    if let failed { transferTasks.recordFailure(failed) }
                    persistTransferTasks()
                    prepared.cleanUp()
                    needsFreshInventoryBeforeRetry = true
                    trackWatchTransferFailure(
                        sourcePlatform: originatesLocally ? "local" : canonicalTrack.provider.rawValue,
                        encoding: syncConfig.qualityPolicy.transferEncoding.rawValue,
                        byteCount: size,
                        duration: prepared.duration > 0 ? prepared.duration : max(canonicalTrack.duration, 0),
                        failureReason: "insufficient_space"
                    )
                    continue
                }
                let lyrics = await fetchLyrics(for: canonicalTrack)
                let hash: String
                if let localRecord {
                    hash = watchVersionHash(forLocalAssetHash: localRecord.contentHash)
                } else {
                    hash = prepared.versionHash
                }
                if isStoredOnWatch(trackID: trackID, assetHash: hash) {
                    awaitingReceiptTasks.remove(trackID: trackID)
                    transferTasks.remove(trackIDs: [trackID])
                    persistTransferTasks()
                    prepared.cleanUp()
                    continue
                }
                let manifest = WatchOfflineTransferManifest(
                    track: watchTrack,
                    provider: canonicalTrack.provider,
                    sourceName: originatesLocally ? LocalTrackSource.sourceName : canonicalTrack.provider.rawValue,
                    assetHash: hash,
                    quality: targetQuality.rawValue,
                    format: prepared.format,
                    byteCount: size,
                    duration: prepared.duration > 0 ? prepared.duration : max(canonicalTrack.duration, 1),
                    lyrics: lyrics,
                    artworkURL: prepared.artworkURL == nil && !originatesLocally
                        ? canonicalTrack.album.picUrl
                        : nil,
                    artworkName: prepared.artworkURL?.lastPathComponent,
                    playlistID: entry.playlistID.map { PlatformMusicAPI.watchPlaylistIdentifier(Int64($0)) },
                    playlistName: entry.playlistName,
                    isPinned: entry.priority >= WatchPendingTransfer.Priority.userRequest
                )
                let metadata = try manifest.toTransferMetadata()
                guard !Task.isCancelled, !cancelledTrackIDs.contains(trackID) else {
                    prepared.cleanUp()
                    continue
                }
                let transfer = session.transferFile(fileURL, metadata: metadata)
                awaitingReceiptTasks.remove(trackID: trackID)
                let sidecar: WatchOfflineArtworkSidecar? = prepared.artworkURL.map {
                    WatchOfflineArtworkSidecar(
                        trackID: watchTrack.id,
                        sourceName: manifest.sourceName,
                        trackAssetHash: manifest.assetHash,
                        fileName: "artwork-\(watchTrack.id)-\(UUID().uuidString).jpg",
                        byteCount: (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                    )
                }
                registerFileTransfer(
                    transfer,
                    track: watchTrack,
                    assetHash: manifest.assetHash,
                    artworkSidecar: sidecar,
                    artworkFileURL: prepared.artworkURL,
                    session: session
                )
                sentTrackVersions[trackID] = hash
                if var sent = pendingTransfer(for: TransferRequest(
                    track: watchTrack,
                    playlistID: entry.playlistID,
                    playlistName: entry.playlistName,
                    priority: entry.priority
                ), failure: .transferring) {
                    sent.byteCount = size
                    sent.assetHash = hash
                    inFlightTasks[trackID] = sent
                    transferTasks.upsert(sent)
                    persistTransferTasks()
                }
                persistWatchState()
            } catch {
                var failed = pendingTransfer(for: TransferRequest(
                    track: watchTrack,
                    playlistID: entry.playlistID,
                    playlistName: entry.playlistName,
                    priority: entry.priority
                ), failure: .sendFailed)
                failed?.failureDetail = error.localizedDescription
                if let failed { transferTasks.recordFailure(failed) }
                persistTransferTasks()
                watchFailures[trackID] = error.localizedDescription
                let failedID = "failed-\(watchTrack.id)-\(UUID().uuidString)"
                transfers.append(WatchOfflineTransferStatus(
                    id: failedID,
                    trackID: watchTrack.id,
                    trackTitle: watchTrack.name,
                    artist: watchTrack.artistNames,
                    progress: 0,
                    isFinished: true,
                    errorMessage: error.localizedDescription
                ))
                GoCoRunLog.error(
                    .transfer,
                    "准备传输文件失败 trackID=\(watchTrack.id) reason=\(GoCoRunLog.describe(error))"
                )
                let nsError = error as NSError
                let isCancelledError = Task.isCancelled
                    || error is CancellationError
                    || (nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError)
                    || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)
                if !isCancelledError {
                    trackWatchTransferFailure(
                        sourcePlatform: originatesLocally ? "local" : canonicalTrack.provider.rawValue,
                        encoding: syncConfig.qualityPolicy.transferEncoding.rawValue,
                        byteCount: nil,
                        duration: max(canonicalTrack.duration, 0),
                        failureReason: "send_failed"
                    )
                }
                let isDeviceOffline = (nsError.domain == NSURLErrorDomain
                    && (nsError.code == NSURLErrorDataNotAllowed || nsError.code == NSURLErrorNotConnectedToInternet))
                    || ConnectivityFailure.matches(error)
                if isDeviceOffline || bgExpired.withLock({ $0 }) {
                    shouldResumeDrain = false
                    break
                }
            }
            if bgExpired.withLock({ $0 }) {
                shouldResumeDrain = false
                break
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
            // Prefer standard quality by default for Watch storage & Bluetooth transfer speed.
            return .standard
        }
    }

    private func fetchLyrics(for track: Track) async -> LyricResponse? {
        // An imported file reads its embedded tags instead of calling a platform API.
        if track.isGoCoLocal {
            return await LocalEmbeddedLyricsLoader.load(for: track)
        }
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
        if track.isGoCoLocal,
           let record = await LocalTrackLibrary.shared.record(for: track.id) {
            return record.assetHash
        }
        return try? LocalAudioImporter.streamedContentHash(of: fileURL)
    }

    /// Downloads (when needed) and then preprocesses a track for the watch.
    private struct PreparedTransfer {
        let sourceURL: URL
        let audioURL: URL
        let format: OfflineAudioFormat
        let byteCount: Int64
        let duration: TimeInterval
        let assetHash: String
        let versionHash: String
        let artworkURL: URL?
        let ownsAudioFile: Bool

        func cleanUp() {
            if ownsAudioFile {
                try? FileManager.default.removeItem(at: audioURL)
            }
            if let artworkURL { try? FileManager.default.removeItem(at: artworkURL) }
        }
    }

    private func stageSourceFile(for track: Track, quality: AudioQuality) async throws -> (URL, OfflineAudioFormat, TimeInterval) {
        // An imported song is its own source; it never touches a platform URL.
        if track.isGoCoLocal,
           let record = await LocalTrackLibrary.shared.record(for: track.id) {
            let sourceURL = record.audioURL(in: LocalTrackLibrary.shared.directory)
            guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                throw WatchTransferError.localFileMissing
            }
            let stagingRoot = FileManager.default.temporaryDirectory.appendingPathComponent("goco-watch-xfer", isDirectory: true)
            try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            let dest = stagingRoot.appendingPathComponent("\(track.id)-\(UUID().uuidString).\(record.format.rawValue)")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            return (dest, record.format, record.duration > 0 ? record.duration : track.duration)
        }

        PlatformMusicAPI.shared.restore(track)
        let provider = track.provider
        var officialData: SongURLData?
        var officialError: Error?
        do {
            if provider == .netease {
                officialData = try await MusicProviderContext.scope(.netease) {
                    try await NeteaseAPI.preferredSongURL(
                        id: track.id,
                        quality: quality,
                        alwaysHighest: false
                    )
                }
            } else {
                officialData = try await MusicProviderContext.scope(provider) {
                    try await PlatformMusicAPI.shared.songURLs(ids: [track.id], level: quality.rawValue).first
                }
            }
        } catch {
            officialError = error
        }

        let officialURL = officialData?.freeTrialInfo == nil
            ? officialData?.url.flatMap { track.playbackURL($0) }
            : nil

        let sourceURL: URL
        if let officialURL {
            sourceURL = officialURL
        } else {
            // Run UnblockResolver once; never re-run a second full unblock pass via PlaybackSourceResolver.
            let unblockResult = await UnblockResolver.resolve(track, quality: quality, purpose: .playback)
            if let unblocked = unblockResult.source?.url {
                sourceURL = unblocked
            } else if let officialError, ConnectivityFailure.matches(officialError) {
                throw officialError
            } else {
                let reason = unblockResult.failures.first?.reason
                    ?? officialError?.localizedDescription
                    ?? (officialData?.freeTrialInfo != nil ? String(localized: "仅提供试听片段") : String(localized: "未找到可传输的音源"))
                throw WatchTransferError.sourceUnavailable(reason)
            }
        }

        let stagingRoot = FileManager.default.temporaryDirectory.appendingPathComponent("goco-watch-xfer", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        if sourceURL.isFileURL {
            let ext = sourceURL.pathExtension.lowercased()
            if OfflineAudioFormat(rawValue: ext) == nil, syncConfig.qualityPolicy.transferEncoding == .original {
                throw QMCAudio.Failure.unsupportedTransfer(ext.uppercased())
            }
            let format = OfflineAudioFormat(rawValue: ext) ?? .m4a
            let dest = stagingRoot.appendingPathComponent("\(track.id)-\(UUID().uuidString)").appendingPathExtension(ext)
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            return (dest, format, track.duration)
        }

        let (tempURL, response) = try await URLSession.shared.download(from: sourceURL)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: tempURL)
            throw WatchTransferError.downloadHTTPStatus(http.statusCode)
        }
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
        let stagingRoot = FileManager.default.temporaryDirectory.appendingPathComponent("goco-watch-xfer", isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let artworkSource: URL?
        var stagedArtworkTempURL: URL?
        if track.isGoCoLocal,
           let record = await LocalTrackLibrary.shared.record(for: track.id) {
            artworkSource = record.artworkURL(in: LocalTrackLibrary.shared.directory)
        } else if let remoteURLString = track.album.picUrl,
                  let remoteURL = URL(string: remoteURLString),
                  !remoteURL.isFileURL {
            stagedArtworkTempURL = await downloadArtworkToTemp(from: remoteURL, directory: stagingRoot)
            artworkSource = stagedArtworkTempURL
        } else {
            artworkSource = nil
        }
        defer {
            if let stagedArtworkTempURL { try? FileManager.default.removeItem(at: stagedArtworkTempURL) }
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
            artworkURL: prepared.artworkURL,
            ownsAudioFile: true
        )
    }

    private func downloadArtworkToTemp(from url: URL, directory: URL) async -> URL? {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.cachePolicy = .returnCacheDataElseLoad
        guard let (downloadedURL, response) = try? await URLSession.shared.download(for: request) else {
            return nil
        }
        let maxArtworkBytes: Int64 = 10 * 1_024 * 1_024
        let size = (try? downloadedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard size > 0, size <= maxArtworkBytes,
              (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) ?? true else {
            try? FileManager.default.removeItem(at: downloadedURL)
            return nil
        }
        let temp = directory.appendingPathComponent("cover-\(UUID().uuidString).img")
        do {
            try? FileManager.default.removeItem(at: temp)
            try FileManager.default.moveItem(at: downloadedURL, to: temp)
            return temp
        } catch {
            try? FileManager.default.removeItem(at: downloadedURL)
            return nil
        }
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
        GoCoRunLog.info(.transfer, "开始传输至 Apple Watch trackID=\(track.id)")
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

        let throttle = OSAllocatedUnfairLock<(fraction: Double, updatedAt: ContinuousClock.Instant)>(
            initialState: (transfer.progress.fractionCompleted, .now)
        )
        let obs = transfer.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            let shouldDispatch = throttle.withLock { state -> Bool in
                let now = ContinuousClock.now
                guard fraction >= 1.0
                    || abs(fraction - state.fraction) >= 0.02
                    || state.updatedAt.duration(to: now) >= .milliseconds(250) else {
                    return false
                }
                state = (fraction, now)
                return true
            }
            guard shouldDispatch else { return }
            Task { @MainActor [weak self] in
                guard let self, let index = self.transfers.firstIndex(where: { $0.id == transferID }) else { return }
                let previous = self.transfers[index].progress
                self.transfers[index].progress = fraction
                for milestone in [0.25, 0.5, 0.75] where previous < milestone && fraction >= milestone {
                    GoCoRunLog.info(
                        .transfer,
                        "传输进度 trackID=\(track.id) percent=\(Int(milestone * 100))"
                    )
                }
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
            .appendingPathComponent("goco-watch-xfer", isDirectory: true)
            .appendingPathComponent("artwork-\(sidecar.trackID)-\(UUID().uuidString).jpg")
        do {
            try FileManager.default.createDirectory(
                at: exported.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            try? FileManager.default.removeItem(at: exported)
            try FileManager.default.moveItem(at: url, to: exported)
            let metadata = try sidecar.toTransferMetadata()
            _ = session.transferFile(exported, metadata: metadata)
        } catch {
            try? FileManager.default.removeItem(at: exported)
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Whether the system is already carrying (or the bridge already started /
    /// handed off awaiting Watch receipt) a transfer for this track.
    private func hasTransferInFlight(
        for trackID: Int,
        assetHash: String? = nil,
        session: WCSession
    ) -> Bool {
        if awaitingReceiptTasks.shouldSkip(
            trackID: trackID,
            assetHash: assetHash,
            sentVersion: sentTrackVersions[trackID]
        ) {
            return true
        }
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

    private func activeAudioTransferCount(in session: WCSession) -> Int {
        session.outstandingFileTransfers.reduce(0) { count, transfer in
            WatchOfflineTransferManifest.fromTransferMetadata(transfer.file.metadata) != nil ? count + 1 : count
        }
    }

    private func cleanStaleTransferArtifactsIfNeeded(session: WCSession) {
        guard !didCleanStaleArtifactsThisLaunch else { return }
        didCleanStaleArtifactsThisLaunch = true
        let stagingRoot = FileManager.default.temporaryDirectory.appendingPathComponent("goco-watch-xfer", isDirectory: true)
        guard FileManager.default.fileExists(atPath: stagingRoot.path) else { return }
        let preserving = Set(session.outstandingFileTransfers.map { $0.file.fileURL })
        WatchTransferPreprocessor.cleanUpStaleArtifacts(in: stagingRoot, preserving: preserving)
    }

    /// Starts the most recent queued push batch. A batch the user asked to
    /// cancel is dropped, not resumed.
    /// Runs the persisted queue in priority order. The watch-facing loop is
    /// serial, so one drain at a time is enough; a drain requested while one
    /// of the same queue is still working is a no-op.
    private func drainTransferQueue() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        guard activeAudioTransferCount(in: session) < Self.maxConcurrentAudioTransfers else { return }
        let ordered = transferTasks.ordered.filter { task in
            inFlightTasks[task.trackID] == nil
                && !awaitingReceiptTasks.shouldSkip(
                    trackID: task.trackID,
                    assetHash: task.assetHash,
                    sentVersion: sentTrackVersions[task.trackID]
                )
        }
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
                if inFlightTasks[manifest.track.id] == nil {
                    if let queued = transferTasks.tasks.first(where: { $0.trackID == manifest.track.id }) {
                        inFlightTasks[manifest.track.id] = queued
                    } else if var recovered = pendingTransfer(for: TransferRequest(
                        track: manifest.track,
                        playlistID: manifest.playlistID,
                        playlistName: manifest.playlistName,
                        priority: WatchPendingTransfer.Priority.playlist
                    ), failure: .transferring) {
                        recovered.assetHash = manifest.assetHash
                        recovered.byteCount = manifest.byteCount > 0 ? manifest.byteCount : nil
                        inFlightTasks[manifest.track.id] = recovered
                    }
                }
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
            currentTrack: player.currentTrack?.projectedForWatch(),
            queue: capped.tracks.map { $0.projectedForWatch() },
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

    /// Mirrors the installed plugin sources to Watch without shipping plugin
    /// code or account credentials. Watch uses this catalog for source-aware
    /// UI while all plugin execution stays in the iPhone host.
    private func currentPluginCatalog() -> WatchPluginCatalog {
        let sources = PluginManager.shared.plugins.flatMap { plugin in
            plugin.manifest.sources.compactMap { manifestSource -> WatchPluginSource? in
                guard plugin.isApproved,
                      let provider = MusicProvider(rawValue: manifestSource.id) else { return nil }
                let descriptor = PluginSourceDirectory.shared.descriptor(for: provider)
                let features = descriptor?.features ?? []
                return WatchPluginSource(
                    id: provider.rawValue,
                    pluginID: plugin.id,
                    pluginName: plugin.manifest.name.localized,
                    name: descriptor?.name ?? manifestSource.name.localized,
                    shortName: descriptor?.shortName ?? manifestSource.shortName?.localized ?? manifestSource.name.localized,
                    state: PluginManager.shared.state(of: provider.rawValue).rawValue,
                    features: features.map(\.rawValue).sorted(),
                    glyph: descriptor?.glyph ?? manifestSource.mark?.glyph,
                    palette: descriptor?.palette ?? manifestSource.mark?.palette ?? [],
                    pluginVersion: plugin.manifest.version
                )
            }
        }
        return WatchPluginCatalog(sources: sources)
    }

    public func pushPluginCatalog() {
        guard let data = try? WatchWireEnvelope.pluginCatalog(
            currentPluginCatalog()
        ).encoded() else { return }
        sendReliably(data, contextKey: Self.pluginCatalogContextKey)
    }

    private func scheduleFeedbackPush() {
        autoFeedbackPushTask?.cancel()
        autoFeedbackPushTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            self?.pushFeedbackSnapshot()
        }
    }

    public func pushFeedbackSnapshot() {
        Task { @MainActor [weak self] in
            guard let self, let data = await self.encodedFeedbackSnapshot() else { return }
            self.sendReliably(data, contextKey: Self.feedbackContextKey)
        }
    }

    private func encodedFeedbackSnapshot() async -> Data? {
        for limit in [6, 3, 1] {
            guard let snapshot = await FeedbackCenterModel.shared.makeSyncSnapshot(limit: limit),
                  let data = try? WatchWireEnvelope.feedbackSnapshot(snapshot).encoded() else {
                continue
            }
            return data
        }
        return nil
    }

    /// Delivers a small point-in-time envelope to the watch and retains the
    /// latest value in application context. A queued user-info delivery covers
    /// a reachability change while the watch app is in the background.
    private func sendReliably(_ data: Data, contextKey: String? = nil) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else {
            activate()
            return
        }
        if let contextKey {
            var context = session.applicationContext
            context[contextKey] = data
            try? session.updateApplicationContext(context)
        }
        guard session.isReachable else {
            session.transferUserInfo([contextKey ?? Self.legacyEnvelopeKey: data])
            return
        }
        session.sendMessageData(data, replyHandler: nil) { _ in
            session.transferUserInfo([contextKey ?? Self.legacyEnvelopeKey: data])
        }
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
            pushPluginCatalog()
            do {
                let transfer = try MusicAccountManager.shared.watchAccountTransfer(allowEmpty: false)
                let bundle = WatchAccountCloudPayload(
                    accounts: transfer.accounts,
                    providerOrder: AggregateMode.shared.order,
                    qishuiSignerURL: transfer.qishuiSignerURL,
                    updatedAt: Date()
                ).sanitizedForWatch()
                guard !bundle.accounts.isEmpty else {
                    GoCoRunLog.error(.sync, "syncRequest empty after sanitization")
                    return try? WatchWireEnvelope.ack(.init(accountCount: 0, saved: false)).encoded()
                }
                GoCoRunLog.info(.sync, "已响应手表账户同步请求 count=\(bundle.accounts.count)")
                return try? WatchWireEnvelope.accountBundle(bundle).encoded()
            } catch {
                GoCoRunLog.error(.sync, "响应手表账户同步请求失败 reason=\(GoCoRunLog.describe(error))")
                return try? WatchWireEnvelope.ack(.init(accountCount: 0, saved: false)).encoded()
            }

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

        case .pluginStateChange(let change):
            guard let state = PluginSourceState(rawValue: change.state),
                  let provider = MusicProvider(rawValue: change.sourceID),
                  let plugin = PluginManager.shared.owner(ofSource: provider.rawValue),
                  plugin.isApproved else {
                return try? WatchWireEnvelope.ack(.init(accountCount: 0, saved: false)).encoded()
            }
            PluginManager.shared.setState(state, for: provider.rawValue)
            guard PluginManager.shared.state(of: provider.rawValue) == state else {
                return try? WatchWireEnvelope.ack(.init(accountCount: 0, saved: false)).encoded()
            }
            pushPluginCatalog()
            return try? WatchWireEnvelope.ack(.init(accountCount: 0, saved: true)).encoded()

        case .pluginSearchRequest(let request):
            return await pluginSearchResponse(for: request)

        case .pluginLyricsRequest(let request):
            return await pluginLyricsResponse(for: request)

        case .pluginInstallRequest(let request):
            do {
                _ = try await PluginManager.shared.installFromBuiltInFeed(pluginID: request.pluginID)
                let catalog = currentPluginCatalog()
                pushPluginCatalog()
                return try? WatchWireEnvelope.pluginInstallResponse(.init(
                    requestID: request.requestID,
                    installed: true,
                    catalog: catalog
                )).encoded()
            } catch {
                return try? WatchWireEnvelope.pluginInstallResponse(.init(
                    requestID: request.requestID,
                    installed: false,
                    errorMessage: error.localizedDescription
                )).encoded()
            }

        case .pluginCatalogRequest(let request):
            return await pluginCatalogResponse(for: request)

        case .feedbackSyncRequest:
            return await encodedFeedbackSnapshot()

        case .feedbackSnapshot(let snapshot):
            guard let canonical = await FeedbackCenterModel.shared.applySyncSnapshot(snapshot) else {
                return nil
            }
            return try? WatchWireEnvelope.feedbackSnapshot(canonical).encoded()

        // The watch never sends these back; a cleanup request it echoes is
        // not ours to run.
        case .accountTransfer, .accountBundle, .remoteState, .offlineManifest,
             .customUnblockResponse, .ack, .playlistManifest, .offlineCleanupRequest,
             .playlistDeletion, .pluginCatalog, .pluginSearchResponse, .pluginLyricsResponse,
             .pluginInstallResponse, .pluginCatalogResponse:
            return nil
        }
    }

    private func pluginCatalogResponse(for request: WatchPluginCatalogRequest) async -> Data? {
        guard let provider = MusicProvider(rawValue: request.sourceID),
              let plugin = PluginManager.shared.owner(ofSource: provider.rawValue),
              plugin.isApproved,
              PluginManager.shared.state(of: provider.rawValue) != .disabled,
              PluginManager.shared.adapter(for: provider) != nil else {
            return try? WatchWireEnvelope.pluginCatalogResponse(.init(
                requestID: request.requestID,
                errorMessage: "请先在 iPhone 上启用此插件来源。"
            )).encoded()
        }
        do {
            switch request.action {
            case .userPlaylists:
                let lists = try await MusicProviderContext.scope(provider) {
                    try await PlatformMusicAPI.shared.userPlaylists()
                }
                var summaries = lists.map { summary in
                    WatchPluginPlaylistSummary(
                        watchID: PlatformMusicAPI.watchPlaylistIdentifier(Int64(summary.id)),
                        rawID: Int64(summary.id),
                        name: summary.name,
                        coverURL: summary.coverURL,
                        trackCount: summary.trackCount,
                        isLikedSongsList: summary.isLikedSongsList,
                        subscribed: summary.subscribed
                    )
                }
                while !summaries.isEmpty,
                      (try? WatchWireEnvelope.pluginCatalogResponse(.init(
                          requestID: request.requestID,
                          playlists: summaries
                      )).encoded()) == nil {
                    summaries.removeLast()
                }
                return try? WatchWireEnvelope.pluginCatalogResponse(.init(
                    requestID: request.requestID,
                    playlists: summaries
                )).encoded()

            case .playlistTracks(let rawPlaylistID):
                let detail = try await MusicProviderContext.scope(provider) {
                    try await NeteaseAPI.playlistDetail(id: Int(rawPlaylistID))
                }
                var tracks = detail.playlist.tracks.map { $0.projectedForWatch() }
                while !tracks.isEmpty,
                      (try? WatchWireEnvelope.pluginCatalogResponse(.init(
                          requestID: request.requestID,
                          tracks: tracks
                      )).encoded()) == nil {
                    tracks.removeLast()
                }
                return try? WatchWireEnvelope.pluginCatalogResponse(.init(
                    requestID: request.requestID,
                    tracks: tracks
                )).encoded()

            case .dailySongs:
                let rawTracks = try await MusicProviderContext.scope(provider) {
                    try await PlatformMusicAPI.shared.recommendations(fm: false)
                }
                var tracks = rawTracks.map { $0.projectedForWatch() }
                while !tracks.isEmpty,
                      (try? WatchWireEnvelope.pluginCatalogResponse(.init(
                          requestID: request.requestID,
                          tracks: tracks
                      )).encoded()) == nil {
                    tracks.removeLast()
                }
                return try? WatchWireEnvelope.pluginCatalogResponse(.init(
                    requestID: request.requestID,
                    tracks: tracks
                )).encoded()

            case .personalFM:
                let rawTracks = try await MusicProviderContext.scope(provider) {
                    try await PlatformMusicAPI.shared.recommendations(fm: true)
                }
                var tracks = rawTracks.map { $0.projectedForWatch() }
                while !tracks.isEmpty,
                      (try? WatchWireEnvelope.pluginCatalogResponse(.init(
                          requestID: request.requestID,
                          tracks: tracks
                      )).encoded()) == nil {
                    tracks.removeLast()
                }
                return try? WatchWireEnvelope.pluginCatalogResponse(.init(
                    requestID: request.requestID,
                    tracks: tracks
                )).encoded()

            case .likedTrackIDs:
                let favs = try await MusicProviderContext.scope(provider) {
                    try await PlatformMusicAPI.shared.favorites()
                }
                var ids = favs.map { $0.projectedForWatch().id }
                while !ids.isEmpty,
                      (try? WatchWireEnvelope.pluginCatalogResponse(.init(
                          requestID: request.requestID,
                          likedTrackIDs: ids
                      )).encoded()) == nil {
                    ids.removeLast()
                }
                return try? WatchWireEnvelope.pluginCatalogResponse(.init(
                    requestID: request.requestID,
                    likedTrackIDs: ids
                )).encoded()

            case .setFavorite(let rawTrack, let desired):
                let track = rawTrack.resolvedForCurrentDevice()
                PlatformMusicAPI.shared.restore(track)
                try await MusicProviderContext.scope(provider) {
                    try await PlatformMusicAPI.shared.like(id: track.id, liked: desired)
                }
                return try? WatchWireEnvelope.pluginCatalogResponse(.init(
                    requestID: request.requestID,
                    saved: true
                )).encoded()
            }
        } catch {
            return try? WatchWireEnvelope.pluginCatalogResponse(.init(
                requestID: request.requestID,
                errorMessage: error.localizedDescription
            )).encoded()
        }
    }

    private func pluginSearchResponse(for request: WatchPluginSearchRequest) async -> Data? {
        guard let provider = MusicProvider(rawValue: request.sourceID),
              PluginSourceDirectory.shared.descriptor(for: provider) != nil,
              PluginManager.shared.adapter(for: provider) != nil else {
            return try? WatchWireEnvelope.pluginSearchResponse(.init(
                requestID: request.requestID,
                errorMessage: "请先在 iPhone 上启用此插件来源。"
            )).encoded()
        }
        do {
            let type = NeteaseAPI.SearchType(rawValue: request.type) ?? .songs
            let limit = min(max(request.limit, 1), 50)
            let result = try await MusicProviderContext.scope(provider) {
                try await PlatformMusicAPI.shared.search(
                    request.keyword,
                    type: type,
                    limit: limit,
                    offset: max(request.offset, 0)
                )
            }
            var tracks = Array((result.songs ?? []).prefix(limit)).map {
                $0.projectedForWatch()
            }
            while !tracks.isEmpty,
                  (try? WatchWireEnvelope.pluginSearchResponse(.init(
                      requestID: request.requestID,
                      tracks: tracks
                  )).encoded()) == nil {
                tracks.removeLast()
            }
            return try? WatchWireEnvelope.pluginSearchResponse(.init(
                requestID: request.requestID,
                tracks: tracks
            )).encoded()
        } catch {
            return try? WatchWireEnvelope.pluginSearchResponse(.init(
                requestID: request.requestID,
                errorMessage: error.localizedDescription
            )).encoded()
        }
    }

    private func pluginLyricsResponse(for request: WatchPluginLyricsRequest) async -> Data? {
        let track = request.track.resolvedForCurrentDevice()
        let provider = track.provider
        guard PluginSourceDirectory.shared.descriptor(for: provider) != nil,
              PluginManager.shared.state(of: provider.rawValue) != .disabled else {
            return try? WatchWireEnvelope.pluginLyricsResponse(.init(
                requestID: request.requestID,
                errorMessage: "请先在 iPhone 上启用此插件来源。"
            )).encoded()
        }
        PlatformMusicAPI.shared.restore(track)
        do {
            let lyric = try await MusicProviderContext.scope(provider) {
                try await PlatformMusicAPI.shared.lyric(id: track.id)
            }
            let response = WatchPluginLyricsResponse(
                requestID: request.requestID,
                lyric: lyric
            )
            if let data = try? WatchWireEnvelope.pluginLyricsResponse(response).encoded() {
                return data
            }
            return try? WatchWireEnvelope.pluginLyricsResponse(.init(
                requestID: request.requestID,
                errorMessage: "歌词内容超出 Apple Watch 同步上限。"
            )).encoded()
        } catch {
            return try? WatchWireEnvelope.pluginLyricsResponse(.init(
                requestID: request.requestID,
                errorMessage: error.localizedDescription
            )).encoded()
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
        guard session.activationState == .activated else {
            sentPlaylistVersions[manifest.playlistID] = manifest.version
            pendingPlaylistVersions[manifest.playlistID] = manifest.version
            handedOffPlaylistVersions.removeValue(forKey: manifest.playlistID)
            markPlaylistDirty(manifest.playlistID)
            trackSyncResult(type: "watch_playlists", direction: "push", outcome: "queued", itemCount: manifest.members.count)
            activate()
            return
        }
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
            if session.isReachable {
                session.sendMessageData(payload, replyHandler: nil) { _ in
                    session.transferUserInfo([Self.playlistContextKey: payload])
                }
                trackSyncResult(type: "watch_playlists", direction: "push", outcome: "queued", itemCount: manifest.members.count)
            } else {
                session.transferUserInfo([Self.playlistContextKey: payload])
                trackSyncResult(type: "watch_playlists", direction: "push", outcome: "queued", itemCount: manifest.members.count)
            }
        } else {
            let outcome = sendPlaylistFile(manifest, session: session)
            trackSyncResult(
                type: "watch_playlists",
                direction: "push",
                outcome: outcome.outcome,
                errorCategory: outcome.errorCategory,
                itemCount: manifest.members.count
            )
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

    @discardableResult
    private func sendPlaylistFile(_ manifest: WatchPlaylistManifest, session: WCSession) -> (outcome: String, errorCategory: String?) {
        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-watch-xfer", isDirectory: true)
            .appendingPathComponent("playlists", isDirectory: true)
        let envelope = WatchPlaylistFileEnvelope(manifest: manifest)
        do {
            let url = try envelope.stage(manifest, in: stagingRoot)
            let metadata = try envelope.toTransferMetadata()
            _ = session.transferFile(url, metadata: metadata)
            return ("queued", nil)
        } catch {
            lastSyncError = error.localizedDescription
            return ("failed", TelemetryErrorClassifier.classifyNetwork(error))
        }
    }

    private func trackSyncResult(
        type: String,
        direction: String,
        outcome: String,
        errorCategory: String? = nil,
        itemCount: Int
    ) {
        var properties: [String: TelemetryValue] = [
            "sync_type": .string(type),
            "direction": .string(direction),
            "outcome": .string(outcome),
            "item_count_bucket": .string(TelemetryBuckets.count(itemCount)),
        ]
        if let errorCategory, !errorCategory.isEmpty {
            properties["error_category"] = .string(errorCategory)
        }
        TelemetryManager.shared.track(.syncResult, properties: properties)
    }

    private func trackWatchTransferFailure(
        sourcePlatform: String,
        encoding: String,
        byteCount: Int64?,
        duration: TimeInterval,
        failureReason: String
    ) {
        var properties: [String: TelemetryValue] = [
            "outcome": .string("failed"),
            "channel": .string("watch_connectivity"),
            "source_platform": .string(sourcePlatform),
            "encoding": .string(encoding),
            "duration_bucket": .string(TelemetryBuckets.duration(ms: Int(max(0, duration) * 1_000))),
            "failure_reason": .string(failureReason),
        ]
        if let byteCount, byteCount > 0 {
            properties["size_bucket"] = .string(TelemetryBuckets.bytes(byteCount))
        }
        TelemetryManager.shared.track(.watchTransferResult, properties: properties)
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
            if let record = byID[member.trackID] {
                if catchUp {
                    let hash = watchVersionHash(forLocalAssetHash: record.contentHash)
                    if transferTasks.tasks.contains(where: { $0.trackID == member.trackID && $0.assetHash == hash }) {
                        return nil
                    }
                    if awaitingReceiptTasks.shouldSkip(
                        trackID: member.trackID,
                        assetHash: hash,
                        sentVersion: sentTrackVersions[member.trackID]
                    ) {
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
            guard let platformTrack = member.platformTrack else { return nil }
            let canonical = platformTrack.resolvedForCurrentDevice()
            let watchID = member.trackID
            if catchUp {
                if transferTasks.tasks.contains(where: { $0.trackID == watchID }) {
                    return nil
                }
                if awaitingReceiptTasks.shouldSkip(
                    trackID: watchID,
                    assetHash: member.assetHash,
                    sentVersion: sentTrackVersions[watchID]
                ) {
                    return nil
                }
                if isStoredOnWatch(trackID: watchID, assetHash: member.assetHash) || watchStoredTrackIDs.contains(watchID) {
                    return nil
                }
                if let wanted = playlistIntent[watchID]?[playlist.id], !wanted.audioNeeded {
                    return nil
                }
            }
            return TransferRequest(
                track: canonical,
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
                artistNames: member.artistNames,
                stableKey: "local:\(record.identityHash)"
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
        let knownDate: Date
        if receipt.status == .failed {
            knownDate = storedStateDates[trackID] ?? .distantPast
        } else {
            knownDate = storedStateDates[trackID] ?? lastInventoryDate
        }
        guard receipt.storedAt >= knownDate else {
            GoCoRunLog.debug(.receipt, "忽略过期传输确认 trackID=\(trackID)")
            return
        }
        switch receipt.status {
        case .stored:
            // The receipt names the exact file version the watch stored. A
            // hash-less receipt (an older watch build) cannot vouch for a
            // version this sender named: adopting it would mark a newer
            // transfer as stored without any evidence.
            if receipt.assetHash == nil,
               inFlightTasks[trackID] != nil
                || awaitingReceiptTasks.isAwaiting(trackID: trackID)
                || sentTrackVersions[trackID] != nil {
                GoCoRunLog.debug(.receipt, "忽略缺少摘要的传输确认 trackID=\(trackID)")
                return
            }
            GoCoRunLog.info(
                .receipt,
                "收到 Apple Watch 保存确认 trackID=\(trackID) hasHash=\(receipt.assetHash?.isEmpty == false)"
            )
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
            if awaitingReceiptTasks.matchesReceipt(trackID: trackID, assetHash: receipt.assetHash) {
                awaitingReceiptTasks.remove(trackID: trackID)
            }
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
            GoCoRunLog.error(
                .receipt,
                "收到 Apple Watch 保存失败确认 trackID=\(trackID) kind=\(receipt.failureKind?.rawValue ?? "unknown") reason=\(receipt.failureReason ?? "unknown")"
            )
            watchFailures[trackID] = receipt.failureReason ?? String(localized: "Apple Watch 未能保存")
            let matchedAwaiting = awaitingReceiptTasks.matchesReceipt(trackID: trackID, assetHash: receipt.assetHash)
            let awaitingTask = matchedAwaiting ? awaitingReceiptTasks.remove(trackID: trackID)?.task : nil
            if var failed = inFlightTasks.removeValue(forKey: trackID)
                ?? awaitingTask
                ?? transferTasks.tasks.first(where: { $0.trackID == trackID }) {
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
        guard summary.updatedAt > lastInventoryDate else {
            GoCoRunLog.debug(.inventory, "忽略过期手表曲库快照 count=\(summary.storedHashes.count)")
            return
        }
        lastInventoryDate = summary.updatedAt
        let stored = summary.storedHashes
        watchStoredTrackIDs = summary.storedTrackIDs
        GoCoRunLog.info(
            .inventory,
            "已更新手表曲库快照 count=\(stored.count) availableBytes=\(summary.availableBytes.map(String.init) ?? "unknown")"
        )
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
            if transfers[index].isStored {
                transfers[index].progress = 1
                transfers[index].isFinished = true
            }
        }
        // Reconcile pending queue & intents when inventory confirms storage first
        // (e.g. inventory arrived before receipt or via applicationContext).
        var confirmedIDs: [Int] = []
        var intentUpdated = false
        for (trackID, storedHash) in stored where !storedHash.isEmpty {
            let isAwaiting = awaitingReceiptTasks.isAwaiting(trackID: trackID)
            let matchesAwaiting = awaitingReceiptTasks.isConfirmedByInventory(
                trackID: trackID,
                storedHash: storedHash,
                inventoryUpdatedAt: summary.updatedAt
            )
            let matchesQueued = transferTasks.tasks.first(where: { $0.trackID == trackID })?.assetHash == storedHash
            let matchesSent = sentTrackVersions[trackID] == storedHash
            let isPlatformWithoutVersion = transferTasks.tasks.first(where: { $0.trackID == trackID })?.assetHash == nil
                && inFlightTasks[trackID] == nil
                && !isAwaiting
            if matchesAwaiting || (!isAwaiting && (matchesQueued || matchesSent || isPlatformWithoutVersion)) {
                awaitingReceiptTasks.remove(trackID: trackID)
                inFlightTasks.removeValue(forKey: trackID)
                watchFailures[trackID] = nil
                confirmedIDs.append(trackID)
                if var perPlaylist = playlistIntent[trackID] {
                    for (playlistID, wanted) in perPlaylist where wanted.version == storedHash || !wanted.audioNeeded {
                        perPlaylist[playlistID]?.audioNeeded = false
                        intentUpdated = true
                    }
                    playlistIntent[trackID] = perPlaylist
                }
            }
        }
        if !confirmedIDs.isEmpty {
            transferTasks.remove(trackIDs: Set(confirmedIDs))
            persistTransferTasks()
        }
        for trackID in awaitingReceiptTasks.trackIDs where stored[trackID] == nil {
            guard let entry = awaitingReceiptTasks.entry(for: trackID),
                  summary.updatedAt > entry.handedOffAt else {
                continue
            }
            awaitingReceiptTasks.remove(trackID: trackID)
        }
        if intentUpdated {
            persistPlaylistIntent()
        }
        persistStoredState()
    }

    private func persistStoredState() {
        if !blockedLegacyPersistenceKeys.contains(Self.storedStateKey) {
            let snapshot = persistedStoredState
            UserDefaults.standard.set(try? JSONEncoder().encode(snapshot), forKey: Self.storedStateKey)
        }
        if !blockedLegacyPersistenceKeys.contains(Self.storedStateDatesKey) {
            UserDefaults.standard.set(
                try? JSONEncoder().encode(storedStateDates),
                forKey: Self.storedStateDatesKey
            )
        }
        UserDefaults.standard.set(lastInventoryDate, forKey: Self.lastInventoryDateKey)
    }

    private func loadStoredState() {
        if let data = UserDefaults.standard.data(forKey: Self.storedStateDatesKey) {
            if let dates = try? JSONDecoder().decode([Int: Date].self, from: data) {
                storedStateDates = dates
            } else {
                blockedLegacyPersistenceKeys.insert(Self.storedStateDatesKey)
                hasLegacyDecodeError = true
            }
        }
        if let last = UserDefaults.standard.object(forKey: Self.lastInventoryDateKey) as? Date {
            lastInventoryDate = last
        }
        guard let data = UserDefaults.standard.data(forKey: Self.storedStateKey) else { return }
        guard let snapshot = try? JSONDecoder().decode([Int: String?].self, from: data) else {
            blockedLegacyPersistenceKeys.insert(Self.storedStateKey)
            hasLegacyDecodeError = true
            return
        }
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
        case .setFavorite(let track, let desired):
            let canonical = track.resolvedForCurrentDevice()
            let currentlyLiked = AccountStore.shared.isLiked(canonical.id)
            if currentlyLiked != desired {
                await AccountStore.shared.toggleLike(trackID: canonical.id)
            }
        case .jumpToQueueIndex(let index):
            let activeQueue = player.shuffleEnabled && !player.shuffledQueue.isEmpty ? player.shuffledQueue : player.queue
            if activeQueue.indices.contains(index) {
                player.jumpTo(activeQueue[index])
            }
        case .playTracks(let tracks, let startIndex):
            let resolved = tracks.map { track -> Track in
                let canonical = track.resolvedForCurrentDevice()
                PlatformMusicAPI.shared.restore(canonical)
                return canonical
            }
            guard !resolved.isEmpty else { return }
            let startTrack = resolved.indices.contains(startIndex) ? resolved[startIndex] : resolved[0]
            player.play(tracks: resolved, source: .none, startAt: startTrack)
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
            let resolved = tracks.map { track -> Track in
                let canonical = track.resolvedForCurrentDevice()
                PlatformMusicAPI.shared.restore(canonical)
                return canonical
            }
            guard !resolved.isEmpty else { return }
            let startTrack = resolved.indices.contains(startIndex) ? resolved[startIndex] : resolved[0]
            player.play(tracks: resolved, source: .none, startAt: startTrack)
        }
    }

    private func resolveCustomUnblock(_ request: WatchCustomUnblockRequest) async -> WatchCustomUnblockResponse {
        let track = request.track.resolvedForCurrentDevice()
        if PluginSourceDirectory.shared.descriptor(for: track.provider) != nil {
            return await resolvePluginStream(for: track, request: request)
        }
        #if canImport(JavaScriptCore)
        if !PluginSourceDirectory.shared.audioSources.isEmpty {
            let resolution = await UnblockResolver.resolve(
                track,
                quality: request.quality,
                purpose: .playback,
                platformOrder: AggregateMode.shared.order
            )
            if let source = resolution.source,
               let url = remoteHTTPURL(source.url) {
                return WatchCustomUnblockResponse(
                    requestID: request.requestID,
                    streamURL: url,
                    quality: source.quality ?? request.quality,
                    bitrate: source.bitrate,
                    sourceName: source.displayName
                )
            }
        }
        #endif
        return WatchCustomUnblockResponse(
            requestID: request.requestID,
            streamURL: nil,
            errorMessage: "未找到可播放的音源。"
        )
    }

    private func resolvePluginStream(
        for track: Track,
        request: WatchCustomUnblockRequest
    ) async -> WatchCustomUnblockResponse {
        let provider = track.provider
        PlatformMusicAPI.shared.restore(track)
        if PluginManager.shared.adapter(for: provider) != nil {
            do {
                let data = try await MusicProviderContext.scope(provider) {
                    try await PlatformMusicAPI.shared.songURLs(
                        ids: [track.id],
                        level: request.quality.rawValue
                    ).first
                }
                if let data,
                   data.freeTrialInfo == nil,
                   data.code == nil || data.code == 200,
                   let address = data.url,
                   let url = track.remotePlaybackURL(address),
                   let remoteURL = remoteHTTPURL(url) {
                    return WatchCustomUnblockResponse(
                        requestID: request.requestID,
                        streamURL: remoteURL,
                        quality: data.resolvedAudioQuality ?? request.quality,
                        bitrate: data.br > 0 ? data.br : nil,
                        sourceName: provider.name
                    )
                }
            } catch is CancellationError {
                return WatchCustomUnblockResponse(
                    requestID: request.requestID,
                    streamURL: nil,
                    sourceName: provider.name,
                    errorMessage: CancellationError().localizedDescription
                )
            } catch {
                // Fall through to the other sources available on iPhone.
            }
        }

        let resolution = await UnblockResolver.resolve(
            track,
            quality: request.quality,
            purpose: .playback,
            platformOrder: AggregateMode.shared.order
        )
        if let source = resolution.source,
           let url = remoteHTTPURL(source.url) {
            return WatchCustomUnblockResponse(
                requestID: request.requestID,
                streamURL: url,
                quality: source.quality ?? request.quality,
                bitrate: source.bitrate,
                sourceName: source.displayName
            )
        }
        return WatchCustomUnblockResponse(
            requestID: request.requestID,
            streamURL: nil,
            sourceName: provider.name,
            errorMessage: resolution.failures.first?.reason ?? "未找到可播放的音源。"
        )
    }

    private func remoteHTTPURL(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else { return nil }
        return url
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
                self.replayReceivedApplicationContext(session)
                self.reconcileOutstandingTransfers(session)
                if !self.hasLegacyDecodeError {
                    self.cancelStaleOutstandingTransfers(session)
                    self.cleanStaleTransferArtifactsIfNeeded(session: session)
                    self.drainTransferQueue()
                }
                self.pushPluginCatalog()
                self.pushRemotePlaybackState(force: true)
            }
        }
    }

    private func replayReceivedApplicationContext(_ session: WCSession) {
        let context = session.receivedApplicationContext
        guard !context.isEmpty else { return }
        let payloads = [
            Self.accountsContextKey,
            Self.configContextKey,
            Self.legacyEnvelopeKey,
            Self.playlistContextKey,
            Self.pluginCatalogContextKey,
            Self.feedbackContextKey,
            Self.transferStateContextKey,
        ].compactMap { context[$0] as? Data }
        guard !payloads.isEmpty else { return }
        Task { @MainActor in
            for data in payloads {
                _ = await self.handleIncomingEnvelopeData(data)
            }
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let payloads = [
            Self.accountsContextKey,
            Self.configContextKey,
            Self.legacyEnvelopeKey,
            Self.playlistContextKey,
            Self.pluginCatalogContextKey,
            Self.feedbackContextKey,
            Self.transferStateContextKey,
        ].compactMap { applicationContext[$0] as? Data }
        guard !payloads.isEmpty else { return }
        let bytes = payloads.reduce(0) { $0 + $1.count }
        GoCoRunLog.debug(.watch, "收到上下文更新 payloads=\(payloads.count) bytes=\(bytes)")
        Task { @MainActor in
            for data in payloads {
                _ = await self.handleIncomingEnvelopeData(data)
            }
        }
    }

    nonisolated public func sessionDidBecomeInactive(_ session: WCSession) {
        GoCoRunLog.debug(.watch, "会话状态变更（未激活） paired=\(session.isPaired) installed=\(session.isWatchAppInstalled) reachable=\(session.isReachable) state=\(session.activationState.rawValue)")
    }

    nonisolated public func sessionDidDeactivate(_ session: WCSession) {
        GoCoRunLog.debug(.watch, "会话状态变更（已停用） paired=\(session.isPaired) installed=\(session.isWatchAppInstalled) reachable=\(session.isReachable) state=\(session.activationState.rawValue)")
        session.activate()
    }

    nonisolated public func sessionWatchStateDidChange(_ session: WCSession) {
        GoCoRunLog.debug(.watch, "会话状态变更（手表状态） paired=\(session.isPaired) installed=\(session.isWatchAppInstalled) reachable=\(session.isReachable) state=\(session.activationState.rawValue)")
        Task { @MainActor in
            self.refreshSessionFlags(session)
        }
    }

    nonisolated public func sessionReachabilityDidChange(_ session: WCSession) {
        GoCoRunLog.debug(.watch, "会话状态变更（可达性） paired=\(session.isPaired) installed=\(session.isWatchAppInstalled) reachable=\(session.isReachable) state=\(session.activationState.rawValue)")
        Task { @MainActor in
            self.refreshSessionFlags(session)
            if session.isReachable {
                self.pushRemotePlaybackState(force: true)
            }
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        GoCoRunLog.debug(.watch, "收到实时消息 bytes=\(messageData.count)")
        Task { @MainActor in
            _ = await self.handleIncomingEnvelopeData(messageData)
        }
    }

    nonisolated public func session(
        _ session: WCSession,
        didReceiveMessageData messageData: Data,
        replyHandler: @escaping (Data) -> Void
    ) {
        GoCoRunLog.debug(.watch, "收到消息回复 bytes=\(messageData.count)")
        Task { @MainActor in
            let reply = await self.handleIncomingEnvelopeData(messageData) ?? Data()
            replyHandler(reply)
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let payloads = [
            Self.accountsContextKey,
            Self.configContextKey,
            Self.legacyEnvelopeKey,
            Self.playlistContextKey,
            Self.pluginCatalogContextKey,
            Self.feedbackContextKey,
        ].compactMap { userInfo[$0] as? Data }
        guard !payloads.isEmpty else { return }
        let bytes = payloads.reduce(0) { $0 + $1.count }
        GoCoRunLog.debug(.watch, "收到后台传输消息 payloads=\(payloads.count) bytes=\(bytes)")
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
            if let error {
                GoCoRunLog.error(
                    .transfer,
                    "系统后台传输失败 trackID=\(manifest?.track.id ?? -1) reason=\(GoCoRunLog.describe(error))"
                )
            } else if let manifest {
                GoCoRunLog.info(
                    .transfer,
                    "已移交系统传输，等待确认 trackID=\(manifest.track.id) awaitingReceipt=true"
                )
            }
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
                    self.drainTransferQueue()
                    return
                }
                let nsError = error as NSError
                let isCancelledError = error is CancellationError
                    || (nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError)
                    || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)
                if !isCancelledError {
                    let sourcePlatform = manifest.sourceName == LocalTrackSource.sourceName ? "local" : manifest.provider.rawValue
                    self.trackWatchTransferFailure(
                        sourcePlatform: sourcePlatform,
                        encoding: self.syncConfig.qualityPolicy.transferEncoding.rawValue,
                        byteCount: manifest.byteCount > 0 ? manifest.byteCount : nil,
                        duration: manifest.duration,
                        failureReason: "send_failed"
                    )
                }
                self.watchFailures[trackID] = error.localizedDescription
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
            } else if error == nil, let manifest {
                // System handover finished; keep awaiting Watch validation receipt
                // (`awaitingConfirmation`) so `drainTransferQueue()` does not
                // immediately re-send the same version in a loop.
                let trackID = manifest.track.id
                let currentHash = self.inFlightTasks[trackID]?.assetHash ?? self.sentTrackVersions[trackID]
                let isSuperseded = manifest.assetHash != nil
                    && currentHash != nil
                    && manifest.assetHash != currentHash
                if !isSuperseded {
                    let handedOff = self.inFlightTasks.removeValue(forKey: trackID)
                        ?? self.transferTasks.tasks.first(where: { $0.trackID == trackID })
                    if !self.cancelledTrackIDs.contains(trackID) {
                        self.awaitingReceiptTasks.recordHandover(
                            trackID: trackID,
                            assetHash: manifest.assetHash ?? handedOff?.assetHash,
                            task: handedOff,
                            handedOffAt: Date()
                        )
                    }
                }
            }
            self.drainTransferQueue()
        }
    }
}
#endif
