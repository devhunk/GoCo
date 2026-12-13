import Combine
import ComusicMusicKit
import Foundation
#if os(watchOS)
import WatchKit
#endif

/// Hybrid Apple Watch offline audio & lyrics manager.
///
/// Storage location: `ComusicPaths.applicationSupport/WatchOffline/` (`isExcludedFromBackup = true`).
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
    public static var backgroundSessionIdentifier: String { ComusicIdentity.watchBackgroundSessionIdentifier }

    private static let configDefaultsKey = "comusic.watch.offlineConfig.v1"
    private static let pendingDownloadsFilename = "pending-downloads.json"

    private struct PendingDownloadMeta: Codable, Sendable {
        let track: Track
        let quality: String
        let format: OfflineAudioFormat
        let duration: TimeInterval
        let lyrics: LyricResponse?
        let playlistID: Int?
        let isPinned: Bool
    }

    @Published public private(set) var items: [WatchOfflineItem] = []
    @Published public private(set) var activeDownloads: [Int: Double] = [:]
    @Published public private(set) var usedBytes: Int64 = 0
    @Published public private(set) var config: WatchOfflineSyncConfig
    /// Playlists the iPhone arranged, kept in their sent order so the watch
    /// can show every member before the audio arrives.
    @Published public private(set) var playlists: [WatchPlaylistManifest] = []

    public var offlineTrackIDs: Set<Int> {
        Set(items.map(\.id))
    }

    private let store: WatchOfflineStore
    private var pendingDownloads: [Int: PendingDownloadMeta] = [:]
    private var backgroundSession: URLSession!
    #if os(watchOS)
    private var pendingRefreshTasks: [WKURLSessionRefreshBackgroundTask] = []
    #endif

    public init(store: WatchOfflineStore = WatchOfflineStore()) {
        self.store = store
        if let data = UserDefaults.standard.data(forKey: Self.configDefaultsKey),
           let decoded = try? JSONDecoder().decode(WatchOfflineSyncConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = WatchOfflineSyncConfig()
        }
        super.init()
        loadPendingDownloads()
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.allowsCellularAccess = config.qualityPolicy.allowCellularDownloads
        self.backgroundSession = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        Task { await refreshState() }
    }

    // MARK: - Queries

    public func isOffline(trackID: Int) -> Bool {
        items.contains { $0.id == trackID }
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

    /// Applies a manifest and tells the iPhone how much is now playable.
    /// Membership is versioned in the store; an older send is ignored.
    public func applyPlaylistManifest(_ manifest: WatchPlaylistManifest) async {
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
        do {
            let loaded = try await store.allItems()
            items = loaded
            usedBytes = loaded.reduce(0) { $0 + $1.byteCount }
            playlists = (try? await store.playlists()) ?? playlists
        } catch {
            // Preserve previous snapshot on transient storage read errors.
        }
    }

    // MARK: - Safe Playback Leases

    /// Returns a safe playback lease pointing into `WatchOffline/audio/`.
    /// Releasing this lease NEVER deletes an offline file.
    public func acquireOfflinePlayback(for track: Track) async -> OfflinePlaybackLease? {
        guard let lease = try? await store.acquirePlaybackLease(trackID: track.id) else {
            return nil
        }
        await refreshState()
        return lease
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
        let meta = PendingDownloadMeta(
            track: track,
            quality: quality.rawValue,
            format: format,
            duration: duration > 0 ? duration : max(track.duration, 1),
            lyrics: lyrics,
            playlistID: playlistID,
            isPinned: isPinned
        )
        pendingDownloads[track.id] = meta
        savePendingDownloads()
        activeDownloads[track.id] = 0

        var request = URLRequest(url: url)
        request.allowsCellularAccess = config.qualityPolicy.allowCellularDownloads
        let task = backgroundSession.downloadTask(with: request)
        task.taskDescription = String(track.id)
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
    }
    #endif

    // MARK: - Path 2: Companion iPhone Transfer Import

    /// Files a cover received on its own transfer. A missing or version-
    /// mismatched audio record makes this a no-op: the JPEG alone is not
    /// readiness, and it is re-sent with the audio if that version is sent again.
    public func storeArtworkSidecar(_ sidecar: WatchOfflineArtworkSidecar, at fileURL: URL) async {
        try? await store.saveArtwork(
            from: fileURL,
            trackID: sidecar.trackID,
            fileName: sidecar.fileName,
            expectedAssetHash: sidecar.trackAssetHash
        )
    }

    /// The stored 300×300 cover for a track, if one arrived with its audio.
    public func artworkFileURL(trackID: Int) async -> URL? {
        guard let item = try? await store.item(trackID: trackID) else { return nil }
        return await store.artworkFileURL(for: item)
    }

    public func importTransferredFile(at fileURL: URL, manifest: WatchOfflineTransferManifest) async throws {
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
            storageLimit: config.storageLimit
        )
        await refreshState()
        reportPlaylistStatuses()
    }

    /// What the watch currently holds and how much room is left, for the
    /// iPhone's capacity pre-check and "已在手表" display.
    public func inventorySummary() async -> WatchOfflineInventorySummary? {
        guard let items = try? await store.allItems() else { return nil }
        // Every playable item is listed, even one stored without a hash: the
        // iPhone reads absence as "not on the watch", so it must not omit a
        // file the user can play. `""` stands for "stored, version unknown".
        let hashes = Dictionary(uniqueKeysWithValues: items.map { item in
            (item.id, item.assetHash ?? "")
        })
        let used = items.reduce(Int64(0)) { $0 + $1.byteCount }
        // `volumeAvailableCapacityForImportantUsage` is not available on
        // watchOS; report the plain free size instead.
        let values = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return WatchOfflineInventorySummary(
            storedHashes: hashes,
            usedBytes: used,
            availableBytes: values?.volumeAvailableCapacity.map(Int64.init)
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
        _ = try await store.importAudio(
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
            storageLimit: config.storageLimit
        )
        await refreshState()
    }

    // MARK: - Deletion, Quota & Config

    public func removeTrack(trackID: Int) async {
        activeDownloads[trackID] = nil
        pendingDownloads[trackID] = nil
        savePendingDownloads()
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

    public func clearUnpinnedCache() async {
        _ = try? await store.clearUnpinned()
        await refreshState()
        reportInventory()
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
        guard incoming.updatedAt >= config.updatedAt else { return }
        config = incoming
        persistConfig()
        await enforceStorageQuota()
    }

    public func enforceStorageQuota() async {
        let evicted = (try? await store.enforceQuota(limit: config.storageLimit)) ?? []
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

    private func loadPendingDownloads() {
        guard let data = try? Data(contentsOf: pendingDownloadsURL),
              let decoded = try? JSONDecoder().decode([Int: PendingDownloadMeta].self, from: data) else {
            return
        }
        pendingDownloads = decoded
    }

    private func savePendingDownloads() {
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(pendingDownloads) {
            try? data.write(to: pendingDownloadsURL, options: .atomic)
        }
    }

    private nonisolated static func stageCompletedDownload(from location: URL, trackID: Int, format: OfflineAudioFormat) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("comusic-watch-bg-downloads", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent("\(trackID)-\(UUID().uuidString).\(format.rawValue)")
            try FileManager.default.moveItem(at: location, to: dest)
            return dest
        } catch {
            return nil
        }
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
        guard let idString = downloadTask.taskDescription,
              let trackID = Int(idString),
              totalBytesExpectedToWrite > 0 else { return }
        let progress = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
        Task { @MainActor in
            self.activeDownloads[trackID] = progress
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let idString = downloadTask.taskDescription,
              let trackID = Int(idString) else { return }
        // Synchronously move out of URLSession's ephemeral temp location before this method returns.
        guard let staged = Self.stageCompletedDownload(from: location, trackID: trackID, format: .m4a) else {
            Task { @MainActor in
                self.activeDownloads[trackID] = nil
            }
            return
        }
        Task { @MainActor in
            defer {
                try? FileManager.default.removeItem(at: staged)
                self.activeDownloads[trackID] = nil
                self.pendingDownloads[trackID] = nil
                self.savePendingDownloads()
            }
            guard let meta = self.pendingDownloads[trackID] else { return }
            _ = try? await self.store.importAudio(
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
                storageLimit: self.config.storageLimit
            )
            await self.refreshState()
            self.reportInventory()
        }
    }

    nonisolated public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let idString = task.taskDescription, let trackID = Int(idString) else { return }
        _ = error
        Task { @MainActor in
            self.activeDownloads[trackID] = nil
            self.pendingDownloads[trackID] = nil
            self.savePendingDownloads()
        }
    }

    nonisolated public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        #if os(watchOS)
        Task { @MainActor in
            let tasks = self.pendingRefreshTasks
            self.pendingRefreshTasks.removeAll()
            for task in tasks {
                task.setTaskCompletedWithSnapshot(false)
            }
        }
        #endif
    }
}
