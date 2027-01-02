import Combine
import GoCoMusicKit
import Foundation
#if os(watchOS)
import WatchKit
#endif

/// Hybrid Apple Watch offline audio & lyrics manager.
///
/// Storage location: `GoCoPaths.applicationSupport/WatchOffline/` (`isExcludedFromBackup = true`).
/// NEVER stores offline audio in `Caches/` or `QishuiAudio.directory`.
///
/// Supports two acquisition paths:
/// 1. Watch independent background downloads via `URLSessionConfiguration.background(withIdentifier:)`,
///    wired to `WKApplicationDelegate.handle(_:)` via `handleBackgroundURLSessionRefresh(_:)`.
/// 2. Companion file import received from iPhone via `WCSession.transferFile`.
/// 3. Qishui decrypted offline save using APFS copy-on-write (`copyItem`) before `discardWatchPreparation`.
@MainActor
public final class WatchOfflineManager: NSObject, ObservableObject {
    public static let shared = WatchOfflineManager()
    /// Must match the identifier the system hands back in
    /// `WKURLSessionRefreshBackgroundTask.sessionIdentifier`; the product
    /// supplies it through the watch Info.plist.
    public static var backgroundSessionIdentifier: String { GoCoIdentity.watchBackgroundSessionIdentifier }

    // Keep the setting from earlier GoCo installations.
    private static let configDefaultsKey = "comusic.watch.offlineConfig.v1"
    private static let deletedPlaylistsKey = "goco.watch.deletedPlaylists.v1"
    private static let pendingDownloadsFilename = "pending-downloads.json"

    private struct PendingDownloadMeta: Codable, Sendable {
        let track: Track
        let quality: String
        let format: OfflineAudioFormat
        let duration: TimeInterval
        let lyrics: LyricResponse?
        let playlistID: Int?
        let isPinned: Bool
        let downloadToken: String?
    }

    @Published public private(set) var items: [WatchOfflineItem] = []
    @Published public private(set) var activeDownloads: [Int: Double] = [:]
    @Published public private(set) var usedBytes: Int64 = 0
    @Published public private(set) var config: WatchOfflineSyncConfig
    /// Playlists the iPhone arranged, kept in their sent order so the watch
    /// can show every member before the audio arrives.
    @Published public private(set) var playlists: [WatchPlaylistManifest] = []
    @Published public private(set) var playlistStatusesByID: [Int: WatchPlaylistStatus] = [:]

    public var offlineTrackIDs: Set<Int> {
        Set(items.map(\.id))
    }

    private let store: WatchOfflineStore
    private var pendingDownloads: [Int: PendingDownloadMeta] = [:]
    private var activeDownloadTasks: [String: URLSessionDownloadTask] = [:]
    private var pendingDownloadsReadable = false
    private var didValidateOfflineStore = false
    private var hasLoadedState = false
    private var deletedPlaylists: [Int: Date] = [:]
    private var refreshRevision = 0
    private var itemIndices: [Int: Int] = [:]
    private var artworkDuringRefresh: [String: String]?
    private var backgroundSession: URLSession!
    nonisolated private let downloadImportTracker = WatchPendingWorkTracker()
    #if os(watchOS)
    private var pendingRefreshTasks: [WKURLSessionRefreshBackgroundTask] = []
    private var didFinishBackgroundEvents = false
    #endif

    public init(store: WatchOfflineStore = WatchOfflineStore()) {
        self.store = store
        if let data = UserDefaults.standard.data(forKey: Self.configDefaultsKey),
           let decoded = try? JSONDecoder().decode(WatchOfflineSyncConfig.self, from: data) {
            self.config = decoded.withoutTelemetry
        } else {
            self.config = WatchOfflineSyncConfig()
        }
        super.init()
        _ = loadPendingDownloads()
        if let data = UserDefaults.standard.data(forKey: Self.deletedPlaylistsKey),
           let decoded = try? JSONDecoder().decode([Int: Date].self, from: data) {
            deletedPlaylists = decoded
        }
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        // Allow cellular at the session level so live changes to
        // config.qualityPolicy.allowCellularDownloads take effect per request
        // without recreating the background URLSession.
        configuration.allowsCellularAccess = true
        self.backgroundSession = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        Task { await refreshState() }
    }

    // MARK: - Queries

    public func isOffline(trackID: Int) -> Bool {
        itemIndices[trackID] != nil
    }

    public func offlineItem(trackID: Int) -> WatchOfflineItem? {
        itemIndices[trackID].map { items[$0] }
    }

    public func storedArtworkURL(trackID: Int) -> URL? {
        guard let item = offlineItem(trackID: trackID) else { return nil }
        return store.storedArtworkURL(for: item)
    }

    // MARK: - Ordered Playlists

    /// Ordered membership of the playlists the iPhone arranged, in wire form.
    public func playlists() async -> [WatchPlaylistManifest] {
        (try? await store.playlists()) ?? []
    }

    public func playlist(id: Int) async -> WatchPlaylistManifest? {
        try? await store.playlist(id: id)
    }

    /// Which members are playable right now, in playlist order.
    public func playlistReadiness(playlistID: Int) async -> [WatchPlaylistMemberReadiness]? {
        try? await store.playlistReadiness(playlistID: playlistID)
    }

    public func playlistStatus(playlistID: Int) async -> WatchPlaylistStatus? {
        try? await store.playlistStatus(playlistID: playlistID)
    }

    func playablePlaylist(playlistID: Int, version: Int) async -> [(position: Int, track: Track)]? {
        guard let readiness = try? await store.playlistReadiness(playlistID: playlistID),
              let items = try? await store.playableItems(),
              let manifest = try? await store.playlist(id: playlistID),
              manifest.version == version,
              readiness.map(\.member) == manifest.members else { return nil }
        let stored = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { existing, _ in existing })
        return readiness.compactMap { entry in
            let member = entry.member
            guard entry.isReady, let item = stored[member.trackID],
                  member.assetHash == nil || item.assetHash == member.assetHash else { return nil }
            return (member.position, item.track)
        }
    }

    /// Confirms the old index and download state can be read before a transfer
    /// replaces assets or quota management removes any files.
    private func validateOfflineStorage() async throws {
        if !pendingDownloadsReadable && !loadPendingDownloads() {
            throw OfflineAudioError.database("无法读取 Apple Watch 下载记录")
        }
        guard !didValidateOfflineStore else { return }
        try await store.validateExistingData()
        didValidateOfflineStore = true
    }

    /// Applies a manifest and tells the iPhone how much is now playable.
    /// Membership is versioned in the store; an older send is ignored.
    public func applyPlaylistManifest(_ manifest: WatchPlaylistManifest) async {
        guard manifest.updatedAt > (deletedPlaylists[manifest.playlistID] ?? .distantPast) else { return }
        guard (try? await validateOfflineStorage()) != nil else { return }
        guard manifest.updatedAt > (deletedPlaylists[manifest.playlistID] ?? .distantPast) else { return }
        guard let applied = try? await store.applyPlaylistManifest(manifest) else { return }
        await refreshState()
        reportPlaylistStatuses(only: applied.playlistID)
    }

    /// Pushes the readiness of every known playlist to the iPhone.
    public func reportPlaylistStatuses(only playlistID: Int? = nil) {
        Task { [weak self] in
            guard let self else { return }
            let statuses: [WatchPlaylistStatus]
            if let playlistID {
                guard let status = await self.playlistStatus(playlistID: playlistID) else { return }
                statuses = [status]
            } else {
                statuses = (try? await self.store.playlistStatuses()) ?? []
            }
            guard !statuses.isEmpty else { return }
            WatchCompanionClient.shared.sendPlaylistStatuses(statuses)
        }
    }

    public func isOffline(_ track: Track) -> Bool {
        isOffline(trackID: track.id)
    }

    public func refreshState() async {
        refreshRevision += 1
        let revision = refreshRevision
        artworkDuringRefresh = [:]
        defer { if revision == refreshRevision { artworkDuringRefresh = nil } }
        do {
            var loadedItems = try await store.playableItems()
            let loadedPlaylists = try await store.playlists()
            let loadedStatuses = try await store.playlistStatuses()
            guard revision == refreshRevision else { return }
            // A sidecar may have committed after playableItems took its snapshot.
            if let covers = artworkDuringRefresh, !covers.isEmpty {
                for index in loadedItems.indices {
                    if let name = covers[loadedItems[index].fileName] { loadedItems[index].artworkFileName = name }
                }
            }
            hasLoadedState = true
            if items != loadedItems {
                items = loadedItems
                itemIndices = Dictionary(
                    loadedItems.indices.map { (loadedItems[$0].id, $0) },
                    uniquingKeysWith: { existing, _ in existing }
                )
                usedBytes = loadedItems.reduce(0) { $0 + $1.byteCount }
            }
            if playlists != loadedPlaylists { playlists = loadedPlaylists }
            let statuses = Dictionary(loadedStatuses.map { ($0.playlistID, $0) }, uniquingKeysWith: { existing, _ in existing })
            playlistStatusesByID = statuses
        } catch {
            // Preserve previous snapshot on transient storage read errors.
        }
    }

    // MARK: - Safe Playback Leases

    /// Returns a safe playback lease pointing into `WatchOffline/audio/`.
    /// Releasing this lease NEVER deletes an offline file.
    public func acquireOfflinePlayback(for track: Track) async -> OfflinePlaybackLease? {
        try? await store.acquirePlaybackLease(trackID: track.id)
    }

    public func releaseOfflinePlayback(_ lease: OfflinePlaybackLease) async {
        try? await store.releasePlaybackLease(lease)
    }

    // MARK: - Lyrics Cache

    public func offlineLyrics(for trackID: Int) -> LyricResponse? {
        let lyricsFile = store.directory
            .appendingPathComponent("lyrics", isDirectory: true)
            .appendingPathComponent("\(trackID).json")
        guard let data = try? Data(contentsOf: lyricsFile) else { return nil }
        return try? JSONDecoder().decode(LyricResponse.self, from: data)
    }

    public func saveLyrics(_ lyrics: LyricResponse, for trackID: Int) {
        Task {
            try? await store.saveLyrics(lyrics, for: trackID)
            await refreshState()
        }
    }

    // MARK: - Path 1: Independent Watch Background Download

    public func enqueueDownload(
        _ track: Track,
        from url: URL,
        quality: AudioQuality = .standard,
        format: OfflineAudioFormat = .m4a,
        duration: TimeInterval,
        lyrics: LyricResponse? = nil,
        playlistID: Int? = nil,
        isPinned: Bool = true
    ) {
        guard pendingDownloadsReadable || loadPendingDownloads() else { return }
        let downloadToken = UUID().uuidString
        let meta = PendingDownloadMeta(
            track: track,
            quality: quality.rawValue,
            format: format,
            duration: duration > 0 ? duration : max(track.duration, 1),
            lyrics: lyrics,
            playlistID: playlistID,
            isPinned: isPinned,
            downloadToken: downloadToken
        )
        pendingDownloads[track.id] = meta
        savePendingDownloads()
        activeDownloads[track.id] = 0

        cancelTrackedDownloadTasks(for: track.id, excludingToken: downloadToken)
        Task { [weak self] in
            await self?.cancelBackgroundDownloadTasks(for: track.id, excludingToken: downloadToken)
        }

        var request = URLRequest(url: url)
        request.allowsCellularAccess = config.qualityPolicy.allowCellularDownloads
        let task = backgroundSession.downloadTask(with: request)
        task.taskDescription = Self.makeDownloadTaskDescription(trackID: track.id, token: downloadToken)
        activeDownloadTasks[downloadToken] = task
        task.resume()
    }

    #if os(watchOS)
    public func handleBackgroundURLSessionRefresh(_ task: WKURLSessionRefreshBackgroundTask) {
        guard task.sessionIdentifier == Self.backgroundSessionIdentifier else {
            task.setTaskCompletedWithSnapshot(false)
            return
        }
        pendingRefreshTasks.append(task)
        // Touch backgroundSession so delegate callbacks are delivered for any completed tasks.
        _ = backgroundSession
        completePendingRefreshTasksIfIdle()
    }
    #endif

    // MARK: - Path 2: Companion iPhone Transfer Import

    /// Publish only the cover of an already playable audio version. A staged
    /// cover will appear with the audio when its import completes.
    public func storeArtworkSidecar(_ sidecar: WatchOfflineArtworkSidecar, at fileURL: URL) async {
        guard let updated = try? await store.saveArtwork(
            from: fileURL,
            trackID: sidecar.trackID,
            fileName: sidecar.fileName,
            expectedAssetHash: sidecar.trackAssetHash
        ) else { return }
        artworkDuringRefresh?[updated.fileName] = updated.artworkFileName
        guard let index = itemIndices[updated.id], items[index].fileName == updated.fileName,
              items[index].artworkFileName != updated.artworkFileName else { return }
        items[index].artworkFileName = updated.artworkFileName
    }

    /// The stored 300×300 cover for a track, if one arrived with its audio.
    public func artworkFileURL(trackID: Int) async -> URL? {
        guard let item = try? await store.item(trackID: trackID) else { return nil }
        return await store.artworkFileURL(for: item)
    }

    /// Marks a received file as one the user expects on the watch, so the
    /// next cold-start sweep adopts it instead of reclaiming it. A file
    /// still in transit when the app is killed has no record yet; a bare
    /// re-send would only be needed on the iPhone's next drain.
    private var receivedTrackIDs: Set<Int> = []

    /// Tracks this launch has imported from the iPhone. They join the
    /// cold-start keep-set so a manifest that has not arrived yet (or a
    /// receipt the iPhone never read) cannot make the sweep delete a file
    /// the watch just finished storing.
    public var recentlyImportedTrackIDs: Set<Int> { receivedTrackIDs }

    /// The tracks the resume point names, provided by the playback
    /// coordinator. A cleanup must never reclaim their bytes.
    public var currentCheckpointTrackIDs: (() -> Set<Int>)?

    public func importTransferredFile(at fileURL: URL, manifest: WatchOfflineTransferManifest) async throws {
        GoCoRunLog.debug(.watch, "开始导入离线音频 trackID=\(manifest.track.id) format=\(manifest.format.rawValue) quality=\(manifest.quality) bytes=\(manifest.byteCount) hasHash=\(manifest.assetHash?.isEmpty == false)")
        try await validateOfflineStorage()
        _ = try await store.importAudio(
            from: fileURL,
            track: manifest.track,
            provider: manifest.provider,
            sourceName: manifest.sourceName,
            quality: manifest.quality,
            format: manifest.format,
            duration: manifest.duration,
            assetHash: manifest.assetHash,
            lyrics: manifest.lyrics,
            playlistID: manifest.playlistID,
            isPinned: manifest.isPinned,
            copySource: false,
            storageLimit: config.storageLimit,
            protectedTrackIDs: resumeProtectionTrackIDs()
        )
        receivedTrackIDs.insert(manifest.track.id)
        GoCoRunLog.info(
            .watch,
            "已保存离线音频 trackID=\(manifest.track.id) bytes=\(manifest.byteCount)"
        )
        await refreshState()
        reportPlaylistStatuses()
    }

    /// Tells the iPhone what the watch holds (including files adopted without
    /// a hash) and which tracks its resume point still names, so the iPhone's
    /// keep-set never drops a file the watch would resume. The inventory
    /// carries the hashes; this carries the membership.
    public func reportOfflineTransferState(checkpointTrackIDs: Set<Int>) async {
        guard let summary = await inventorySummary() else { return }
        WatchCompanionClient.shared.sendOfflineInventory(summary)
        let state = WatchWireEnvelope.WatchOfflineTransferState(
            storedTrackIDs: summary.storedTrackIDs,
            checkpointTrackIDs: checkpointTrackIDs
        )
        WatchCompanionClient.shared.sendOfflineTransferState(state)
    }

    /// Sends only the small resume-point membership during routine playback
    /// checkpoint saves. The full inventory is reported when storage changes.
    public func reportCheckpointState(_ checkpointTrackIDs: Set<Int>) async {
        if !hasLoadedState {
            await refreshState()
        }
        guard hasLoadedState else { return }
        let state = WatchWireEnvelope.WatchOfflineTransferState(
            storedTrackIDs: offlineTrackIDs,
            checkpointTrackIDs: checkpointTrackIDs
        )
        WatchCompanionClient.shared.sendOfflineTransferState(state)
    }

    /// Whether an audio this size can be stored right now: the watch's own
    /// copy of the iPhone's admission rule (free space minus the import
    /// guard band). The iPhone pre-checks before queueing, but the watch
    /// answers the real question, and a receipt naming insufficient space is
    /// what makes the row offer clean-up instead of a silent queue.
    public func canStore(bytes: Int64) -> Bool {
        guard bytes > 0, let available = Self.availableStorageBytes() else { return true }
        return available - bytes >= WatchOfflineStore.defaultMinimumFreeBytes
    }

    /// Free bytes the system reports for the watch volume. watchOS can make
    /// `volumeAvailableCapacity` negative, so use the same file-system free
    /// size the offline store admits downloads against.
    private static func availableStorageBytes() -> Int64? {
        guard let values = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
              let free = values[.systemFreeSize] as? NSNumber
        else { return nil }
        return max(free.int64Value, 0)
    }

    /// The cold-start Mark-and-Sweep. `keepingTrackIDs` are the tracks a
    /// playlist manifest or the playback checkpoint names; files for those
    /// without a record are adopted, everything else is reclaimed.
    public func collectOrphans(keepingTrackIDs: Set<Int>) async {
        guard (try? await validateOfflineStorage()) != nil else { return }
        let leasedFileNames = (try? await store.leasedFileNames()) ?? []
        let report = (try? await store.collectOrphans(
            keepingTrackIDs: keepingTrackIDs,
            keepingFileNames: leasedFileNames
        )) ?? WatchOfflineCollectionReport(
            adoptedTrackIDs: [], removedFileNames: [], droppedTrackIDs: [], reclaimedBytes: 0)
        guard !report.isEmpty else { return }
        await refreshState()
        // The iPhone must stop claiming what this sweep removed, and a
        // playlist whose count changed must report its new readiness.
        reportInventory()
        reportPlaylistStatuses()
    }

    /// What the watch currently holds and how much room is left, for the
    /// iPhone's capacity pre-check and "已在手表" display.
    public func inventorySummary() async -> WatchOfflineInventorySummary? {
        // A prior read may resume after a newer import or deletion. Stamp
        // before the actor hop so it cannot supersede that newer state.
        let updatedAt = Date()
        guard let items = try? await store.playableItems() else { return nil }
        // Every playable item is listed, even one stored without a hash: the
        // iPhone reads absence as "not on the watch", so it must not omit a
        // file the user can play. `""` stands for "stored, version unknown".
        let hashes = Dictionary(
            items.map { item in (item.id, item.assetHash ?? "") },
            uniquingKeysWith: { existing, _ in existing }
        )
        let used = items.reduce(Int64(0)) { $0 + $1.byteCount }
        let available = Self.availableStorageBytes()
        let summaries = items.map { item in
            WatchStoredTrackSummary(
                trackID: item.id,
                title: item.track.name,
                artist: item.track.artistNames,
                sourceName: item.sourceName,
                byteCount: item.byteCount,
                stableKey: item.track.watchIdentityKey ?? item.track.platformIdentityKey
            )
        }
        // Keep the full snapshot for file delivery. Only the wire transport
        // can drop optional display rows to fit an inline envelope.
        return WatchOfflineInventorySummary(
            storedHashes: hashes,
            usedBytes: used,
            availableBytes: available,
            updatedAt: updatedAt,
            storedTracks: summaries
        )
    }

    // MARK: - Path 3: Qishui Decrypted Offline Save (APFS CoW before discardWatchPreparation)

    /// Clones a decrypted Qishui audio file into `WatchOffline/` via `copyItem` (APFS CoW)
    /// BEFORE the caller invokes `QishuiMusicAPI.shared.discardWatchPreparation(trackID:quality:)`.
    public func saveQishuiDecryptedOffline(
        track: Track,
        preparedFileURL: URL,
        quality: AudioQuality = .standard,
        duration: TimeInterval,
        lyrics: LyricResponse? = nil,
        playlistID: Int? = nil,
        isPinned: Bool = true
    ) async throws {
        let stagedSize = Self.fileSizeBytes(at: preparedFileURL)
        do {
            try await validateOfflineStorage()
            let imported = try await store.importAudio(
                from: preparedFileURL,
                track: track,
                provider: .qishui,
                quality: quality.rawValue,
                format: .m4a,
                duration: duration > 0 ? duration : max(track.duration, 1),
                lyrics: lyrics,
                playlistID: playlistID,
                isPinned: isPinned,
                copySource: true,
                storageLimit: config.storageLimit,
                protectedTrackIDs: resumeProtectionTrackIDs()
            )
            await refreshState()
            reportInventory()
            reportPlaylistStatuses()
            Self.trackTransferResult(
                channel: "qishui_cow",
                outcome: "stored",
                sourcePlatform: MusicProvider.qishui.rawValue,
                byteCount: imported.byteCount > 0 ? imported.byteCount : stagedSize
            )
        } catch {
            if !(error is CancellationError) {
                Self.trackTransferResult(
                    channel: "qishui_cow",
                    outcome: "failed",
                    sourcePlatform: MusicProvider.qishui.rawValue,
                    byteCount: stagedSize,
                    failureReason: Self.telemetryTransferFailureReason(for: error)
                )
            }
            throw error
        }
    }

    /// Imports a locally cached audio file (e.g. Bilibili DASH cache) into
    /// `WatchOffline/` via `copyItem` without requiring a direct remote download.
    public func saveLocalAudioOffline(
        track: Track,
        localFileURL: URL,
        provider: MusicProvider,
        quality: AudioQuality = .standard,
        format: OfflineAudioFormat = .m4a,
        duration: TimeInterval,
        lyrics: LyricResponse? = nil,
        playlistID: Int? = nil,
        isPinned: Bool = true
    ) async throws {
        let stagedSize = Self.fileSizeBytes(at: localFileURL)
        do {
            try await validateOfflineStorage()
            let imported = try await store.importAudio(
                from: localFileURL,
                track: track,
                provider: provider,
                quality: quality.rawValue,
                format: format,
                duration: duration > 0 ? duration : max(track.duration, 1),
                lyrics: lyrics,
                playlistID: playlistID,
                isPinned: isPinned,
                copySource: true,
                storageLimit: config.storageLimit,
                protectedTrackIDs: resumeProtectionTrackIDs()
            )
            await refreshState()
            reportInventory()
            reportPlaylistStatuses()
            Self.trackTransferResult(
                channel: "watch_direct_download",
                outcome: "stored",
                sourcePlatform: provider.rawValue,
                byteCount: imported.byteCount > 0 ? imported.byteCount : stagedSize
            )
        } catch {
            if !(error is CancellationError) {
                Self.trackTransferResult(
                    channel: "watch_direct_download",
                    outcome: "failed",
                    sourcePlatform: provider.rawValue,
                    byteCount: stagedSize,
                    failureReason: Self.telemetryTransferFailureReason(for: error)
                )
            }
            throw error
        }
    }

    // MARK: - Deletion, Quota & Config

    public func removeTrack(trackID: Int) async {
        activeDownloads[trackID] = nil
        pendingDownloads[trackID] = nil
        savePendingDownloads()
        cancelTrackedDownloadTasks(for: trackID, excludingToken: nil)
        await cancelBackgroundDownloadTasks(for: trackID, excludingToken: nil)
        try? await store.removeTrack(trackID: trackID)
        await refreshState()
        reportInventory()
        reportPlaylistStatuses()
    }

    public func removePlaylist(playlistID: Int) async {
        try? await store.removePlaylist(playlistID: playlistID)
        try? await store.removePlaylistRecord(playlistID: playlistID)
        await refreshState()
        reportInventory()
        reportPlaylistStatuses()
    }

    /// The iPhone deleted a playlist. The watch's copy of the membership goes,
    /// and so does each stored item's tag for it, so the offline view cannot
    /// keep listing a playlist the watch can never open. The audio is left
    /// alone: a file may still be the resume point's current track, so the
    /// cold-start sweep / quota reclaims it later.
    public func dropPlaylistFromIPhone(_ deletion: WatchPlaylistDeletion) async {
        guard (try? await validateOfflineStorage()) != nil,
              let stored = try? await store.playlists() else { return }
        let playlistID = deletion.playlistID
        if let current = stored.first(where: { $0.playlistID == playlistID }),
           current.updatedAt > deletion.deletedAt { return }
        if deletion.deletedAt > (deletedPlaylists[playlistID] ?? .distantPast) {
            deletedPlaylists[playlistID] = deletion.deletedAt
            if let data = try? JSONEncoder().encode(deletedPlaylists) {
                UserDefaults.standard.set(data, forKey: Self.deletedPlaylistsKey)
            }
        }
        do {
            try await store.removePlaylistMembership(playlistID: playlistID)
            await refreshState()
            reportPlaylistStatuses()
        } catch {
            // A repeated deletion retries the store mutation.
        }
    }

    public func clearUnpinnedCache() async {
        guard (try? await validateOfflineStorage()) != nil else { return }
        _ = try? await store.clearUnpinned(protectedTrackIDs: resumeProtectionTrackIDs())
        await refreshState()
        reportInventory()
        reportPlaylistStatuses()
    }

    /// The iPhone's "清理手表" on an "空间不足" row. The resume point is kept:
    /// its files are pinned before anything is dropped, so the next cold start
    /// can still continue where it left off. The pins stay until that resume
    /// point is dropped or the cleanup runs again, because a second cleanup
    /// this launch must not free the file the first one protected — and a
    /// snapshot of the checkpoint is stale after the next 15-second tick.
    /// A fresh inventory (with the new free space) lets the iPhone retry.
    public func runCleanupRequest(_ request: WatchOfflineCleanupRequest) async {
        switch request.scope {
        case .unpinned: await clearUnpinnedCache()
        }
    }

    /// Tracks this launch's cleanup must never reclaim. Kept in memory and
    /// passed to the store as a transient protection set, never persisted as
    /// `isPinned`.
    private var resumePins: Set<Int> = []

    private func resumeProtectionTrackIDs() -> Set<Int> {
        var ids = currentCheckpointTrackIDs?() ?? []
        ids.formUnion(resumePins)
        return ids
    }

    /// Remembers the resume point's tracks for this launch. Protection is
    /// transient; it must not permanently pin the whole playback queue.
    public func pinResumeTracks(_ trackIDs: Set<Int>) async {
        resumePins.formUnion(trackIDs)
    }

    /// Deletions and the storage-limit check can remove files without the
    /// iPhone seeing a receipt; a fresh inventory is what lets it drop a stale
    /// "已在手表" and offer the track for transfer again.
    private func reportInventory() {
        Task { [weak self] in
            guard let summary = await self?.inventorySummary() else { return }
            WatchCompanionClient.shared.sendOfflineInventory(summary)
        }
    }

    public func updateStorageLimit(_ limit: WatchStorageLimit) async {
        config.storageLimit = limit
        config.updatedAt = Date()
        persistConfig()
        await enforceStorageQuota()
    }

    public func applySyncConfig(_ incoming: WatchOfflineSyncConfig) async {
        // An older phone may still send an undated opt-out. Never treat
        // the media settings timestamp as the time the toggle was changed.
        if incoming.telemetryEnabled == false {
            TelemetryManager.shared.applySyncedEnabled(false)
        }
        guard incoming.updatedAt >= config.updatedAt else { return }
        config = incoming.withoutTelemetry
        persistConfig()
        await enforceStorageQuota()
    }

    public func enforceStorageQuota() async {
        guard (try? await validateOfflineStorage()) != nil else { return }
        let evicted = (try? await store.enforceQuota(
            limit: config.storageLimit,
            protectedTrackIDs: resumeProtectionTrackIDs()
        )) ?? []
        await refreshState()
        // Eviction is a real deletion: the iPhone must stop claiming those
        // tracks are still on the watch.
        if !evicted.isEmpty {
            reportInventory()
            reportPlaylistStatuses()
        }
    }

    // MARK: - Private Persistence

    private func persistConfig() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.configDefaultsKey)
        }
    }

    private var pendingDownloadsURL: URL {
        store.directory.appendingPathComponent(Self.pendingDownloadsFilename)
    }

    private func loadPendingDownloads() -> Bool {
        do {
            let data = try Data(contentsOf: pendingDownloadsURL)
            pendingDownloads = try JSONDecoder().decode([Int: PendingDownloadMeta].self, from: data)
            pendingDownloadsReadable = true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            pendingDownloadsReadable = true
        } catch {
            pendingDownloadsReadable = false
        }
        return pendingDownloadsReadable
    }

    private func savePendingDownloads() {
        guard pendingDownloadsReadable else { return }
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(pendingDownloads) {
            try? data.write(to: pendingDownloadsURL, options: .atomic)
        }
    }

    private nonisolated static func makeDownloadTaskDescription(trackID: Int, token: String) -> String {
        "\(trackID):\(token)"
    }

    private nonisolated static func parseDownloadTaskDescription(_ description: String?) -> (trackID: Int, token: String?)? {
        guard let description, !description.isEmpty else { return nil }
        if let separator = description.firstIndex(of: ":") {
            let idPart = description[..<separator]
            let tokenPart = description[description.index(after: separator)...]
            guard let trackID = Int(idPart), !tokenPart.isEmpty else { return nil }
            return (trackID, String(tokenPart))
        }
        guard let trackID = Int(description) else { return nil }
        return (trackID, nil)
    }

    private func isCurrentDownload(trackID: Int, token: String?) -> Bool {
        guard let meta = pendingDownloads[trackID] else { return false }
        if let token {
            return meta.downloadToken == token
        }
        return meta.downloadToken == nil
    }

    private func cancelTrackedDownloadTasks(for trackID: Int, excludingToken: String?) {
        let matching = activeDownloadTasks.filter { token, task in
            guard let parsed = Self.parseDownloadTaskDescription(task.taskDescription),
                  parsed.trackID == trackID else { return false }
            return excludingToken == nil || token != excludingToken
        }
        for (token, task) in matching {
            task.cancel()
            activeDownloadTasks.removeValue(forKey: token)
        }
    }

    private func cancelBackgroundDownloadTasks(for trackID: Int, excludingToken: String?) async {
        let tasks = await backgroundSession.allTasks
        let currentToken = pendingDownloads[trackID]?.downloadToken
        for task in tasks {
            guard let parsed = Self.parseDownloadTaskDescription(task.taskDescription),
                  parsed.trackID == trackID else { continue }
            if let excludingToken, parsed.token == excludingToken { continue }
            if let currentToken, parsed.token == currentToken { continue }
            task.cancel()
        }
    }

    private nonisolated static func stageCompletedDownload(from location: URL, trackID: Int, format: OfflineAudioFormat) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-watch-bg-downloads", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent("\(trackID)-\(UUID().uuidString).\(format.rawValue)")
            try FileManager.default.moveItem(at: location, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    private nonisolated static func fileSizeBytes(at url: URL) -> Int64? {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize, size >= 0 {
            return Int64(size)
        }
        return (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    private nonisolated static func telemetryTransferFailureReason(for error: Error) -> String {
        if let offline = error as? OfflineAudioError {
            switch offline {
            case .insufficientSpace: return "insufficient_space"
            case .invalidAudio, .incomplete, .checksumMismatch, .changedResource, .invalidResource, .unavailable:
                return "unreadable"
            case .invalidResponse:
                return "network"
            case .busy, .retained, .database:
                return "other"
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotWriteToFile, .resourceUnavailable: return "other"
            default: return "network"
            }
        }
        return TelemetryErrorClassifier.classifyTransferFailure(error.localizedDescription)
    }

    private static func trackTransferResult(
        channel: String,
        outcome: String,
        sourcePlatform: String? = nil,
        byteCount: Int64? = nil,
        failureReason: String? = nil
    ) {
        var properties: [String: TelemetryValue] = [
            "channel": .string(channel),
            "outcome": .string(outcome),
        ]
        if let sourcePlatform, !sourcePlatform.isEmpty {
            properties["source_platform"] = .string(sourcePlatform)
        }
        if let byteCount, byteCount > 0 {
            properties["size_bucket"] = .string(TelemetryBuckets.bytes(byteCount))
        }
        if let failureReason, !failureReason.isEmpty {
            properties["failure_reason"] = .string(failureReason)
        }
        TelemetryManager.shared.track(.watchTransferResult, properties: properties)
    }
}

// MARK: - URLSessionDownloadDelegate

extension WatchOfflineManager: URLSessionDownloadDelegate {
    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let parsed = Self.parseDownloadTaskDescription(downloadTask.taskDescription),
              totalBytesExpectedToWrite > 0 else { return }
        let progress = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
        Task { @MainActor [weak self] in
            guard let self, self.isCurrentDownload(trackID: parsed.trackID, token: parsed.token) else { return }
            self.activeDownloads[parsed.trackID] = progress
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let parsed = Self.parseDownloadTaskDescription(downloadTask.taskDescription) else { return }
        let trackID = parsed.trackID
        let token = parsed.token
        // Synchronously move out of URLSession's ephemeral temp location before this method returns.
        guard let staged = Self.stageCompletedDownload(from: location, trackID: trackID, format: .m4a) else {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let token { self.activeDownloadTasks.removeValue(forKey: token) }
                guard self.isCurrentDownload(trackID: trackID, token: token) else { return }
                let sourcePlatform = self.pendingDownloads[trackID]?.track.provider.rawValue
                self.activeDownloads[trackID] = nil
                self.pendingDownloads[trackID] = nil
                self.savePendingDownloads()
                Self.trackTransferResult(
                    channel: "watch_direct_download",
                    outcome: "failed",
                    sourcePlatform: sourcePlatform,
                    failureReason: "unreadable"
                )
            }
            return
        }
        let stagedSize = Self.fileSizeBytes(at: staged)
        let tracker = downloadImportTracker
        tracker.begin()
        Task { @MainActor [weak self] in
            defer {
                try? FileManager.default.removeItem(at: staged)
                if let self {
                    if let token { self.activeDownloadTasks.removeValue(forKey: token) }
                    if self.isCurrentDownload(trackID: trackID, token: token) {
                        self.activeDownloads[trackID] = nil
                        self.pendingDownloads[trackID] = nil
                        self.savePendingDownloads()
                    }
                }
                tracker.end()
                self?.completePendingRefreshTasksIfIdle()
            }
            guard let self else { return }
            guard self.isCurrentDownload(trackID: trackID, token: token),
                  let meta = self.pendingDownloads[trackID] else { return }
            let sourcePlatform = meta.track.provider.rawValue
            do {
                try await self.validateOfflineStorage()
                guard self.isCurrentDownload(trackID: trackID, token: token) else { return }
                let imported = try await self.store.importAudio(
                    from: staged,
                    track: meta.track,
                    provider: meta.track.provider,
                    quality: meta.quality,
                    format: meta.format,
                    duration: meta.duration,
                    lyrics: meta.lyrics,
                    playlistID: meta.playlistID,
                    isPinned: meta.isPinned,
                    copySource: false,
                    storageLimit: self.config.storageLimit,
                    protectedTrackIDs: self.resumeProtectionTrackIDs()
                )
                await self.refreshState()
                self.reportInventory()
                self.reportPlaylistStatuses()
                Self.trackTransferResult(
                    channel: "watch_direct_download",
                    outcome: "stored",
                    sourcePlatform: sourcePlatform,
                    byteCount: imported.byteCount > 0 ? imported.byteCount : stagedSize
                )
            } catch {
                if !(error is CancellationError) {
                    Self.trackTransferResult(
                        channel: "watch_direct_download",
                        outcome: "failed",
                        sourcePlatform: sourcePlatform,
                        byteCount: stagedSize,
                        failureReason: Self.telemetryTransferFailureReason(for: error)
                    )
                }
            }
        }
    }

    nonisolated public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let parsed = Self.parseDownloadTaskDescription(task.taskDescription) else { return }
        let trackID = parsed.trackID
        let token = parsed.token
        guard let error else {
            if let token {
                Task { @MainActor [weak self] in
                    self?.activeDownloadTasks.removeValue(forKey: token)
                }
            }
            return
        }
        let isCancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
        if !isCancelled {
            GoCoRunLog.error(.watch, "后台下载失败 trackID=\(trackID) reason=\(GoCoRunLog.describe(error))")
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let token { self.activeDownloadTasks.removeValue(forKey: token) }
            guard self.isCurrentDownload(trackID: trackID, token: token) else { return }
            let sourcePlatform = self.pendingDownloads[trackID]?.track.provider.rawValue
            self.activeDownloads[trackID] = nil
            self.pendingDownloads[trackID] = nil
            self.savePendingDownloads()
            if !isCancelled {
                Self.trackTransferResult(
                    channel: "watch_direct_download",
                    outcome: "failed",
                    sourcePlatform: sourcePlatform,
                    failureReason: Self.telemetryTransferFailureReason(for: error)
                )
            }
        }
    }

    nonisolated public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        #if os(watchOS)
        Task { @MainActor in
            self.didFinishBackgroundEvents = true
            self.completePendingRefreshTasksIfIdle()
        }
        #endif
    }

    private func completePendingRefreshTasksIfIdle() {
        #if os(watchOS)
        guard didFinishBackgroundEvents,
              downloadImportTracker.isIdle,
              !pendingRefreshTasks.isEmpty else { return }
        let tasks = pendingRefreshTasks
        pendingRefreshTasks.removeAll()
        didFinishBackgroundEvents = false
        for task in tasks {
            task.setTaskCompletedWithSnapshot(false)
        }
        #endif
    }
}
