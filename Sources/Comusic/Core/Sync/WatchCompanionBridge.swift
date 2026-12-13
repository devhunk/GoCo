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

    private var playerSubscriptions: Set<AnyCancellable> = []
    private var lastStatePushDate: Date = .distantPast
    private var activeFileTransfers: [String: WCSessionFileTransfer] = [:]
    private var progressObservations: [String: NSKeyValueObservation] = [:]
    private var failedTrackBacklog: [(track: Track, playlistID: Int?, playlistName: String?)] = []
    /// The playlist sync that prepares and sends platform tracks.
    private var offlinePushTask: Task<Void, Never>?
    /// The library push the user asked for; kept apart from the sync task so
    /// reading the library cannot cancel an unrelated one in progress.
    private var localPushTask: Task<Void, Never>?
    private var isObservingPlayer = false
    /// `trackID -> assetHash` the watch has confirmed; `nil` hash = unknown.
    private var persistedStoredState: [Int: String?] = [:]
    /// `trackID -> storedAt` of the latest stored receipt or inventory applied,
    /// so a late message for an older version cannot overwrite a newer result.
    private var storedStateDates: [Int: Date] = [:]
    /// The `updatedAt` of the latest inventory applied.
    private var lastInventoryDate: Date = .distantPast
    /// Tracks waiting behind an in-flight transfer or in a frozen push batch.
    private var queuedTrackIDs: Set<Int> = []
    /// A push batch that found a track already transferring; drained when the
    /// in-flight transfer finishes.
    private var transferQueue: [(track: Track, playlistID: Int?, playlistName: String?)] = []
    /// True from the moment a batch task starts until it returns. A task
    /// cancelled while an await was suspended still has to notice; new starts
    /// wait for it so two batches never pass the in-flight check together.
    private var isTransferBatchRunning = false

    private override init() {
        if let data = UserDefaults.standard.data(forKey: Self.configDefaultsKey),
           let decoded = try? JSONDecoder().decode(WatchOfflineSyncConfig.self, from: data) {
            self.syncConfig = decoded
        } else {
            self.syncConfig = WatchOfflineSyncConfig()
        }
        super.init()
        loadStoredState()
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

    public func cancelTransfer(id: String) {
        if let transfer = activeFileTransfers[id] {
            transfer.cancel()
        }
        progressObservations[id]?.invalidate()
        progressObservations[id] = nil
        activeFileTransfers[id] = nil
        transfers.removeAll { $0.id == id }
    }

    public func cancelAllTransfers() {
        offlinePushTask?.cancel()
        localPushTask?.cancel()
        transferQueue.removeAll()
        queuedTrackIDs.removeAll()
        for (_, transfer) in activeFileTransfers {
            transfer.cancel()
        }
        for (_, obs) in progressObservations {
            obs.invalidate()
        }
        progressObservations.removeAll()
        activeFileTransfers.removeAll()
        transfers.removeAll { !$0.isFinished }
        isPushingOfflineTracks = false
    }

    public func retryFailedTransfers() {
        let retryList = failedTrackBacklog
        failedTrackBacklog.removeAll()
        // Silent transfer failures join the backlog too, so their reason
        // leaves the badge once the user asks to retry.
        for entry in retryList {
            watchFailures[entry.track.id] = nil
        }
        guard !retryList.isEmpty else { return }
        offlinePushTask?.cancel()
        localPushTask?.cancel()
        startTransferBatch(retryList)
    }

    /// Send the imported library to the watch, one file per track. Tracks
    /// already confirmed with the same `assetHash` are skipped.
    public func pushLocalTracksToWatch(trackIDs: [Int]? = nil) {
        // The new push replaces whatever was waiting behind the previous one.
        transferQueue.removeAll()
        queuedTrackIDs.removeAll()
        localPushTask?.cancel()
        localPushTask = Task { [weak self] in
            guard let self else { return }
            await self.waitForRunningBatch()
            guard !Task.isCancelled else { return }
            let records = await LocalTrackLibrary.shared.all()
            let selected = trackIDs.map { ids in records.filter { ids.contains($0.track.id) } } ?? records
            let batch = selected.map { record -> (track: Track, playlistID: Int?, playlistName: String?) in
                let attribution = selected.count == records.count ? String(localized: "本地导入") : nil
                return (record.track, nil, attribution)
            }
            await self.transferTrackBatch(batch)
        }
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

        var batch: [(track: Track, playlistID: Int?, playlistName: String?)] = []
        var seenTrackIDs: Set<Int> = []

        func appendUnique(_ tracks: [Track], playlistID: Int?, playlistName: String?) {
            for track in tracks where seenTrackIDs.insert(track.id).inserted {
                batch.append((track, playlistID, playlistName))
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

        await transferTrackBatch(batch)
    }

    private func fetchTracks(for playlist: WatchPinnedPlaylist) async throws -> [Track] {
        if playlist.provider == .netease {
            return try await NeteaseAPI.playlistDetail(id: playlist.id).playlist.tracks
        }
        return try await MusicProviderContext.scope(playlist.provider) {
            try await NeteaseAPI.playlistDetail(id: playlist.id).playlist.tracks
        }
    }

    private func transferTrackBatch(_ batch: [(track: Track, playlistID: Int?, playlistName: String?)]) async {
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
            // This batch is the push the user just asked for; a track in it
            // is no longer "queued behind" anything.
            queuedTrackIDs.remove(trackID)
            defer { queuedTrackIDs.remove(trackID) }
            do {
                // One file per track in flight at a time: a second tap while
                // the system is still carrying the first must not start a
                // duplicate transfer the watch would import twice.
                if hasTransferInFlight(for: trackID, session: session) {
                    transferQueue.append(entry)
                    queuedTrackIDs.insert(trackID)
                    continue
                }
                let prepared = try await prepareTransfer(for: entry.track, quality: targetQuality)
                let fileURL = prepared.audioURL
                let size = prepared.byteCount
                guard size > 0 else {
                    prepared.cleanUp()
                    continue
                }
                let lyrics = await fetchLyrics(for: entry.track)
                var originatesLocally = false
                if entry.track.platformSong == nil {
                    originatesLocally = await LocalTrackLibrary.shared.record(for: entry.track.id) != nil
                }
                // The version the watch must confirm: the output hash plus
                // the encoding. An imported file is no longer identified by
                // its library hash alone, because what travels is a
                // transcoded copy, not the original bytes.
                let hash = prepared.versionHash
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
            } catch {
                failedTrackBacklog.append(entry)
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
    private func drainTransferQueue() {
        guard !transferQueue.isEmpty else { return }
        guard !isPushingOfflineTracks, !isTransferBatchRunning else { return }
        let batch = transferQueue
        transferQueue.removeAll()
        startTransferBatch(batch)
    }

    /// Runs `batch` only after any batch still winding down has returned.
    /// Cancelling a task suspends it where it awaits, so the old batch can
    /// still be mid-send; starting the new one there would double-send.
    private func startTransferBatch(_ batch: [(track: Track, playlistID: Int?, playlistName: String?)]) {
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
            return nil

        case .offlineInventory(let summary):
            watchInventory = summary
            reconcileStoredState(with: summary)
            return nil

        case .playlistStatus(let statuses):
            applyPlaylistStatuses(statuses)
            return nil

        case .accountTransfer, .accountBundle, .remoteState, .offlineManifest,
             .customUnblockResponse, .ack, .playlistManifest:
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
        }
    }

    /// Sends one playlist's ordered membership to the watch.
    ///
    /// The manifest rides `transferUserInfo` (the only channel for a
    /// GoCo→watch payload that is not a file) and is also mirrored into
    /// `applicationContext`, which keeps the newest manifest until the watch
    /// app next launches. Audio files are sent separately, so the watch may
    /// see either first and reconciles readiness by track id.
    public func sendPlaylistManifest(_ manifest: WatchPlaylistManifest) {
        guard WCSession.isSupported() else { return }
        let payload: Data
        do {
            payload = try WatchWireEnvelope.playlistManifest(manifest).encoded()
        } catch {
            // A manifest over the wire limit is truncated by the model before
            // it gets here; an encode failure would otherwise be silent.
            lastSyncError = error.localizedDescription
            return
        }
        let session = WCSession.default
        // Merge, never replace: the context also carries the watch's accounts
        // and its sync config, which must not be erased by a manifest push.
        var context = session.applicationContext
        context[Self.playlistContextKey] = payload
        try? session.updateApplicationContext(context)
        if session.activationState == .activated, session.isReachable {
            session.sendMessageData(payload, replyHandler: nil) { [weak self] _ in
                session.transferUserInfo([Self.playlistContextKey: payload])
                Task { @MainActor in
                    self?.sentPlaylistVersions[manifest.playlistID] = manifest.version
                }
            }
        } else {
            session.transferUserInfo([Self.playlistContextKey: payload])
        }
        sentPlaylistVersions[manifest.playlistID] = manifest.version
    }

    /// Recomputes member hashes and titles from the library before sending,
    /// pushes the manifest, then asks for each member's audio. Tracks already
    /// stored at this hash are skipped by `transferTrackBatch`, so an
    /// unchanged playlist costs one manifest and no file traffic.
    public func pushPlaylistToWatch(_ playlist: GoCoPlaylist) async {
        let records = await LocalTrackLibrary.shared.all()
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        var refreshed = playlist
        refreshed.members = GoCoPlaylistStore.refreshedMembers(playlist.members, records: byID)
        let manifest = WatchPlaylistManifest(playlist: refreshed)
        sendPlaylistManifest(manifest)
        pushLocalTracksToWatch(trackIDs: refreshed.members.compactMap { member in
            member.provider == nil ? member.trackID : nil
        })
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
            // stored receipt for another version must not mark this version
            // as ready; the watch will confirm the newer send in turn.
            watchFailures[trackID] = nil
            for index in transfers.indices where transfers[index].trackID == trackID {
                if let hash = receipt.assetHash, let own = transfers[index].assetHash, hash != own {
                    continue
                }
                transfers[index].isStored = true
                transfers[index].progress = 1
                transfers[index].isFinished = true
            }
            queuedTrackIDs.remove(trackID)
            persistedStoredState[trackID] = receipt.assetHash
        case .failed:
            watchFailures[trackID] = receipt.failureReason ?? String(localized: "手表未能保存")
            // A file the watch stored earlier is removed by its import to make
            // room; confirmation is checked again from the inventory, so the
            // older version is not still claimed as "已在手表".
            persistedStoredState[trackID] = nil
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
            // will arrive to explain it: put it in the retry backlog and say
            // why in the row and in the library badge.
            if let error, let manifest {
                self.watchFailures[manifest.track.id] = error.localizedDescription
                if !self.failedTrackBacklog.contains(where: { $0.track.id == manifest.track.id }) {
                    self.failedTrackBacklog.append((manifest.track, manifest.playlistID, manifest.playlistName))
                }
            }
            self.drainTransferQueue()
        }
    }
}
#endif
