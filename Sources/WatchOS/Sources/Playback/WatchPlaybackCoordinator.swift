import Combine
import GoCoMusicKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WatchKit
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Summary of iPhone's active playback for the gentle Now Playing banner on Apple Watch.
struct WatchRemoteTrackSummary: Equatable, Sendable {
    let trackID: Int
    let title: String
    let artist: String
    let artworkURL: String?
    let isPlaying: Bool
    let elapsed: TimeInterval
    let duration: TimeInterval
}

/// Dominant RGB color extracted from downsampled album artwork.
struct WatchArtworkColor: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    init?(image: CGImage) {
        let width = 5
        var pixels = [UInt8](repeating: 0, count: width * width * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: width,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: width))
            return true
        }
        guard drawn else { return nil }
        var red = 0.0, green = 0.0, blue = 0.0, weight = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index + 3] > 230 {
            let r = Double(pixels[index]) / 255
            let g = Double(pixels[index + 1]) / 255
            let b = Double(pixels[index + 2]) / 255
            let saturation = max(r, g, b) - min(r, g, b)
            let emphasis = 0.15 + saturation
            red += r * emphasis
            green += g * emphasis
            blue += b * emphasis
            weight += emphasis
        }
        guard weight > 0 else { return nil }
        self.red = red / weight
        self.green = green / weight
        self.blue = blue / weight
    }
}

extension WatchArtworkColor {
    /// RGB components in `0...1` matching `WatchNowPlayingSnapshot.artworkRGB`.
    var rgbArray: [Double] { [red, green, blue] }

    /// Downsamples cover image data to at most `maxPixelSize` (default `160px`)
    /// for WidgetKit memory safety, encodes a compact JPEG, and extracts the
    /// dominant artwork RGB color.
    static func processArtworkData(
        _ data: Data,
        maxPixelSize: Int = 160,
        jpegQuality: CGFloat = 0.78
    ) -> (color: WatchArtworkColor?, image: CGImage?, jpegData: Data?) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
              ] as CFDictionary) else {
            return (nil, nil, nil)
        }

        let color = WatchArtworkColor(image: thumbnail)
        let jpeg = encodeJPEG(thumbnail, quality: jpegQuality)
        return (color, thumbnail, jpeg)
    }

    private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

/// Unified watchOS playback state machine owning:
/// - Route switching (`.local` vs `.remoteIPhone`)
/// - Gentle iPhone Now Playing banner (`isIPhoneActivelyPlaying` / `iPhoneRemoteTrackSummary`)
/// - Seamless Handoff ("接力到手表" & "接力到 iPhone")
/// - Dominant artwork color extraction & downsampled `<= 160px` JPEG
/// - Atomic App Group snapshots (`watch-now-playing.json`, `watch-quick-play.json`, `watch-artwork-thumb.jpg`)
/// - Coalesced `WidgetCenter` reloads (NEVER on 0.5s progress ticks!)
/// - Cloud checkpoint save/restore via `CloudSyncEngine`
/// - Synchronized word-by-word lyrics via `WatchLyricsController`
@MainActor
final class WatchPlaybackCoordinator: ObservableObject, WatchSystemRemoteCommandDelegate {
    static let shared = WatchPlaybackCoordinator()

    // MARK: - Sub-engines

    let localPlayer: WatchLocalPlayer
    let remotePlayer: WatchRemotePlayer
    let lyricsController: WatchLyricsController
    let catalog: WatchMusicCatalogService

    // MARK: - Published Route & Banner State

    @Published private(set) var route: WatchPlaybackRoute = .local
    @Published var playbackMode: WatchPlaybackMode {
        didSet {
            defaults.set(playbackMode.rawValue, forKey: playbackModeKey)
            applyPlaybackModePolicy()
        }
    }
    @Published private(set) var isIPhoneReachable = false
    @Published private(set) var isIPhoneActivelyPlaying = false
    @Published private(set) var iPhoneRemoteTrackSummary: WatchRemoteTrackSummary?

    // MARK: - Published Mirrored Playback State

    @Published private(set) var queue: [Track] = []
    @Published private(set) var currentIndex: Int?
    @Published private(set) var currentTrack: Track?
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var wantsPlayback = false
    @Published private(set) var isBuffering = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published private(set) var isShuffleEnabled = false
    @Published private(set) var isFavorite = false
    @Published private(set) var isCurrentTrackOffline = false
    @Published private(set) var remoteVolume: Float = 0.7
    @Published private(set) var resolvedQuality: AudioQuality?
    @Published private(set) var resolvedSourceName: String?
    @Published private(set) var activeAudioSessionPolicy: WatchAudioSessionPolicyKind?

    var isUsingSpeakerCompatMode: Bool {
        route == .local && activeAudioSessionPolicy == .speakerCompat
    }

    var speakerPlaybackMode: WatchSpeakerPlaybackMode {
        get { localPlayer.speakerPlaybackMode }
        set {
            guard localPlayer.speakerPlaybackMode != newValue else { return }
            objectWillChange.send()
            localPlayer.speakerPlaybackMode = newValue
        }
    }

    var speakerKeepAliveEnabled: Bool {
        get { localPlayer.speakerKeepAliveEnabled }
        set {
            guard localPlayer.speakerKeepAliveEnabled != newValue else { return }
            objectWillChange.send()
            localPlayer.speakerKeepAliveEnabled = newValue
        }
    }

    @Published private(set) var artworkColor: WatchArtworkColor?
    @Published private(set) var artworkRGB: [Double]?
    @Published private(set) var artworkImage: CGImage?
    @Published private(set) var artworkThumbnailData: Data?

    /// Covers received beside offline audio, resolved once per track.
    private var storedArtworkURLs: [Int: URL] = [:]

    @Published private(set) var isHandingOff = false
    @Published private(set) var handoffMessage: String?
    @Published private(set) var restorableCheckpoint: WatchPlaybackCheckpoint?

    var isPlaying: Bool { wantsPlayback }

    var canAdvance: Bool {
        route == .local ? localPlayer.canAdvance : remotePlayer.canAdvance
    }

    var canGoBack: Bool {
        route == .local ? localPlayer.canGoBack : remotePlayer.canGoBack
    }

    var activeEngine: any WatchPlaybackEngine {
        route == .local ? localPlayer : remotePlayer
    }

    /// Signature that gates `WidgetCenter` timeline reloads.
    /// Deliberately excludes `elapsed` so 0.5s progress ticks NEVER burn the widget reload budget.
    private struct WidgetSyncSignature: Equatable {
        let trackID: Int?
        let isPlaying: Bool
        let isFavorite: Bool
        let isOffline: Bool
        let route: WatchPlaybackRoute
        let artworkTrackID: Int?
    }

    private let defaults: UserDefaults
    private let playbackModeKey = "watch.playback.mode.v1"
    private let appGroupDirectoryOverride: URL?

    private var cancellables: Set<AnyCancellable> = []
    private var artworkTask: Task<Void, Never>?
    private var favoriteTask: Task<Void, Never>?
    private var widgetReloadTask: Task<Void, Never>?
    private var checkpointTask: Task<Void, Never>?

    private var loadedArtworkTrackID: Int?
    private var lastLoadedTrackID: Int?
    private var lastWidgetSignature: WidgetSyncSignature?
    private var lastCheckpointSavedAt: Date = .distantPast
    private var lastReportedCheckpointTrackIDs: Set<Int>?
    private var coordinatorErrorMessage: String?
    private var lastEngineErrorMessage: String?
    private var coldStartTask: Task<Void, Never>?
    private var hasCompletedColdStartSweep = false
    private var isActivated = false

    init(
        localPlayer: WatchLocalPlayer? = nil,
        remotePlayer: WatchRemotePlayer? = nil,
        lyricsController: WatchLyricsController? = nil,
        catalog: WatchMusicCatalogService? = nil,
        defaults: UserDefaults = .standard,
        appGroupDirectory: URL? = nil
    ) {
        self.localPlayer = localPlayer ?? WatchLocalPlayer()
        self.remotePlayer = remotePlayer ?? WatchRemotePlayer()
        self.lyricsController = lyricsController ?? .shared
        self.catalog = catalog ?? .shared
        self.defaults = defaults
        self.appGroupDirectoryOverride = appGroupDirectory

        let savedMode = defaults.string(forKey: playbackModeKey)
            .flatMap(WatchPlaybackMode.init(rawValue:))
            ?? WatchOfflineManager.shared.config.playbackMode
        self.playbackMode = savedMode

        self.localPlayer.remoteCommandDelegate = self
        self.lyricsController.offlineLyricsProvider = { trackID in
            WatchOfflineManager.shared.offlineLyrics(for: trackID)
        }
        // A cleanup the iPhone asks for must know the resume point before it
        // decides what "unpinned" means. Read the file when nothing has been
        // restored this launch yet; a cleanup can arrive before the next cold
        // start puts the checkpoint on screen.
        WatchOfflineManager.shared.currentCheckpointTrackIDs = { [weak self] in
            guard let self else { return Set<Int>() }
            let checkpoint = (self.restorableCheckpoint ?? self.readLocalCheckpoint())
                .flatMap { $0.currentTrack.id != 0 ? $0 : nil }
            guard let checkpoint else { return Set<Int>() }
            // Keep unindexed local checkpoint tracks protected during cold
            // start until the sweep has adopted any crash-orphaned files.
            if self.hasCompletedColdStartSweep {
                // The current track is the actual resume point; a queue run that
                // lost its file no longer needs guarding against a cleanup.
                let playable = Set(WatchOfflineManager.shared.items.map(\.id))
                guard playable.isEmpty || playable.contains(checkpoint.currentTrack.id) else { return Set<Int>() }
            }
            return Self.trackIDs(of: checkpoint)
        }

        bindSubEngines()
        syncMirroredState(forceWidgetCheck: false)
    }

    deinit {
        artworkTask?.cancel()
        favoriteTask?.cancel()
        widgetReloadTask?.cancel()
        checkpointTask?.cancel()
    }

    // MARK: - Lifecycle Activation

    /// Activates companion sync, offline storage observations, quick-play snapshot,
    /// and attempts cloud checkpoint hydration once on app startup.
    func activate() {
        guard !isActivated else { return }
        isActivated = true
        WatchAccountStore.shared.activate()
        WatchCompanionClient.shared.activate()
        refreshQuickPlaySnapshot()
        coldStartTask = Task { [weak self] in
            await self?.sweepOfflineStorageOnColdStart()
            await self?.restoreCloudCheckpointIfNeeded()
        }
    }

    /// Awaits cold-start sweep and checkpoint restoration so widget/Siri
    /// playback intents operate on the restored queue after process eviction.
    @discardableResult
    func prepareForPlaybackIntent(autoplayIfRestored: Bool) async -> Bool {
        activate()
        await coldStartTask?.value
        guard currentTrack == nil else { return false }
        let checkpoint: WatchPlaybackCheckpoint?
        if let existing = restorableCheckpoint {
            checkpoint = existing
        } else {
            checkpoint = await restoreCloudCheckpointIfNeeded()
        }
        guard let checkpoint else {
            return false
        }
        applyRestoredCheckpoint(checkpoint, autoplay: autoplayIfRestored)
        return true
    }

    /// The cold-start Mark-and-Sweep the plan asks for: one light pass that
    /// reclaims bytes no playlist or resume point names, then tells the
    /// iPhone what the watch actually holds. A deletion requested while a
    /// track played is finished on the lease's release; if the app was killed
    /// first, those bytes and files left by an interrupted import are only
    /// findable here.
    private func sweepOfflineStorageOnColdStart() async {
        let localCheckpointTrackIDs = readLocalCheckpoint()
            .flatMap { $0.currentTrack.id != 0 ? $0 : nil }
            .map(Self.trackIDs(of:)) ?? []
        let protectedCheckpointIDs = checkpointTrackIDs.union(localCheckpointTrackIDs)
        if hasUnreadableLocalCheckpoint() {
            await WatchOfflineManager.shared.reportOfflineTransferState(
                checkpointTrackIDs: protectedCheckpointIDs
            )
            return
        }
        let manifests = await WatchOfflineManager.shared.playlists()
        var keep = Set(manifests.flatMap(\.members).map(\.trackID))
        // The resume point needs its files at the next launch even when no
        // manifest lists them any more. Read directly from disk so cold-start
        // sweep adopts crash-orphaned files before checkpoint validation runs.
        keep.formUnion(protectedCheckpointIDs)
        // Files this launch has already imported belong to the watch even
        // when the manifest that named them never made it here.
        keep.formUnion(WatchOfflineManager.shared.recentlyImportedTrackIDs)
        await WatchOfflineManager.shared.collectOrphans(keepingTrackIDs: keep)
        hasCompletedColdStartSweep = true
        await WatchOfflineManager.shared.reportOfflineTransferState(
            checkpointTrackIDs: protectedCheckpointIDs
        )
    }

    /// Forces a fresh connectivity evaluation, e.g. when the watch app comes
    /// back to the foreground after being suspended on a stale path.
    func refreshNetworkPath() {
        localPlayer.refreshNetworkPath()
    }

    func handleAppBecameActive() {
        localPlayer.refreshNetworkPath()
        localPlayer.handleAppBecameActive()
    }

    func reconcileAudioSessionAfterRoutePicker() {
        localPlayer.reconcileAudioSessionAfterRoutePicker()
    }

    // MARK: - Unified Playback Controls

    func play(
        _ tracks: [Track],
        startingAt index: Int = 0,
        source: PlaySource = .none,
        onWatch: Bool = false
    ) {
        guard tracks.indices.contains(index) else { return }
        setCoordinatorError(nil)
        if onWatch || (route == .remoteIPhone && !remotePlayer.isReachable) {
            setCoordinatorError(nil)
        switchRoute(to: .local)
        }
        switch route {
        case .local:
            localPlayer.play(tracks, startingAt: index, position: 0, autoplay: true, source: source)
        case .remoteIPhone:
            remotePlayer.play(tracks, startingAt: index)
        }
    }

    func togglePlayback() {
        let wasPlaying = wantsPlayback
        activeEngine.togglePlayback()
        scheduleCheckpointSave(immediate: wasPlaying)
    }

    func resume() {
        activeEngine.resume()
    }

    func pause() {
        activeEngine.pause()
        scheduleCheckpointSave(immediate: true)
    }

    func stop() {
        setCoordinatorError(nil)
        activeEngine.stop()
        clearCheckpoint()
        clearWidgetNowPlaying()
    }

    func next() {
        activeEngine.next()
    }

    func previous() {
        activeEngine.previous()
    }

    func jump(to index: Int) {
        activeEngine.jump(to: index)
    }

    /// Queues `track` to play right after the current song. Only the watch's
    /// own player can insert without interrupting playback; the iPhone's queue
    /// is owned by the phone, so there the song starts playing instead.
    func playNext(_ track: Track) {
        PlatformMusicAPI.shared.restore(track)
        switch route {
        case .local:
            localPlayer.insertNext(track)
        case .remoteIPhone:
            play([track], startingAt: 0)
        }
    }

    func seek(to seconds: TimeInterval) {
        activeEngine.seek(to: seconds)
        lyricsController.update(playbackTime: seconds)
        writeNowPlayingSnapshot()
        scheduleCheckpointSave(immediate: true)
    }

    func cycleRepeatMode() {
        switch route {
        case .local: localPlayer.cycleRepeatMode()
        case .remoteIPhone: remotePlayer.cycleRepeatMode()
        }
    }

    func setRepeatMode(_ mode: RepeatMode) {
        switch route {
        case .local: localPlayer.setRepeatMode(mode)
        case .remoteIPhone: remotePlayer.setRepeatMode(mode)
        }
    }

    func toggleShuffle() {
        switch route {
        case .local: localPlayer.toggleShuffle()
        case .remoteIPhone: remotePlayer.toggleShuffle()
        }
    }

    func setShuffle(_ enabled: Bool) {
        switch route {
        case .local: localPlayer.setShuffle(enabled)
        case .remoteIPhone: remotePlayer.setShuffle(enabled)
        }
    }

    func setRemoteVolume(_ volume: Float) {
        remotePlayer.setVolume(volume)
    }

    func toggleFavorite() {
        setFavorite(!isFavorite)
    }

    func setFavorite(_ desired: Bool) {
        guard let track = currentTrack else { return }
        guard !track.isGoCoLocal else { return }
        if route == .remoteIPhone {
            isFavorite = desired
            remotePlayer.setFavorite(desired)
            syncWidgetStateIfNeeded()
            return
        }

        let previous = isFavorite
        isFavorite = desired
        syncWidgetStateIfNeeded()

        favoriteTask?.cancel()
        favoriteTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.catalog.setFavorite(track, desired: desired)
                if self.currentTrack?.id == track.id {
                    self.setCoordinatorError(nil)
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.currentTrack?.id == track.id else { return }
                self.isFavorite = previous
                self.setCoordinatorError(error.localizedDescription)
                self.syncWidgetStateIfNeeded()
            }
        }
    }

    // MARK: - Quick Play Helpers (UI & App Intents)

    @discardableResult
    func playDailyRecommendations() async -> Bool {
        setCoordinatorError(nil)
        do {
            let tracks = try await catalog.fetchAggregatedDailyRecommendations()
            guard !tracks.isEmpty else {
                setCoordinatorError("暂无每日推荐")
                return false
            }
            play(tracks, startingAt: 0, source: .daily)
            return true
        } catch is CancellationError {
            return false
        } catch {
            setCoordinatorError(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func playPersonalFM() async -> Bool {
        setCoordinatorError(nil)
        do {
            let tracks = try await catalog.fetchPersonalFM()
            guard !tracks.isEmpty else {
                setCoordinatorError("暂无私人漫游歌曲")
                return false
            }
            play(tracks, startingAt: 0, source: .none)
            return true
        } catch is CancellationError {
            return false
        } catch {
            setCoordinatorError(error.localizedDescription)
            return false
        }
    }

    func playOfflineLibrary(startingAt index: Int = 0, shuffled: Bool = false) {
        setCoordinatorError(nil)
        let tracks = WatchOfflineManager.shared.items.map(\.track)
        guard !tracks.isEmpty else {
            setCoordinatorError("Apple Watch 上无已下载歌曲")
            return
        }
        let safeIndex = tracks.indices.contains(index) ? index : 0
        if route != .local {
            setCoordinatorError(nil)
        switchRoute(to: .local)
        }
        localPlayer.setShuffle(shuffled)
        localPlayer.play(tracks, startingAt: safeIndex, offlineOnly: true)
    }

    /// Plays the playable members of a playlist sent from the iPhone, in the
    /// order it was arranged. Members whose audio has not arrived are skipped
    /// in the queue but keep their place in the detail view.
    func playOfflinePlaylist(
        playlistID: Int,
        version: Int,
        startingAt position: Int? = nil,
        shuffled: Bool = false
    ) async -> Bool {
        let manager = WatchOfflineManager.shared
        guard let selection = await manager.playablePlaylist(playlistID: playlistID, version: version),
              !selection.isEmpty, !Task.isCancelled else { return false }
        let index: Int
        if let position {
            guard let match = selection.firstIndex(where: { $0.position == position }) else { return false }
            index = match
        } else {
            index = shuffled ? Int.random(in: selection.indices) : 0
        }
        setCoordinatorError(nil)
        switchRoute(to: .local)
        localPlayer.setShuffle(shuffled)
        localPlayer.play(selection.map(\.track), startingAt: index, source: .playlist(playlistID), offlineOnly: true)
        return true
    }

    // MARK: - Route Switching & Seamless Handoff

    func switchRoute(to newRoute: WatchPlaybackRoute) {
        guard route != newRoute else { return }
        setCoordinatorError(nil)
        if newRoute == .remoteIPhone && !isIPhoneReachable && remotePlayer.currentTrack == nil {
            remotePlayer.refreshState()
        }
        switch route {
        case .local:
            localPlayer.pause()
        case .remoteIPhone:
            remotePlayer.pause()
        }
        route = newRoute
        localPlayer.managesNowPlayingInfo = (newRoute == .local)
        localPlayer.refreshNowPlayingInfo()
        if newRoute == .remoteIPhone {
            remotePlayer.refreshState()
        }
        syncMirroredState(forceWidgetCheck: true)
    }

    /// "接力到手表": pulls iPhone's current queue + exact progress seamlessly into `WatchLocalPlayer`.
    func handoffToWatch() async {
        guard !isHandingOff else { return }
        setCoordinatorError(nil)
        isHandingOff = true
        handoffMessage = "正在接续至 Apple Watch…"
        defer {
            isHandingOff = false
            handoffMessage = nil
        }

        // 1. Fetch freshest state from iPhone (or fallback to cached remote state / cloud checkpoint).
        let freshState = await remotePlayer.fetchFreshState() ?? remotePlayer.latestState

        if let state = freshState, let track = state.currentTrack {
            let tracks = state.queue.isEmpty ? [track] : state.queue
            let index = tracks.indices.contains(state.currentIndex)
                ? state.currentIndex
                : (tracks.firstIndex(where: { $0.id == track.id }) ?? 0)
            let exactProgress: TimeInterval
            if state.isPlaying && !state.isBuffering {
                let delta = max(0, min(Date().timeIntervalSince(state.updatedAt), 5.0))
                exactProgress = state.duration > 0
                    ? min(state.elapsed + delta, state.duration)
                    : (state.elapsed + delta)
            } else {
                exactProgress = max(0, state.elapsed)
            }

            // Pause iPhone first (best effort) so audio does not double-play.
            _ = try? await remotePlayer.sendAndAwait(.pause)

            route = .local
            localPlayer.managesNowPlayingInfo = true
            localPlayer.setRepeatMode(state.repeatMode)
            localPlayer.setShuffle(state.isShuffled)
            localPlayer.play(tracks, startingAt: index, position: exactProgress, autoplay: true, source: .none)
            syncMirroredState(forceWidgetCheck: true)
            return
        }

        // Fallback: try cloud checkpoint if iPhone is currently unreachable.
        if CloudSyncEngine.shared.isEnabled && WatchOfflineManager.shared.config.iCloudAutoSyncEnabled,
           let checkpoint = try? await CloudSyncEngine.shared.pullPlaybackCheckpoint() {
            applyRestoredCheckpoint(checkpoint, autoplay: true)
            return
        }

        setCoordinatorError("未检测到 iPhone 播放进度，请确认两台设备已连接")
    }

    /// "接力到 iPhone": pushes Watch's current queue + exact progress to iPhone and switches to remote control.
    func handoffToIPhone() async {
        guard !isHandingOff else { return }
        guard let track = localPlayer.currentTrack else {
            setCoordinatorError("Apple Watch 当前未在播放歌曲")
            return
        }
        guard WatchCompanionClient.shared.isReachable else {
            await saveCloudCheckpoint()
            if CloudSyncEngine.shared.isEnabled && WatchOfflineManager.shared.config.iCloudAutoSyncEnabled {
                setCoordinatorError("暂时无法连接 iPhone，已将进度同步至 iCloud")
            } else {
                setCoordinatorError("暂时无法连接 iPhone，无法接续播放")
            }
            return
        }

        setCoordinatorError(nil)
        isHandingOff = true
        handoffMessage = "正在接续至 iPhone…"
        defer {
            isHandingOff = false
            handoffMessage = nil
        }

        let watchQueue = localPlayer.queue.isEmpty ? [track] : localPlayer.queue
        let watchIndex = localPlayer.currentIndex ?? (watchQueue.firstIndex(where: { $0.id == track.id }) ?? 0)
        let exactProgress = localPlayer.elapsed
        let currentRepeat = localPlayer.repeatMode
        let currentShuffle = localPlayer.isShuffleEnabled
        let wasPlaying = localPlayer.wantsPlayback

        // Pause local Watch audio immediately.
        localPlayer.pause()

        let capped = WatchRemotePlaybackState.cappedWindow(queue: watchQueue, currentIndex: watchIndex)
        guard capped.tracks.indices.contains(capped.relativeIndex) else {
            if wasPlaying { localPlayer.resume() }
            setCoordinatorError("无法接续至 iPhone：待播清单为空")
            return
        }

        do {
            _ = try await remotePlayer.sendAndAwait(.setRepeatMode(currentRepeat))
            _ = try await remotePlayer.sendAndAwait(.setShuffle(currentShuffle))
            _ = try await remotePlayer.sendAndAwait(.playTracks(capped.tracks, startIndex: capped.relativeIndex))
            if exactProgress > 1 {
                _ = try await remotePlayer.sendAndAwait(.seek(exactProgress))
            }
            route = .remoteIPhone
            localPlayer.managesNowPlayingInfo = false
            localPlayer.refreshNowPlayingInfo()
            syncMirroredState(forceWidgetCheck: true)
            await saveCloudCheckpoint()
        } catch {
            remotePlayer.pause()
            if wasPlaying { localPlayer.resume() }
            setCoordinatorError("无法接续至 iPhone：\(error.localizedDescription)")
        }
    }

    // MARK: - Checkpoint Save & Restore

    /// The checkpoint as it was last written. GoCo has no cloud, so its only
    /// store is this device: the file is written beside the offline library
    /// (atomically, excluded from backup) and read on the next cold start.
    static let localCheckpointFilename = "playback-checkpoint.json"

    private var localCheckpointURL: URL? {
        // The offline directory lives in Application Support, never Caches,
        // so a low-space purge cannot take the resume point with it.
        guard let root = appGroupDirectoryOverride
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return root.appendingPathComponent(GoCoIdentity.namespace, isDirectory: true)
            .appendingPathComponent("WatchOffline", isDirectory: true)
            .appendingPathComponent(Self.localCheckpointFilename)
    }

    private func writeLocalCheckpoint(_ checkpoint: WatchPlaybackCheckpoint) {
        guard let url = localCheckpointURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(checkpoint).write(to: url, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var fileURL = url
            try fileURL.setResourceValues(values)
        } catch {
            // A checkpoint that cannot be written today is retried on the
            // next tick; nothing else depends on this file.
        }
    }

    private func hasUnreadableLocalCheckpoint() -> Bool {
        guard let url = localCheckpointURL, FileManager.default.fileExists(atPath: url.path) else {
            return false
        }
        return readLocalCheckpoint() == nil
    }

    private func readLocalCheckpoint() -> WatchPlaybackCheckpoint? {
        guard let url = localCheckpointURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WatchPlaybackCheckpoint.self, from: data)
    }

    private func buildCurrentCheckpoint() -> WatchPlaybackCheckpoint? {
        guard let track = currentTrack else { return nil }
        let sourceQueue = queue.isEmpty ? [track] : queue
        let sourceIndex = currentIndex ?? (sourceQueue.firstIndex(where: { $0.id == track.id }) ?? 0)
        let capped = WatchRemotePlaybackState.cappedWindow(queue: sourceQueue, currentIndex: sourceIndex, maxCount: 40)
        guard capped.tracks.indices.contains(capped.relativeIndex) else { return nil }
        return WatchPlaybackCheckpoint(
            currentTrack: track,
            queue: capped.tracks,
            currentIndex: capped.relativeIndex,
            progress: elapsed,
            repeatMode: repeatMode,
            isShuffled: isShuffleEnabled,
            sourceDeviceName: WKInterfaceDevice.current().name,
            updatedAt: Date()
        )
    }

    func saveLocalCheckpointNow() {
        guard let checkpoint = buildCurrentCheckpoint() else { return }
        lastCheckpointSavedAt = Date()
        writeLocalCheckpoint(checkpoint)
        let resumeIDs = Self.trackIDs(of: checkpoint)
        Task {
            await WatchOfflineManager.shared.pinResumeTracks(resumeIDs)
            reportCheckpointTrackIDs(resumeIDs)
        }
    }

    func saveCloudCheckpoint() async {
        guard let checkpoint = buildCurrentCheckpoint() else { return }
        lastCheckpointSavedAt = Date()
        writeLocalCheckpoint(checkpoint)
        if CloudSyncEngine.shared.isEnabled && WatchOfflineManager.shared.config.iCloudAutoSyncEnabled {
            try? await CloudSyncEngine.shared.pushPlaybackCheckpoint(checkpoint)
        }
        // The tracks this queue names may change (manual skip, autoplay of
        // the next track); the iPhone's sweep keep-set follows. A queue that
        // runs ahead of the last tick must also pin the new tracks before a
        // cleanup can read the checkpoint.
        let resumeIDs = Self.trackIDs(of: checkpoint)
        await WatchOfflineManager.shared.pinResumeTracks(resumeIDs)
        reportCheckpointTrackIDs(resumeIDs)
    }

    @discardableResult
    func restoreCloudCheckpointIfNeeded() async -> WatchPlaybackCheckpoint? {
        guard localPlayer.currentTrack == nil else { return nil }
        let cloudCheckpoint: WatchPlaybackCheckpoint?
        if CloudSyncEngine.shared.isEnabled && WatchOfflineManager.shared.config.iCloudAutoSyncEnabled {
            cloudCheckpoint = try? await CloudSyncEngine.shared.pullPlaybackCheckpoint()
        } else {
            cloudCheckpoint = nil
        }
        let local = readLocalCheckpoint().flatMap { $0.currentTrack.id != 0 ? $0 : nil }
        if WatchOfflineManager.shared.items.isEmpty {
            await WatchOfflineManager.shared.refreshState()
        }
        let playable = Set(WatchOfflineManager.shared.items.map(\.id))
        let validLocal = local.flatMap { playable.contains($0.currentTrack.id) ? $0 : nil }

        switch (cloudCheckpoint, validLocal) {
        case (.some(let cloud), .some(let localValid)):
            let chosen = localValid.updatedAt >= cloud.updatedAt ? localValid : cloud
            restorableCheckpoint = chosen
            return chosen
        case (.some(let cloud), .none):
            restorableCheckpoint = cloud
            return cloud
        case (.none, .some(let localValid)):
            restorableCheckpoint = localValid
            return localValid
        case (.none, .none):
            return nil
        }
    }

    /// Tracks the "继续播放" checkpoint still names: the sweep keeps their
    /// bytes even when no playlist lists them.
    var checkpointTrackIDs: Set<Int> {
        restorableCheckpoint.map(Self.trackIDs(of:)) ?? []
    }

    /// The tracks one checkpoint names, whether it was restored this launch
    /// or is only on disk.
    static func trackIDs(of checkpoint: WatchPlaybackCheckpoint) -> Set<Int> {
        var ids = Set(checkpoint.queue.map(\.id))
        ids.insert(checkpoint.currentTrack.id)
        return ids
    }

    /// Tells the iPhone which tracks this resume point still names. Their
    /// bytes are pinned against the sweep, and the iPhone's keep-set uses the
    /// same list so neither device deletes a file the other would resume.
    func reportCheckpointTrackIDs(_ ids: Set<Int>? = nil, force: Bool = false) {
        let ids = ids ?? checkpointTrackIDs
        guard !ids.isEmpty, force || lastReportedCheckpointTrackIDs != ids else { return }
        lastReportedCheckpointTrackIDs = ids
        Task {
            await WatchOfflineManager.shared.reportCheckpointState(ids)
        }
    }

    func applyRestoredCheckpoint(_ checkpoint: WatchPlaybackCheckpoint, autoplay: Bool = false) {
        let tracks = checkpoint.queue.isEmpty ? [checkpoint.currentTrack] : checkpoint.queue
        let index = tracks.indices.contains(checkpoint.currentIndex)
            ? checkpoint.currentIndex
            : (tracks.firstIndex(where: { $0.id == checkpoint.currentTrack.id }) ?? 0)
        route = .local
        localPlayer.managesNowPlayingInfo = true
        localPlayer.setRepeatMode(checkpoint.repeatMode)
        localPlayer.setShuffle(checkpoint.isShuffled)
        localPlayer.play(tracks, startingAt: index, position: checkpoint.progress, autoplay: autoplay, source: .none)
        restorableCheckpoint = nil
        syncMirroredState(forceWidgetCheck: true)
    }

    private func clearCheckpoint() {
        checkpointTask?.cancel()
        checkpointTask = nil
        restorableCheckpoint = nil
        lastReportedCheckpointTrackIDs = []
        if let url = localCheckpointURL {
            try? FileManager.default.removeItem(at: url)
        }
        lastCheckpointSavedAt = .distantPast
        Task {
            await WatchOfflineManager.shared.reportCheckpointState([])
            await CloudSyncEngine.shared.clearPlaybackCheckpoint()
        }
    }

    private func clearCheckpointIfPresent() {
        let hasFile = localCheckpointURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        guard restorableCheckpoint != nil || hasFile else { return }
        clearCheckpoint()
    }

    // MARK: - App Group Snapshots & Coalesced Widget Reloads

    func refreshQuickPlaySnapshot(pinnedPlaylists: [WatchPinnedPlaylist]? = nil) {
        let pinned = pinnedPlaylists ?? WatchOfflineManager.shared.config.pinList.pinnedPlaylists
        let offlineCount = WatchOfflineManager.shared.items.count

        var items: [WatchQuickPlayItem] = [
            WatchQuickPlayItem(
                id: "daily",
                title: "每日推荐",
                subtitle: "全平台聚合精选",
                systemImage: "sparkles",
                deepLink: WatchDeepLinks.url("daily")
            ),
            WatchQuickPlayItem(
                id: "offline",
                title: "已下载",
                subtitle: offlineCount > 0 ? "已下载 \(offlineCount) 首" : "离线播放",
                systemImage: "arrow.down.circle.fill",
                deepLink: WatchDeepLinks.url("offline")
            ),
            WatchQuickPlayItem(
                id: "fm",
                title: "私人漫游",
                subtitle: "随心电台",
                systemImage: "dot.radiowaves.left.and.right",
                deepLink: WatchDeepLinks.url("fm")
            )
        ]

        for playlist in pinned.prefix(3) {
            if let url = URL(string: "\(GoCoIdentity.watchURLScheme)://playlist/\(playlist.id)") {
                items.append(
                    WatchQuickPlayItem(
                        id: "playlist:\(playlist.id)",
                        title: playlist.name,
                        subtitle: playlist.provider.name,
                        systemImage: "music.note.list",
                        deepLink: url
                    )
                )
            }
        }

        let snapshot = WatchQuickPlaySnapshot(
            items: items,
            offlineTrackCount: offlineCount,
            updatedAt: Date()
        )
        GoCoAppGroup.writeQuickPlay(snapshot, to: appGroupDirectoryOverride)
        scheduleWidgetReload()
    }

    private func writeNowPlayingSnapshot() {
        guard let track = currentTrack else { return }
        let snapshot = WatchNowPlayingSnapshot(
            trackID: track.id,
            provider: track.provider,
            title: track.name,
            artist: track.artistNames,
            album: track.album.name,
            artworkFilename: artworkThumbnailData != nil ? GoCoAppGroup.artworkThumbFilename : nil,
            artworkRGB: artworkRGB,
            isPlaying: wantsPlayback,
            isFavorite: isFavorite,
            isOffline: isCurrentTrackOffline,
            elapsed: elapsed,
            duration: duration,
            route: route,
            updatedAt: Date()
        )
        GoCoAppGroup.writeNowPlaying(snapshot, to: appGroupDirectoryOverride)
    }

    private func clearWidgetNowPlaying() {
        GoCoAppGroup.writeArtworkThumbnail(nil, to: appGroupDirectoryOverride)
        if let root = appGroupDirectoryOverride ?? GoCoAppGroup.containerURL {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(GoCoAppGroup.nowPlayingFilename))
        }
        lastWidgetSignature = nil
        scheduleWidgetReload()
    }

    /// Writes `WatchNowPlayingSnapshot` and triggers a coalesced WidgetKit reload
    /// ONLY when track / play-state / favorite / offline / route / artwork changes.
    /// NEVER called for 0.5s progress ticks!
    private func syncWidgetStateIfNeeded(force: Bool = false) {
        let signature = WidgetSyncSignature(
            trackID: currentTrack?.id,
            isPlaying: wantsPlayback,
            isFavorite: isFavorite,
            isOffline: isCurrentTrackOffline,
            route: route,
            artworkTrackID: artworkThumbnailData != nil ? loadedArtworkTrackID : nil
        )
        guard force || signature != lastWidgetSignature else { return }
        lastWidgetSignature = signature
        writeNowPlayingSnapshot()
        scheduleWidgetReload()
    }

    private func scheduleWidgetReload() {
        widgetReloadTask?.cancel()
        widgetReloadTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        }
    }

    private func scheduleCheckpointSave(immediate: Bool) {
        guard currentTrack != nil else { return }
        if !immediate, Date().timeIntervalSince(lastCheckpointSavedAt) < 15 { return }
        if !immediate, checkpointTask != nil { return }
        checkpointTask?.cancel()
        checkpointTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(for: .seconds(1))
            }
            guard let self, !Task.isCancelled else { return }
            self.checkpointTask = nil
            await self.saveCloudCheckpoint()
        }
    }

    // MARK: - Sub-Engine Binding & Artwork Processing

    private func bindSubEngines() {
        // Mirror localPlayer state changes.
        localPlayer.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.route == .local else { return }
                    self.syncMirroredState(forceWidgetCheck: false)
                }
            }
            .store(in: &cancellables)

        // Mirror remotePlayer state & iPhone banner changes.
        remotePlayer.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.updateIPhoneBannerState()
                    if self.route == .remoteIPhone {
                        self.syncMirroredState(forceWidgetCheck: false)
                    }
                }
            }
            .store(in: &cancellables)

        // Observe offline items & config changes to refresh quick-play and offline badges.
        WatchOfflineManager.shared.$items
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if let track = self.currentTrack, self.route == .local {
                    self.isCurrentTrackOffline = WatchOfflineManager.shared.isOffline(track)
                    self.syncWidgetStateIfNeeded()
                }
                self.refreshQuickPlaySnapshot()
            }
            .store(in: &cancellables)

        WatchOfflineManager.shared.$config
            .receive(on: RunLoop.main)
            .sink { [weak self] config in
                guard let self else { return }
                if self.playbackMode != config.playbackMode {
                    self.playbackMode = config.playbackMode
                }
                self.refreshQuickPlaySnapshot(pinnedPlaylists: config.pinList.pinnedPlaylists)
            }
            .store(in: &cancellables)

        // Reset catalog caches when WatchAccountStore updates accounts.
        WatchAccountStore.shared.$accounts
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.catalog.handleAccountsChanged()
            }
            .store(in: &cancellables)
    }

    private func applyPlaybackModePolicy() {
        switch playbackMode {
        case .standalone:
            if route != .local {
                setCoordinatorError(nil)
        switchRoute(to: .local)
            }
        case .companionRemote:
            if isIPhoneReachable && !localPlayer.wantsPlayback && route != .remoteIPhone {
                switchRoute(to: .remoteIPhone)
            }
        case .auto:
            // Auto mode never interrupts active local playback; gentle banner invites user to switch/handoff.
            break
        }
    }

    private func updateIPhoneBannerState() {
        isIPhoneReachable = remotePlayer.isReachable
        if let track = remotePlayer.currentTrack, remotePlayer.wantsPlayback || remotePlayer.isReachable {
            isIPhoneActivelyPlaying = remotePlayer.wantsPlayback
            iPhoneRemoteTrackSummary = WatchRemoteTrackSummary(
                trackID: track.id,
                title: track.name,
                artist: track.artistNames,
                artworkURL: track.album.picUrl,
                isPlaying: remotePlayer.wantsPlayback,
                elapsed: remotePlayer.elapsed,
                duration: remotePlayer.duration
            )
        } else {
            isIPhoneActivelyPlaying = false
            iPhoneRemoteTrackSummary = nil
        }

        if playbackMode == .companionRemote, isIPhoneActivelyPlaying, !localPlayer.wantsPlayback, route != .remoteIPhone {
            switchRoute(to: .remoteIPhone)
        }
    }

    private var activeEngineErrorMessage: String? {
        route == .local ? localPlayer.errorMessage : remotePlayer.errorMessage
    }

    private func setCoordinatorError(_ message: String?) {
        coordinatorErrorMessage = message
        errorMessage = message ?? activeEngineErrorMessage
    }

    private func syncMirroredState(forceWidgetCheck: Bool) {
        let trackChanged: Bool
        let engineError: String?
        switch route {
        case .local:
            queue = localPlayer.queue
            currentIndex = localPlayer.currentIndex
            trackChanged = currentTrack?.id != localPlayer.currentTrack?.id
            currentTrack = localPlayer.currentTrack
            elapsed = localPlayer.elapsed
            duration = localPlayer.duration
            wantsPlayback = localPlayer.wantsPlayback
            isBuffering = localPlayer.isBuffering
            engineError = localPlayer.errorMessage
            repeatMode = localPlayer.repeatMode
            isShuffleEnabled = localPlayer.isShuffleEnabled
            isCurrentTrackOffline = localPlayer.currentTrackIsOffline
            resolvedQuality = localPlayer.resolvedQuality
            resolvedSourceName = localPlayer.resolvedSourceName
            activeAudioSessionPolicy = localPlayer.activeAudioSessionPolicy
            if localPlayer.didFinishPlayback, !wantsPlayback {
                clearCheckpointIfPresent()
            }
        case .remoteIPhone:
            queue = remotePlayer.queue
            currentIndex = remotePlayer.currentIndex
            trackChanged = currentTrack?.id != remotePlayer.currentTrack?.id
            currentTrack = remotePlayer.currentTrack
            elapsed = remotePlayer.elapsed
            duration = remotePlayer.duration
            wantsPlayback = remotePlayer.wantsPlayback
            isBuffering = remotePlayer.isBuffering
            engineError = remotePlayer.errorMessage
            repeatMode = remotePlayer.repeatMode
            isShuffleEnabled = remotePlayer.isShuffleEnabled
            isFavorite = remotePlayer.isFavorite
            remoteVolume = remotePlayer.volume
            isCurrentTrackOffline = currentTrack.map { WatchOfflineManager.shared.isOffline($0) } ?? false
            resolvedQuality = nil
            resolvedSourceName = "iPhone"
            activeAudioSessionPolicy = nil
        }

        if engineError != lastEngineErrorMessage {
            lastEngineErrorMessage = engineError
            if engineError != nil {
                coordinatorErrorMessage = nil
            }
        }
        errorMessage = coordinatorErrorMessage ?? engineError

        lyricsController.update(playbackTime: elapsed)

        if trackChanged || currentTrack?.id != lastLoadedTrackID {
            lastLoadedTrackID = currentTrack?.id
            handleTrackTransition(to: currentTrack)
        } else if wantsPlayback, currentTrack != nil {
            scheduleCheckpointSave(immediate: false)
        }

        syncWidgetStateIfNeeded(force: forceWidgetCheck)
    }

    private func handleTrackTransition(to track: Track?) {
        lyricsController.load(for: track, catalog: catalog, playbackTime: elapsed)
        loadArtwork(for: track)

        guard let track else {
            isFavorite = false
            return
        }

        if route == .local {
            refreshLocalFavoriteStatus(for: track)
        }
        scheduleCheckpointSave(immediate: false)
    }

    private func refreshLocalFavoriteStatus(for track: Track) {
        favoriteTask?.cancel()
        if let cached = catalog.cachedIsFavorite(track) {
            isFavorite = cached
        }
        favoriteTask = Task { [weak self] in
            guard let self else { return }
            let liked = (try? await self.catalog.isFavorite(track)) ?? false
            guard !Task.isCancelled, self.currentTrack?.id == track.id, self.route == .local else { return }
            if self.isFavorite != liked {
                self.isFavorite = liked
                self.syncWidgetStateIfNeeded()
            }
        }
    }

    private func resolveStoredArtwork(for track: Track) async {
        let url = await WatchOfflineManager.shared.artworkFileURL(trackID: track.id)
        if let url {
            storedArtworkURLs[track.id] = url
        } else {
            storedArtworkURLs.removeValue(forKey: track.id)
        }
        guard url != nil, currentTrack?.id == track.id else { return }
        loadArtwork(for: currentTrack)
    }

    private func loadStoredArtwork(at url: URL, for track: Track) {
        let targetTrackID = track.id
        artworkTask = Task { [weak self] in
            let processed = await Task.detached(priority: .utility) {
                () -> (color: WatchArtworkColor?, image: CGImage?, jpegData: Data?)? in
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                return WatchArtworkColor.processArtworkData(data, maxPixelSize: 160, jpegQuality: 0.78)
            }.value
            guard let self, let processed, !Task.isCancelled, self.currentTrack?.id == targetTrackID else { return }

            self.loadedArtworkTrackID = targetTrackID
            self.artworkColor = processed.color
            self.artworkRGB = processed.color?.rgbArray
            self.artworkImage = processed.image
            self.artworkThumbnailData = processed.jpegData

            if self.route == .local {
                self.localPlayer.setArtworkImage(processed.image)
            }
            if let jpeg = processed.jpegData {
                GoCoAppGroup.writeArtworkThumbnail(jpeg, to: self.appGroupDirectoryOverride)
            }
            self.syncWidgetStateIfNeeded()
        }
    }

    private func loadArtwork(for track: Track?) {
        artworkTask?.cancel()
        guard let track else {
            loadedArtworkTrackID = nil
            artworkColor = nil
            artworkRGB = nil
            artworkImage = nil
            artworkThumbnailData = nil
            localPlayer.setArtworkImage(nil)
            return
        }
        if loadedArtworkTrackID == track.id, artworkImage != nil {
            return
        }

        loadedArtworkTrackID = nil
        artworkColor = nil
        artworkRGB = nil
        artworkImage = nil
        artworkThumbnailData = nil
        localPlayer.setArtworkImage(nil)

        // Offline audio carries its own 300×300 cover; it is the only source
        // that works without a connection, so it is tried first.
        if let localArtwork = storedArtworkURLs[track.id],
           FileManager.default.fileExists(atPath: localArtwork.path) {
            loadStoredArtwork(at: localArtwork, for: track)
            return
        }
        // The cover may still be unloading from the sidecar transfer.
        Task { await self.resolveStoredArtwork(for: track) }
        guard let rawPic = track.album.picUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPic.isEmpty,
              let url = rawPic.resizedImageURL(256) ?? URL(string: rawPic) else {
            return
        }
        // A local track's artwork lives on the iPhone; its file URL is not
        // readable here, so show the placeholder instead of a failed request.
        guard url.scheme?.lowercased() != "file" else { return }

        let targetTrackID = track.id
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
            let processed = await Task.detached(priority: .utility) {
                WatchArtworkColor.processArtworkData(data, maxPixelSize: 160, jpegQuality: 0.78)
            }.value
            guard let self, !Task.isCancelled, self.currentTrack?.id == targetTrackID else { return }

            self.loadedArtworkTrackID = targetTrackID
            self.artworkColor = processed.color
            self.artworkRGB = processed.color?.rgbArray
            self.artworkImage = processed.image
            self.artworkThumbnailData = processed.jpegData

            if self.route == .local {
                self.localPlayer.setArtworkImage(processed.image)
            }
            if let jpeg = processed.jpegData {
                GoCoAppGroup.writeArtworkThumbnail(jpeg, to: self.appGroupDirectoryOverride)
            }
            self.syncWidgetStateIfNeeded()
        }
    }

    // MARK: - WatchSystemRemoteCommandDelegate

    func handleRemotePlay() { resume() }
    func handleRemotePause() { pause() }
    func handleRemoteTogglePlayPause() { togglePlayback() }
    func handleRemoteNext() { next() }
    func handleRemotePrevious() { previous() }
    func handleRemoteSeek(to seconds: TimeInterval) { seek(to: seconds) }
}

