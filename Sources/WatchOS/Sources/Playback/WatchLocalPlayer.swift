import AVFoundation
import Combine
import GoCoMusicKit
import Foundation
import ImageIO
import MediaPlayer
import Network
import WatchKit

/// Explicit network reachability classification for adaptive audio quality on watchOS.
enum WatchNetworkState: String, Equatable, Sendable {
    case offline
    case cellular
    case wifi
    case other

    var isReachable: Bool { self != .offline }

    init(path: NWPath) {
        guard path.status == .satisfied else {
            self = .offline
            return
        }
        if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) {
            self = .wifi
        } else if path.usesInterfaceType(.cellular) {
            self = .cellular
        } else {
            self = .other
        }
    }
}

/// Explicitly distinguishes temporary Qishui hard-link leases from persistent
/// offline files so releasing playback NEVER deletes an offline track.
enum TrackLease {
    case qishuiTemp(URL)
    case offline(OfflinePlaybackLease)
    case none
}

/// Safe Qishui temp-file lease management. Only `watch-playback-<UUID>.m4a`
/// files inside `QishuiAudio.directory` may ever be unlinked by playback.
enum WatchQishuiLeasePolicy {
    static let leasePrefix = "watch-playback-"

    static func isTempLeaseURL(_ url: URL, directory: URL = QishuiAudio.directory) -> Bool {
        let file = url.standardizedFileURL
        let name = file.deletingPathExtension().lastPathComponent
        return url.isFileURL
            && file.pathExtension == "m4a"
            && file.deletingLastPathComponent() == directory.standardizedFileURL
            && name.hasPrefix(leasePrefix)
            && UUID(uuidString: String(name.dropFirst(leasePrefix.count))) != nil
    }

    static func makeTempLeaseURL(directory: URL = QishuiAudio.directory) -> URL {
        directory
            .appendingPathComponent(leasePrefix + UUID().uuidString)
            .appendingPathExtension("m4a")
    }

    /// Removes ONLY temp `watch-playback-<UUID>.m4a` leases and 64-hex decrypted temp
    /// files inside `QishuiAudio.directory`. Never touches `Application Support/WatchOffline/`.
    static func cleanStaleTempLeases(in directory: URL = QishuiAudio.directory) {
        let manager = FileManager.default
        let standardizedDir = directory.standardizedFileURL
        guard let entries = try? manager.contentsOfDirectory(
            at: standardizedDir,
            includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants]
        ) else { return }

        for entry in entries {
            if isTempLeaseURL(entry, directory: standardizedDir) || QishuiAudio.localURL(entry) != nil {
                try? manager.removeItem(at: entry)
            }
        }
    }
}

/// Optional delegate allowing `WatchPlaybackCoordinator` to route hardware /
/// AirPods / Now Playing remote commands to either local or remote iPhone engine.
@MainActor
protocol WatchSystemRemoteCommandDelegate: AnyObject {
    func handleRemotePlay()
    func handleRemotePause()
    func handleRemoteTogglePlayPause()
    func handleRemoteNext()
    func handleRemotePrevious()
    func handleRemoteSeek(to seconds: TimeInterval)
}

enum WatchLocalPlaybackError: LocalizedError {
    case offlineUnavailable
    case localFileNotOnWatch
    case cellularStreamingDisabled
    case unplayable(String?)

    var errorDescription: String? {
        switch self {
        case .offlineUnavailable:
            return "当前处于离线状态，且未下载此歌曲"
        case .localFileNotOnWatch:
            return "此歌曲尚未传输至 Apple Watch，请先在 iPhone 上传输"
        case .cellularStreamingDisabled:
            return "已停用蜂窝网络播放"
        case .unplayable(let reason):
            return reason?.isEmpty == false ? reason : "音频暂时无法播放"
        }
    }
}

/// Standalone watchOS playback engine built on `AVQueuePlayer` with:
/// - 4-tier source resolution (Offline -> Official network-aware -> 5-platform Unblock -> iPhone Custom Unblock proxy)
/// - Qishui encrypted audio lease isolation (`TrackLease`)
/// - Seamless next-track preloading via `AVQueuePlayer`
/// - Repeat / shuffle modes, `AVAudioSession`, `MPNowPlayingInfoCenter`, `MPRemoteCommandCenter`
/// - Local and NetEase playback history reporting
@MainActor
final class WatchLocalPlayer: ObservableObject, WatchPlaybackEngine {
    private struct ResolvedPlaybackItem {
        let url: URL
        let lease: TrackLease
        let isOffline: Bool
        let quality: AudioQuality?
        let bitrate: Int?
        let sourceName: String?
        let deliveryMode: String
        let unblockSource: String?
        let pluginID: String?
        let requestedQuality: AudioQuality?
    }

    private struct ItemMetadata {
        let isOffline: Bool
        let quality: AudioQuality?
        let sourceName: String?
        let deliveryMode: String
        let unblockSource: String?
        let pluginID: String?
        let requestedQuality: AudioQuality?
    }

    private struct ActiveTelemetryPlayback {
        let trackID: Int
        let sourcePlatform: String
        let deliveryMode: String
        let unblockSource: String?
        let pluginID: String?
        let pluginOrigin: String
        let servedQuality: String?
    }

    private struct QishuiPrepKey: Hashable {
        let trackID: String
        let quality: AudioQuality
    }

    @Published private(set) var queue: [Track] = []
    @Published private(set) var orderedQueue: [Track] = []
    @Published private(set) var currentIndex: Int?
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var wantsPlayback = false
    @Published private(set) var isBuffering = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published private(set) var isShuffleEnabled = false
    @Published private(set) var networkState: WatchNetworkState = .other
    @Published private(set) var currentTrackIsOffline = false
    @Published private(set) var resolvedQuality: AudioQuality?
    @Published private(set) var resolvedSourceName: String?
    @Published private(set) var currentArtwork: MPMediaItemArtwork?
    @Published private(set) var activeAudioSessionPolicy: WatchAudioSessionPolicyKind?
    @Published var speakerPlaybackMode: WatchSpeakerPlaybackMode {
        didSet {
            guard oldValue != speakerPlaybackMode else { return }
            UserDefaults.standard.set(speakerPlaybackMode.rawValue, forKey: Self.speakerPlaybackModeKey)
            handleSpeakerPolicySettingChanged()
        }
    }
    @Published var speakerKeepAliveEnabled: Bool {
        didSet {
            guard oldValue != speakerKeepAliveEnabled else { return }
            UserDefaults.standard.set(speakerKeepAliveEnabled, forKey: Self.speakerKeepAliveKey)
            updateSpeakerKeepAlive()
        }
    }

    var isUsingSpeakerCompatMode: Bool {
        activeAudioSessionPolicy == .speakerCompat
    }

    var currentTrack: Track? {
        guard let currentIndex, queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    var didFinishPlayback: Bool { isFinished }

    var canAdvance: Bool {
        nextTrackIndex(after: currentIndex, automatic: false) != nil
    }

    var canGoBack: Bool {
        guard let currentIndex else { return false }
        return currentIndex > 0 || elapsed > 0 || (repeatMode == .all && queue.count > 1)
    }

    /// When false, `WatchLocalPlayer` yields `MPNowPlayingInfoCenter` ownership
    /// (e.g., while `WatchPlaybackCoordinator` is controlling iPhone remotely).
    var managesNowPlayingInfo = true

    /// Delegate for AirPods / system Now Playing commands so coordinator can
    /// route commands to whichever player is active.
    weak var remoteCommandDelegate: (any WatchSystemRemoteCommandDelegate)?

    /// Quality policy override; defaults to reading `WatchOfflineManager.shared.config.qualityPolicy`.
    var qualityPolicyProvider: () -> WatchNetworkQualityPolicy = {
        WatchOfflineManager.shared.config.qualityPolicy
    }

    /// Optional callback invoked when `currentTrack` changes.
    var onTrackDidChange: ((Track?) -> Void)?

    private static var didCleanLaunchTempLeases = false
    private static let maxNetworkRetryAttempts = 3
    private static let speakerPlaybackModeKey = "watch.speaker.playbackMode.v1"
    private static let speakerKeepAliveKey = "watch.speaker.keepAlive.v1"

    private let player = AVQueuePlayer()
    private var network = NWPathMonitor()
    private let networkQueue = DispatchQueue(label: "com.iodevo.goco.watch.local-player.network-path")
    private var networkGeneration = UUID()
    private let audioSession = AVAudioSession.sharedInstance()
    private let speakerKeepAlive = WatchSpeakerKeepAlive()
    private let nowPlaying = MPNowPlayingInfoCenter.default()
    private let remoteCommands = MPRemoteCommandCenter.shared()
    private let localHistoryRecorder = LocalHistoryRecorder()
    private let neteaseHistoryReporter = PlaybackHistoryReporter()

    private var selectedItem: AVPlayerItem?
    private var preloadedItem: AVPlayerItem?
    private var preloadedTrackIndex: Int?
    private var retainedLeases: [ObjectIdentifier: TrackLease] = [:]
    private var itemMetadata: [ObjectIdentifier: ItemMetadata] = [:]
    private var qishuiPreparing: [QishuiPrepKey: Int] = [:]
    private var pendingSeekPosition: TimeInterval?

    private var loadTask: Task<Void, Never>?
    private var preloadTask: Task<Void, Never>?
    private var itemObserver: NSKeyValueObservation?
    private var playerObservers: [NSKeyValueObservation] = []
    private var notifications: [NSObjectProtocol] = []
    private var tickObserver: Any?
    private var remoteTargets: [(MPRemoteCommand, Any)] = []

    private var loadGeneration = UUID()
    private var didRetry = false
    private var isFinished = false
    private var resumeAfterInterruption = false
    private var audioSessionActive: Bool { activeAudioSessionPolicy != nil }
    private var waitingForNetwork = false
    private var hasReceivedPathSample = false
    private var networkRetryAttempt = 0
    private var networkRetryTask: Task<Void, Never>?
    private var activeNeteaseSession: PlaybackHistoryReporter.Session?
    private var activeTelemetryPlayback: ActiveTelemetryPlayback?
    private var lastAttemptedDeliveryMode: String?
    private var lastAttemptedPluginID: String?
    private var lastAttemptedUnblockSource: String?
    private var playSource: PlaySource = .none
    private(set) var playsOfflineOnly = false

    init() {
        let defaults = UserDefaults.standard
        self.speakerPlaybackMode = defaults.string(forKey: Self.speakerPlaybackModeKey)
            .flatMap(WatchSpeakerPlaybackMode.init(rawValue:)) ?? .auto
        self.speakerKeepAliveEnabled = defaults.object(forKey: Self.speakerKeepAliveKey) as? Bool ?? true

        if !Self.didCleanLaunchTempLeases {
            Self.didCleanLaunchTempLeases = true
            WatchQishuiLeasePolicy.cleanStaleTempLeases()
        }

        player.actionAtItemEnd = .advance
        player.automaticallyWaitsToMinimizeStalling = true
        watchPlayer()
        registerRemoteCommands()
        updateRemoteCommands()

        startNetworkMonitor()
    }

    /// Re-evaluates connectivity from scratch. `NWPathMonitor` keeps serving its
    /// last sample while the watch app is suspended, so a monitor that went to
    /// sleep on `.unsatisfied` can keep reporting "offline" long after Wi-Fi is
    /// back. Replacing it forces a fresh evaluation without polling.
    func refreshNetworkPath() {
        network.cancel()
        hasReceivedPathSample = false
        startNetworkMonitor()
    }

    private func startNetworkMonitor() {
        let monitor = NWPathMonitor()
        let generation = UUID()
        networkGeneration = generation
        network = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let state = WatchNetworkState(path: path)
            Task { @MainActor in
                guard let self, self.networkGeneration == generation else { return }
                self.hasReceivedPathSample = true
                self.networkState = state
                if state.isReachable {
                    self.networkRetryAttempt = 0
                }
                if state.isReachable, self.waitingForNetwork {
                    self.waitingForNetwork = false
                    self.resume()
                }
            }
        }
        monitor.start(queue: networkQueue)
    }

    deinit {
        network.cancel()
        loadTask?.cancel()
        preloadTask?.cancel()
        networkRetryTask?.cancel()
        if let tickObserver { player.removeTimeObserver(tickObserver) }
        notifications.forEach(NotificationCenter.default.removeObserver)
        for (command, target) in remoteTargets { command.removeTarget(target) }
    }

    // MARK: - WatchPlaybackEngine

    func play(_ tracks: [Track], startingAt index: Int = 0) {
        play(tracks, startingAt: index, position: 0, autoplay: true, source: .none)
    }

    func play(
        _ tracks: [Track],
        startingAt index: Int = 0,
        position: TimeInterval = 0,
        autoplay: Bool = true,
        source: PlaySource = .none,
        offlineOnly: Bool = false
    ) {
        guard tracks.indices.contains(index) else { return }
        resetNetworkRetry()
        finishActiveReporting(completed: false)
        tracks.forEach { PlatformMusicAPI.shared.restore($0) }
        playSource = source
        playsOfflineOnly = offlineOnly
        orderedQueue = tracks

        let startIndex: Int
        if isShuffleEnabled, tracks.count > 1 {
            let chosen = tracks[index]
            var rest = tracks
            rest.remove(at: index)
            rest.shuffle()
            queue = [chosen] + rest
            startIndex = 0
        } else {
            queue = tracks
            startIndex = index
        }

        currentIndex = nil
        loadTrack(at: startIndex, position: max(0, position), retry: false, autoplay: autoplay)
    }

    func togglePlayback() {
        if wantsPlayback { pause() }
        else { resume() }
    }

    func resume() {
        waitingForNetwork = false
        guard !wantsPlayback, let index = currentIndex else { return }
        if isFinished || errorMessage != nil {
            loadTrack(at: index, position: isFinished ? 0 : elapsed, retry: false, autoplay: true)
            return
        }
        wantsPlayback = true
        if let selectedItem {
            if audioSessionActive && audioSession.category == .playback && audioSession.mode == .default {
                player.play()
                updateSpeakerKeepAlive()
                preloadNext()
            } else {
                activateAndResume(item: selectedItem)
            }
        } else {
            loadTrack(at: index, position: elapsed, retry: false, autoplay: true)
            return
        }
        updateBuffering()
        updateNowPlaying()
    }

    func pause() {
        cancelNetworkRetry()
        waitingForNetwork = false
        resumeAfterInterruption = false
        wantsPlayback = false
        speakerKeepAlive.stop()
        player.pause()
        localHistoryRecorder.discontinuity()
        updateBuffering()
        updateNowPlaying()
    }

    func stop() {
        resetNetworkRetry()
        finishActiveReporting(completed: false)
        loadGeneration = UUID()
        loadTask?.cancel()
        discardItems()
        currentIndex = nil
        queue = []
        orderedQueue = []
        elapsed = 0
        duration = 0
        errorMessage = nil
        currentTrackIsOffline = false
        resolvedQuality = nil
        resolvedSourceName = nil
        currentArtwork = nil
        pause()
        deactivateAudioSession()
        onTrackDidChange?(nil)
    }

    func next() {
        guard let nextIndex = nextTrackIndex(after: currentIndex, automatic: false) else { return }
        finishActiveReporting(completed: false)
        if let preloadedItem, preloadedTrackIndex == nextIndex,
           wantsPlayback, player.currentItem === selectedItem {
            player.advanceToNextItem()
            if player.currentItem === preloadedItem {
                didSwitch(to: preloadedItem)
                return
            }
        }
        loadTrack(at: nextIndex, position: 0, retry: false, autoplay: true)
    }

    func previous() {
        guard let index = currentIndex else { return }
        if elapsed > 3 {
            seek(to: 0)
            return
        }
        if index > 0 {
            finishActiveReporting(completed: false)
            loadTrack(at: index - 1, position: 0, retry: false, autoplay: true)
        } else if repeatMode == .all, queue.count > 1 {
            finishActiveReporting(completed: false)
            loadTrack(at: queue.count - 1, position: 0, retry: false, autoplay: true)
        } else {
            seek(to: 0)
        }
    }

    func jump(to index: Int) {
        guard queue.indices.contains(index) else { return }
        if index == currentIndex {
            resume()
        } else {
            finishActiveReporting(completed: false)
            loadTrack(at: index, position: 0, retry: false, autoplay: true)
        }
    }

    /// Inserts `track` right after the playing song without interrupting it.
    /// The preloaded item is dropped, because the next index has moved.
    func insertNext(_ track: Track) {
        guard currentIndex != nil, !queue.isEmpty else {
            play([track], startingAt: 0)
            return
        }
        PlatformMusicAPI.shared.restore(track)
        let index = (currentIndex ?? 0) + 1
        queue.insert(track, at: min(index, queue.count))
        orderedQueue.insert(track, at: min(index, orderedQueue.count))
        refreshPreloadForQueueChange()
        updateRemoteCommands()
    }

    func seek(to seconds: TimeInterval) {
        guard seconds.isFinite, let index = currentIndex else { return }
        let maxDuration = duration > 0 ? duration : (currentTrack?.duration ?? 0)
        let position = maxDuration > 0 ? min(max(seconds, 0), maxDuration) : max(seconds, 0)
        if isFinished {
            loadTrack(at: index, position: position, retry: false, autoplay: false)
            return
        }
        guard let item = selectedItem, player.currentItem === item else {
            pendingSeekPosition = position
            elapsed = position
            updateNowPlaying()
            return
        }
        pendingSeekPosition = nil
        elapsed = position
        localHistoryRecorder.discontinuity()
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
        updateNowPlaying()
    }

    // MARK: - Repeat, Shuffle & Artwork

    func cycleRepeatMode() {
        setRepeatMode(repeatMode.next)
    }

    func setRepeatMode(_ mode: RepeatMode) {
        guard repeatMode != mode else { return }
        repeatMode = mode
        refreshPreloadForQueueChange()
        updateRemoteCommands()
    }

    func toggleShuffle() {
        setShuffle(!isShuffleEnabled)
    }

    func setShuffle(_ enabled: Bool) {
        guard isShuffleEnabled != enabled else { return }
        isShuffleEnabled = enabled
        guard !queue.isEmpty else { return }

        let activeTrack = currentTrack
        if enabled {
            if let activeTrack {
                var others = orderedQueue.filter { $0.id != activeTrack.id }
                others.shuffle()
                queue = [activeTrack] + others
                currentIndex = 0
            } else {
                queue = orderedQueue.shuffled()
            }
        } else {
            queue = orderedQueue
            if let activeTrack {
                currentIndex = queue.firstIndex(where: { $0.id == activeTrack.id })
            }
        }
        refreshPreloadForQueueChange()
        updateRemoteCommands()
    }

    /// Updates `MPNowPlayingInfoCenter` artwork image provided by `WatchPlaybackCoordinator`.
    func setArtworkImage(_ cgImage: CGImage?) {
        guard let cgImage else {
            currentArtwork = nil
            updateNowPlaying()
            return
        }
        let uiImage = UIImage(cgImage: cgImage)
        currentArtwork = MPMediaItemArtwork(boundsSize: uiImage.size) { _ in uiImage }
        updateNowPlaying()
    }

    func refreshNowPlayingInfo() {
        updateNowPlaying()
    }

    // MARK: - 4-Tier Audio Source Resolution

    private func resolveAudio(for track: Track, isPreload: Bool) async throws -> ResolvedPlaybackItem {
        if !isPreload {
            lastAttemptedDeliveryMode = nil
            lastAttemptedPluginID = nil
            lastAttemptedUnblockSource = nil
        }

        // Tier 1: Local offline file via WatchOfflineManager (works offline, zero network).
        if let offlineLease = await WatchOfflineManager.shared.acquireOfflinePlayback(for: track) {
            let mode = track.isGoCoLocal ? "local" : "offline"
            if !isPreload { lastAttemptedDeliveryMode = mode }
            GoCoRunLog.debug(.watch, "解析播放源 trackID=\(track.id) tier=offline quality=\(offlineLease.descriptor.identity.quality)")
            return ResolvedPlaybackItem(
                url: offlineLease.url,
                lease: .offline(offlineLease),
                isOffline: true,
                quality: AudioQuality(rawValue: offlineLease.descriptor.identity.quality),
                bitrate: nil,
                sourceName: track.isGoCoLocal ? "本地文件" : "已下载",
                deliveryMode: mode,
                unblockSource: nil,
                pluginID: nil,
                requestedQuality: nil
            )
        }

        // An imported file has no platform behind it: without its stored copy
        // there is nothing to stream, and no network request would help.
        if track.isGoCoLocal {
            if !isPreload { lastAttemptedDeliveryMode = "local" }
            throw WatchLocalPlaybackError.localFileNotOnWatch
        }
        if playsOfflineOnly {
            if !isPreload { lastAttemptedDeliveryMode = "offline" }
            throw WatchLocalPlaybackError.offlineUnavailable
        }

        let policy = qualityPolicyProvider()
        // Ask the path monitor for a fresh sample instead of trusting the last
        // delivered update: on watchOS it can keep reporting `.unsatisfied`
        // after the watch has already joined Wi-Fi (or just woke up), and that
        // stale state used to block Wi-Fi-only playback outright. Only the
        // cellular switch stays a hard gate; reachability is confirmed by the
        // actual stream request below.
        let connection = freshNetworkState()
        if connection == .cellular, !policy.allowCellularStreaming {
            if !isPreload { lastAttemptedDeliveryMode = "stream_official" }
            throw WatchLocalPlaybackError.cellularStreamingDisabled
        }

        let requestedQuality: AudioQuality = (connection == .cellular)
            ? policy.cellularQuality
            : policy.wifiQuality

        if track.provider != .netease {
            PlatformMusicAPI.shared.restore(track)
        }

        var officialError: Error?

        // Tier 2: Official platform stream with network-aware quality.
        if !isPreload { lastAttemptedDeliveryMode = "stream_official" }
        do {
            if let official = try await resolveOfficialStream(for: track, quality: requestedQuality) {
                GoCoRunLog.debug(.watch, "解析播放源 trackID=\(track.id) tier=official network=\(connection.rawValue) quality=\(official.quality?.rawValue ?? requestedQuality.rawValue) source=\(official.sourceName)")
                return official
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            officialError = error
            GoCoRunLog.debug(.watch, "解析播放源失败（官方） trackID=\(track.id) network=\(connection.rawValue) reason=\(GoCoRunLog.describe(error))")
        }

        // Plugin code and credentials live on iPhone. The phone resolves the
        // stream in the plugin's scoped runtime; watchOS only plays the URL.
        var attemptedPluginProxy = false
        var pluginID: String?
        if let descriptor = PluginSourceDirectory.shared.descriptor(for: track.provider) {
            attemptedPluginProxy = true
            pluginID = descriptor.pluginID
            if !isPreload {
                lastAttemptedDeliveryMode = "stream_plugin_proxy"
                lastAttemptedPluginID = descriptor.pluginID
            }
            do {
                let proxy = try await WatchCompanionClient.shared.requestPluginStream(
                    for: track,
                    quality: requestedQuality
                )
                guard let url = proxy.streamURL, isAllowedRemotePlaybackURL(url) else {
                    throw WatchLocalPlaybackError.unplayable("插件未返回可播放地址。")
                }
                GoCoRunLog.debug(.watch, "解析播放源 trackID=\(track.id) tier=plugin-proxy network=\(connection.rawValue) quality=\(proxy.quality?.rawValue ?? requestedQuality.rawValue) source=\(proxy.sourceName ?? track.provider.name)")
                return ResolvedPlaybackItem(
                    url: url,
                    lease: .none,
                    isOffline: false,
                    quality: proxy.quality ?? requestedQuality,
                    bitrate: proxy.bitrate,
                    sourceName: proxy.sourceName ?? track.provider.name,
                    deliveryMode: "stream_plugin_proxy",
                    unblockSource: nil,
                    pluginID: pluginID,
                    requestedQuality: requestedQuality
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                officialError = error
                GoCoRunLog.debug(.watch, "解析播放源失败（插件代理） trackID=\(track.id) reason=\(GoCoRunLog.describe(error))")
            }
        }

        // Tier 3: Cross-platform official unblock (5 platforms via UnblockResolver).
        let resolution = await UnblockResolver.resolve(
            track,
            quality: requestedQuality,
            purpose: isPreload ? .prefetch : .playback,
            platformOrder: GoCoMusicKitHooks.platformOrderProvider()
        )
        try Task.checkCancellation()

        if let source = resolution.source {
            if !isPreload {
                lastAttemptedDeliveryMode = "stream_unblock"
                lastAttemptedPluginID = nil
                lastAttemptedUnblockSource = source.id.rawValue
            }
            if let localQishui = QishuiAudio.localURL(source.url) {
                let leaseURL = try createQishuiTempLease(from: localQishui)
                GoCoRunLog.debug(.watch, "解析播放源 trackID=\(track.id) tier=unblock-local network=\(connection.rawValue) source=\(source.id.rawValue) quality=\(source.quality?.rawValue ?? requestedQuality.rawValue)")
                return ResolvedPlaybackItem(
                    url: leaseURL,
                    lease: .qishuiTemp(leaseURL),
                    isOffline: false,
                    quality: source.quality ?? requestedQuality,
                    bitrate: source.bitrate,
                    sourceName: source.displayName,
                    deliveryMode: "stream_unblock",
                    unblockSource: source.id.rawValue,
                    pluginID: nil,
                    requestedQuality: requestedQuality
                )
            }
            if isAllowedRemotePlaybackURL(source.url) {
                GoCoRunLog.debug(.watch, "解析播放源 trackID=\(track.id) tier=unblock network=\(connection.rawValue) source=\(source.id.rawValue) quality=\(source.quality?.rawValue ?? requestedQuality.rawValue)")
                return ResolvedPlaybackItem(
                    url: source.url,
                    lease: .none,
                    isOffline: false,
                    quality: source.quality ?? requestedQuality,
                    bitrate: source.bitrate,
                    sourceName: source.displayName,
                    deliveryMode: "stream_unblock",
                    unblockSource: source.id.rawValue,
                    pluginID: nil,
                    requestedQuality: requestedQuality
                )
            }
        }

        // Tier 4: Optional iPhone online proxy custom-unblock when Watch is reachable to iPhone.
        if !isPreload, !attemptedPluginProxy, WatchCompanionClient.shared.isReachable {
            lastAttemptedDeliveryMode = "stream_unblock"
            lastAttemptedPluginID = nil
            lastAttemptedUnblockSource = "iphone_proxy"
            if let proxy = try? await WatchCompanionClient.shared.requestCustomUnblock(
                for: track,
                quality: requestedQuality
            ), let url = proxy.streamURL, isAllowedRemotePlaybackURL(url) {
                GoCoRunLog.debug(.watch, "解析播放源 trackID=\(track.id) tier=iphone-proxy network=\(connection.rawValue) source=\(proxy.sourceName ?? "iPhone") quality=\(proxy.quality?.rawValue ?? requestedQuality.rawValue)")
                return ResolvedPlaybackItem(
                    url: url,
                    lease: .none,
                    isOffline: false,
                    quality: proxy.quality ?? requestedQuality,
                    bitrate: proxy.bitrate,
                    sourceName: proxy.sourceName ?? "iPhone 代理音源",
                    deliveryMode: "stream_unblock",
                    unblockSource: "iphone_proxy",
                    pluginID: nil,
                    requestedQuality: requestedQuality
                )
            }
            GoCoRunLog.debug(.watch, "解析播放源失败（iPhone 代理） trackID=\(track.id)")
        }

        if !isPreload {
            lastAttemptedDeliveryMode = attemptedPluginProxy ? "stream_plugin_proxy" : "stream_official"
            lastAttemptedPluginID = attemptedPluginProxy ? pluginID : nil
            lastAttemptedUnblockSource = nil
        }

        // Every tier failed. Only blame the network when the monitor still
        // reports no usable path after the attempt; otherwise surface the real
        // provider error so a reachable-but-broken source is not hidden behind
        // "等待网络恢复…".
        if freshNetworkState() == .offline {
            throw WatchLocalPlaybackError.offlineUnavailable
        }

        let reason = resolution.failures.first?.reason
            ?? officialError.map(PlaybackFailure.describe)
        throw WatchLocalPlaybackError.unplayable(reason)
    }

    private func resolveOfficialStream(for track: Track, quality: AudioQuality) async throws -> ResolvedPlaybackItem? {
        let provider = track.provider
        guard MusicProvider.hasLiveSession(provider) || provider == .bodian || provider == .bilibili else { return nil }

        switch provider {
        case .qishui:
            return try await resolveQishuiOfficialStream(for: track, quality: quality)

        case .netease:
            let data = try await MusicProviderContext.scope(.netease) {
                try await NeteaseAPI.preferredSongURL(id: track.id, quality: quality, alwaysHighest: false)
            }
            guard let data,
                  data.freeTrialInfo == nil,
                  data.code == nil || data.code == 200,
                  let address = data.url,
                  let url = track.remotePlaybackURL(address) else {
                return nil
            }
            return ResolvedPlaybackItem(
                url: url,
                lease: .none,
                isOffline: false,
                quality: data.resolvedAudioQuality ?? quality,
                bitrate: data.br > 0 ? data.br : nil,
                sourceName: provider.name,
                deliveryMode: "stream_official",
                unblockSource: nil,
                pluginID: nil,
                requestedQuality: quality
            )

        case .qq, .kugou, .bodian, .bilibili:
            let data = try await MusicProviderContext.scope(provider) {
                try await PlatformMusicAPI.shared.songURLs(ids: [track.id], level: quality.rawValue).first
            }
            guard let data,
                  data.freeTrialInfo == nil,
                  data.code == nil || data.code == 200,
                  let address = data.url else {
                return nil
            }
            if provider == .bilibili,
               let rawURL = URL(string: address),
               let localURL = BilibiliAudio.localURL(rawURL) {
                return ResolvedPlaybackItem(
                    url: localURL,
                    lease: .none,
                    isOffline: false,
                    quality: data.resolvedAudioQuality ?? quality,
                    bitrate: data.br > 0 ? data.br : nil,
                    sourceName: provider.name,
                    deliveryMode: "stream_official",
                    unblockSource: nil,
                    pluginID: nil,
                    requestedQuality: quality
                )
            }
            guard let url = track.remotePlaybackURL(address) else {
                return nil
            }
            return ResolvedPlaybackItem(
                url: url,
                lease: .none,
                isOffline: false,
                quality: data.resolvedAudioQuality ?? quality,
                bitrate: data.br > 0 ? data.br : nil,
                sourceName: provider.name,
                deliveryMode: "stream_official",
                unblockSource: nil,
                pluginID: nil,
                requestedQuality: quality
            )

        default:
            return nil
        }
    }

    private func resolveQishuiOfficialStream(for track: Track, quality: AudioQuality) async throws -> ResolvedPlaybackItem? {
        guard let trackID = track.platformSong?.qishui?.trackID, !trackID.isEmpty else { return nil }
        let api = QishuiMusicAPI.shared
        guard api.isLoggedIn else { return nil }

        let prepKey = QishuiPrepKey(trackID: trackID, quality: quality)
        qishuiPreparing[prepKey, default: 0] += 1
        defer {
            let remaining = qishuiPreparing[prepKey, default: 1] - 1
            if remaining <= 0 {
                qishuiPreparing.removeValue(forKey: prepKey)
                api.discardWatchPreparation(trackID: trackID, quality: quality)
            } else {
                qishuiPreparing[prepKey] = remaining
            }
        }

        let resource = try await api.playback(trackID: trackID, quality: quality)
        if let rawURL = URL(string: resource.url), let local = QishuiAudio.localURL(rawURL) {
            let leaseURL = try createQishuiTempLease(from: local)
            return ResolvedPlaybackItem(
                url: leaseURL,
                lease: .qishuiTemp(leaseURL),
                isOffline: false,
                quality: resource.level,
                bitrate: resource.bitrate,
                sourceName: MusicProvider.qishui.name,
                deliveryMode: "stream_official",
                unblockSource: nil,
                pluginID: nil,
                requestedQuality: quality
            )
        }

        guard let remoteURL = track.remotePlaybackURL(resource.url) else { return nil }
        return ResolvedPlaybackItem(
            url: remoteURL,
            lease: .none,
            isOffline: false,
            quality: resource.level,
            bitrate: resource.bitrate,
            sourceName: MusicProvider.qishui.name,
            deliveryMode: "stream_official",
            unblockSource: nil,
            pluginID: nil,
            requestedQuality: quality
        )
    }

    private func createQishuiTempLease(from decryptedFile: URL) throws -> URL {
        let leaseURL = WatchQishuiLeasePolicy.makeTempLeaseURL()
        try FileManager.default.createDirectory(
            at: QishuiAudio.directory,
            withIntermediateDirectories: true
        )
        try FileManager.default.linkItem(at: decryptedFile, to: leaseURL)
        return leaseURL
    }

    private func isAllowedRemotePlaybackURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else { return false }
        return true
    }

    /// Builds a player item while keeping the "no cellular streaming" setting
    /// honest. Reachability can be unknown (stale `NWPath` sample), so the
    /// preference is also enforced at the asset level instead of relying only
    /// on the classification above.
    private func makePlayerItem(for url: URL) -> AVPlayerItem {
        guard !url.isFileURL, !qualityPolicyProvider().allowCellularStreaming else {
            return AVPlayerItem(url: url)
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetAllowsCellularAccessKey: false])
        return AVPlayerItem(asset: asset)
    }

    // MARK: - Track Loading & Preloading

    private func loadTrack(at index: Int, position: TimeInterval, retry: Bool, autoplay: Bool) {
        guard queue.indices.contains(index) else { return }
        loadTask?.cancel()
        cancelNetworkRetry()
        let generation = UUID()
        loadGeneration = generation
        waitingForNetwork = false
        didRetry = retry
        isFinished = false
        errorMessage = nil
        wantsPlayback = autoplay
        discardItems()

        currentIndex = index
        let track = queue[index]
        elapsed = position
        pendingSeekPosition = position > 0 ? position : nil
        duration = track.duration > 0 ? track.duration : 0
        currentTrackIsOffline = WatchOfflineManager.shared.isOffline(track)
        resolvedQuality = nil
        resolvedSourceName = nil

        onTrackDidChange?(track)
        updateBuffering()
        updateNowPlaying()

        loadTask = Task { [weak self] in
            guard let self else { return }
            var unclaimedLease: TrackLease?
            defer {
                if let unclaimedLease { self.releaseLease(unclaimedLease) }
            }

            do {
                let resolved = try await self.resolveAudio(for: track, isPreload: false)
                unclaimedLease = resolved.lease
                guard self.loadGeneration == generation, !Task.isCancelled else { return }

                if self.wantsPlayback {
                    try await self.activateAudioSession()
                }
                guard self.loadGeneration == generation, !Task.isCancelled else { return }

                let item = self.makePlayerItem(for: resolved.url)
                let identifier = ObjectIdentifier(item)
                self.retainedLeases[identifier] = resolved.lease
                self.itemMetadata[identifier] = ItemMetadata(
                    isOffline: resolved.isOffline,
                    quality: resolved.quality,
                    sourceName: resolved.sourceName,
                    deliveryMode: resolved.deliveryMode,
                    unblockSource: resolved.unblockSource,
                    pluginID: resolved.pluginID,
                    requestedQuality: resolved.requestedQuality
                )
                unclaimedLease = nil

                self.selectedItem = item
                self.currentTrackIsOffline = resolved.isOffline
                self.resolvedQuality = resolved.quality
                self.resolvedSourceName = resolved.sourceName

                self.player.insert(item, after: nil)
                self.observeStatus(of: item)
                let startPosition = self.pendingSeekPosition ?? 0
                self.pendingSeekPosition = nil
                if startPosition > 0 {
                    self.seek(to: startPosition)
                }

                self.beginReporting(for: track, resolved: resolved)

                if self.wantsPlayback {
                    self.player.play()
                    self.preloadNext()
                }
                self.updateBuffering()
                self.updateNowPlaying()
            } catch is CancellationError {
                guard self.loadGeneration == generation, !Task.isCancelled else { return }
                self.showFailure(nil)
            } catch {
                guard self.loadGeneration == generation, !Task.isCancelled else { return }
                self.showFailure(error)
            }
        }
    }

    private func preloadNext() {
        guard wantsPlayback,
              player.timeControlStatus == .playing,
              let selectedItem,
              preloadedItem == nil,
              let nextIndex = nextTrackIndex(after: currentIndex, automatic: true) else { return }

        let generation = loadGeneration
        let nextTrack = queue[nextIndex]
        preloadTask?.cancel()
        preloadTask = Task { [weak self] in
            guard let self else { return }
            var unclaimedLease: TrackLease?
            defer {
                if let unclaimedLease { self.releaseLease(unclaimedLease) }
            }

            do {
                let resolved = try await self.resolveAudio(for: nextTrack, isPreload: true)
                unclaimedLease = resolved.lease
                guard self.loadGeneration == generation,
                      !Task.isCancelled,
                      self.selectedItem === selectedItem,
                      self.player.currentItem === selectedItem else { return }

                let item = self.makePlayerItem(for: resolved.url)
                guard self.player.canInsert(item, after: selectedItem) else { return }
                let identifier = ObjectIdentifier(item)
                self.retainedLeases[identifier] = resolved.lease
                self.itemMetadata[identifier] = ItemMetadata(
                    isOffline: resolved.isOffline,
                    quality: resolved.quality,
                    sourceName: resolved.sourceName,
                    deliveryMode: resolved.deliveryMode,
                    unblockSource: resolved.unblockSource,
                    pluginID: resolved.pluginID,
                    requestedQuality: resolved.requestedQuality
                )
                unclaimedLease = nil

                self.preloadedItem = item
                self.preloadedTrackIndex = nextIndex
                self.player.insert(item, after: selectedItem)
            } catch {
                // Will resolve fresh when the next track actually starts.
            }
        }
    }

    private func refreshPreloadForQueueChange() {
        preloadTask?.cancel()
        preloadTask = nil
        if let preloadedItem {
            player.remove(preloadedItem)
            releaseItem(preloadedItem)
            self.preloadedItem = nil
            self.preloadedTrackIndex = nil
        }
        if wantsPlayback, player.timeControlStatus == .playing {
            preloadNext()
        }
    }

    private func nextTrackIndex(after index: Int?, automatic: Bool) -> Int? {
        guard let index, !queue.isEmpty else { return nil }
        if automatic && repeatMode == .one {
            return index
        }
        if queue.indices.contains(index + 1) {
            return index + 1
        }
        if repeatMode == .all, !queue.isEmpty {
            return 0
        }
        return nil
    }

    // MARK: - Audio Session

    private var hasExternalAudioOutput: Bool {
        audioSession.currentRoute.outputs.contains {
            $0.portType != .builtInSpeaker && $0.portType != .builtInReceiver
        }
    }

    private func activateAudioSession() async throws {
        let plan = WatchSpeakerPlaybackPolicy.activationPlan(
            mode: speakerPlaybackMode,
            hasExternalOutput: hasExternalAudioOutput,
            supportsNativeSpeaker: WatchHardwareSpeakerSupport.supportsNativeLongFormSpeaker,
            isCharging: WatchHardwareSpeakerSupport.isCharging
        )
        if activeAudioSessionPolicy == plan.primary,
           audioSession.category == .playback,
           audioSession.mode == .default {
            updateSpeakerKeepAlive()
            return
        }
        if activeAudioSessionPolicy != nil {
            speakerKeepAlive.stop()
            try? audioSession.setActive(false)
            activeAudioSessionPolicy = nil
        }

        do {
            try await activatePolicy(plan.primary)
        } catch {
            if plan.fallbackToSpeakerCompat {
                GoCoRunLog.warning(
                    .watch,
                    "系统长音频会话失败，回退至扬声器兼容模式 reason=\(GoCoRunLog.describe(error))"
                )
                try await activatePolicy(.speakerCompat)
            } else {
                throw error
            }
        }
    }

    private func activatePolicy(_ policy: WatchAudioSessionPolicyKind) async throws {
        switch policy {
        case .longFormAudio:
            try audioSession.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try await audioSession.activate()
            activeAudioSessionPolicy = .longFormAudio
            speakerKeepAlive.stop()
        case .speakerCompat:
            try audioSession.setCategory(.playback, mode: .default, policy: .default, options: [])
            try audioSession.setActive(true)
            activeAudioSessionPolicy = .speakerCompat
            updateSpeakerKeepAlive()
            GoCoRunLog.info(
                .watch,
                "启用扬声器兼容模式 machine=\(WatchHardwareSpeakerSupport.machineIdentifier) os=\(WatchHardwareSpeakerSupport.osMajorVersion)"
            )
        }
    }

    private func updateSpeakerKeepAlive() {
        if wantsPlayback && activeAudioSessionPolicy == .speakerCompat && speakerKeepAliveEnabled {
            speakerKeepAlive.startIfNeeded()
        } else {
            speakerKeepAlive.stop()
        }
    }

    private func handleSpeakerPolicySettingChanged() {
        guard wantsPlayback else {
            updateSpeakerKeepAlive()
            return
        }
        let generation = loadGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.activateAudioSession()
                guard self.loadGeneration == generation, self.wantsPlayback else { return }
                self.player.play()
            } catch {
                guard self.loadGeneration == generation, self.wantsPlayback else { return }
                self.showFailure(error)
            }
        }
    }

    func handleAppBecameActive() {
        if wantsPlayback && activeAudioSessionPolicy == .speakerCompat && speakerKeepAliveEnabled {
            speakerKeepAlive.startIfNeeded()
        }
    }

    func reconcileAudioSessionAfterRoutePicker() {
        // WatchAudioOutputRouteMonitor mutates AVAudioSession to .longFormAudio when opening the picker.
        activeAudioSessionPolicy = nil
        guard wantsPlayback else {
            speakerKeepAlive.stop()
            return
        }
        let generation = loadGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.activateAudioSession()
                guard self.loadGeneration == generation, self.wantsPlayback else { return }
                self.player.play()
                self.updateBuffering()
            } catch {
                guard self.loadGeneration == generation, self.wantsPlayback else { return }
                self.showFailure(error)
            }
        }
    }

    func reconcileAudioSessionAfterExternalAudio() {
        // External video playback (e.g. .moviePlayback) mutates AVAudioSession category/mode/policy.
        activeAudioSessionPolicy = nil
        guard wantsPlayback else {
            speakerKeepAlive.stop()
            try? audioSession.setActive(false, options: [.notifyOthersOnDeactivation])
            return
        }
        let generation = loadGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.activateAudioSession()
                guard self.loadGeneration == generation, self.wantsPlayback else { return }
                self.player.play()
                self.updateBuffering()
            } catch {
                guard self.loadGeneration == generation, self.wantsPlayback else { return }
                self.showFailure(error)
            }
        }
    }

    private func deactivateAudioSession() {
        speakerKeepAlive.stop()
        guard let previousPolicy = activeAudioSessionPolicy else { return }
        activeAudioSessionPolicy = nil

        if previousPolicy == .longFormAudio {
            // The asynchronous API requires the watchOS 27 SDK as well as the runtime.
            #if compiler(>=6.4)
            if #available(watchOS 27, *) {
                audioSession.deactivate(options: [.notifyOthersOnDeactivation]) { _, _ in }
                return
            }
            #endif
        }

        try? audioSession.setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func activateAndResume(item: AVPlayerItem) {
        let generation = loadGeneration
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.activateAudioSession()
                guard self.loadGeneration == generation,
                      !Task.isCancelled,
                      self.wantsPlayback,
                      self.selectedItem === item else { return }
                self.player.play()
                self.preloadNext()
                self.updateBuffering()
            } catch {
                guard self.loadGeneration == generation,
                      !Task.isCancelled,
                      self.wantsPlayback else { return }
                self.showFailure(error)
            }
        }
    }

    // MARK: - Player Observers & Lifecycle

    private func watchPlayer() {
        playerObservers = [
            player.observe(\.timeControlStatus, options: .new) { [weak self] _, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.updateBuffering()
                    self.updateNowPlaying()
                    if self.player.timeControlStatus == .playing {
                        self.preloadNext()
                    }
                }
            },
            player.observe(\.currentItem, options: .new) { [weak self] _, change in
                guard let item = change.newValue ?? nil else { return }
                Task { @MainActor in self?.didSwitch(to: item) }
            }
        ]

        tickObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.updateProgress() }
        }

        let center = NotificationCenter.default
        notifications = [
            center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] notification in
                guard let item = notification.object as? AVPlayerItem else { return }
                Task { @MainActor in self?.didFinish(item) }
            },
            center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] notification in
                guard let item = notification.object as? AVPlayerItem else { return }
                let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                Task { @MainActor in self?.handleFailure(for: item, error: error) }
            },
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: audioSession, queue: .main) { [weak self] notification in
                let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
                Task { @MainActor in self?.handleInterruption(type: type, options: options) }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: audioSession, queue: .main) { [weak self] notification in
                guard let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
                switch reason {
                case .oldDeviceUnavailable:
                    Task { @MainActor in
                        self?.speakerKeepAlive.stop()
                        self?.activeAudioSessionPolicy = nil
                        self?.pause()
                    }
                case .newDeviceAvailable:
                    Task { @MainActor in
                        guard let self,
                              self.wantsPlayback,
                              self.activeAudioSessionPolicy == .speakerCompat,
                              self.hasExternalAudioOutput else { return }
                        let generation = self.loadGeneration
                        try? await self.activateAudioSession()
                        guard self.loadGeneration == generation, self.wantsPlayback else { return }
                        self.player.play()
                    }
                default:
                    break
                }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: audioSession, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let index = self.currentIndex else { return }
                    self.speakerKeepAlive.stop()
                    self.activeAudioSessionPolicy = nil
                    self.loadTrack(at: index, position: self.elapsed, retry: false, autoplay: self.wantsPlayback)
                }
            }
        ]
    }

    private func observeStatus(of item: AVPlayerItem) {
        itemObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.selectedItem === item else { return }
                if item.status == .failed {
                    self.handleFailure(for: item, error: item.error)
                } else {
                    self.updateProgress()
                }
            }
        }
    }

    private func didSwitch(to item: AVPlayerItem) {
        guard item === preloadedItem, let nextIndex = preloadedTrackIndex, queue.indices.contains(nextIndex) else { return }
        finishActiveReporting(completed: true)
        if let selectedItem { releaseItem(selectedItem) }

        selectedItem = item
        preloadedItem = nil
        preloadedTrackIndex = nil
        currentIndex = nextIndex

        let track = queue[nextIndex]
        elapsed = 0
        duration = track.duration > 0 ? track.duration : 0
        didRetry = false
        loadGeneration = UUID()

        let meta = itemMetadata[ObjectIdentifier(item)]
        if let meta {
            currentTrackIsOffline = meta.isOffline
            resolvedQuality = meta.quality
            resolvedSourceName = meta.sourceName
        } else {
            currentTrackIsOffline = WatchOfflineManager.shared.isOffline(track)
            resolvedQuality = nil
            resolvedSourceName = nil
        }

        beginReporting(
            for: track,
            resolved: ResolvedPlaybackItem(
                url: URL(fileURLWithPath: "/dev/null"),
                lease: .none,
                isOffline: currentTrackIsOffline,
                quality: resolvedQuality,
                bitrate: nil,
                sourceName: resolvedSourceName,
                deliveryMode: meta?.deliveryMode ?? (track.isGoCoLocal ? "local" : (currentTrackIsOffline ? "offline" : "stream_official")),
                unblockSource: meta?.unblockSource,
                pluginID: meta?.pluginID,
                requestedQuality: meta?.requestedQuality
            )
        )

        observeStatus(of: item)
        onTrackDidChange?(track)
        updateBuffering()
        updateNowPlaying()
        preloadNext()
    }

    private func didFinish(_ item: AVPlayerItem) {
        guard item === selectedItem else { return }
        if preloadedItem != nil { return }
        finishActiveReporting(completed: true)

        if let nextIndex = nextTrackIndex(after: currentIndex, automatic: true), wantsPlayback {
            loadTrack(at: nextIndex, position: 0, retry: false, autoplay: true)
            return
        }

        releaseItem(item)
        selectedItem = nil
        itemObserver = nil
        isFinished = true
        wantsPlayback = false
        deactivateAudioSession()
        elapsed = duration
        updateBuffering()
        updateNowPlaying()
    }

    private func handleFailure(for item: AVPlayerItem, error: Error?) {
        guard item === selectedItem, let index = currentIndex else { return }
        if wantsPlayback, !didRetry {
            let url = (item.asset as? AVURLAsset)?.url
            GoCoRunLog.warning(
                .watch,
                "播放失败，准备重试 trackID=\(currentTrack?.id ?? -1) scheme=\(url?.scheme ?? "-") host=\(url?.host ?? "-") reason=\(error.map(GoCoRunLog.describe) ?? "unknown")"
            )
            loadTrack(at: index, position: elapsed, retry: true, autoplay: true)
        } else {
            showFailure(error)
        }
    }

    private func handleInterruption(type: UInt?, options: UInt?) {
        guard let type, let interruption = AVAudioSession.InterruptionType(rawValue: type) else { return }
        switch interruption {
        case .began:
            let wasPlaying = wantsPlayback
            speakerKeepAlive.stop()
            activeAudioSessionPolicy = nil
            pause()
            resumeAfterInterruption = wasPlaying
        case .ended:
            let shouldResume = resumeAfterInterruption
                && AVAudioSession.InterruptionOptions(rawValue: options ?? 0).contains(.shouldResume)
            resumeAfterInterruption = false
            if shouldResume { resume() }
        @unknown default:
            break
        }
    }

    private func showFailure(_ error: Error?) {
        let wasRequested = wantsPlayback
        let isLocalTrack = playsOfflineOnly || currentTrack?.isGoCoLocal == true
        let shouldWait = wasRequested && !isLocalTrack && freshNetworkState() == .offline
        pause()
        waitingForNetwork = shouldWait
        errorMessage = shouldWait ? "等待网络恢复…" : error?.localizedDescription ?? "音频暂时无法播放"
        let trackID = currentTrack?.id ?? -1
        if shouldWait {
            GoCoRunLog.warning(.watch, "等待网络恢复后播放 trackID=\(trackID) reason=network-offline")
        } else {
            GoCoRunLog.error(
                .watch,
                "播放失败 trackID=\(trackID) reason=\(error.map(GoCoRunLog.describe) ?? "unknown")"
            )
        }
        trackPlaybackError(error, isWaitingForNetwork: shouldWait)
        // The path monitor does not always flip back to `.satisfied` on its
        // own (it can stay on a stale Wi-Fi sample for minutes). A bounded
        // retry keeps Wi-Fi-only playback recoverable without polling.
        if shouldWait {
            refreshNetworkPath()
            scheduleNetworkRetry()
        }
    }

    /// Non-blocking, fresh connectivity sample for a playback attempt.
    /// Falls back to "unknown" until the monitor delivers its first path so a
    /// cold launch never blocks playback on an unpopulated sample.
    private func freshNetworkState() -> WatchNetworkState {
        let fresh = WatchNetworkState(path: network.currentPath)
        if fresh.isReachable, fresh != networkState {
            networkState = fresh
        }
        if fresh.isReachable || !hasReceivedPathSample {
            return fresh.isReachable ? fresh : .other
        }
        return fresh
    }

    private func cancelNetworkRetry() {
        networkRetryTask?.cancel()
        networkRetryTask = nil
    }

    private func resetNetworkRetry() {
        cancelNetworkRetry()
        networkRetryAttempt = 0
    }

    private func scheduleNetworkRetry() {
        guard networkRetryAttempt < Self.maxNetworkRetryAttempts,
              let index = currentIndex else { return }
        networkRetryTask?.cancel()
        let attempt = networkRetryAttempt
        networkRetryTask = Task { [weak self] in
            let delays: [Double] = [2, 5, 10]
            let delay = delays[min(attempt, delays.count - 1)]
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.waitingForNetwork else { return }
            self.networkRetryAttempt += 1
            self.waitingForNetwork = false
            // Resolve the source from scratch instead of replaying a failed
            // AVPlayerItem, so a recovered Wi-Fi path gets a fresh stream URL.
            self.loadTrack(at: index, position: self.elapsed, retry: false, autoplay: true)
        }
    }

    // MARK: - Lease Cleanup (NEVER deletes offline files)

    private func releaseLease(_ lease: TrackLease) {
        switch lease {
        case .qishuiTemp(let url):
            guard WatchQishuiLeasePolicy.isTempLeaseURL(url) else { return }
            try? FileManager.default.removeItem(at: url.standardizedFileURL)
        case .offline(let offlineLease):
            // NEVER unlink offline files; only release the in-memory DB retention lease.
            Task { await WatchOfflineManager.shared.releaseOfflinePlayback(offlineLease) }
        case .none:
            break
        }
    }

    private func releaseItem(_ item: AVPlayerItem) {
        let id = ObjectIdentifier(item)
        itemMetadata.removeValue(forKey: id)
        if let lease = retainedLeases.removeValue(forKey: id) {
            releaseLease(lease)
        }
    }

    private func discardItems() {
        preloadTask?.cancel()
        preloadTask = nil
        pendingSeekPosition = nil
        player.pause()
        selectedItem = nil
        preloadedItem = nil
        preloadedTrackIndex = nil
        itemObserver = nil
        player.removeAllItems()
        let leases = Array(retainedLeases.values)
        retainedLeases.removeAll()
        itemMetadata.removeAll()
        leases.forEach(releaseLease)
    }

    // MARK: - Progress & History Reporting

    private func updateProgress() {
        guard let selectedItem, player.currentItem === selectedItem else { return }
        let length = selectedItem.duration.seconds
        let seconds = player.currentTime().seconds
        if length.isFinite, length > 0, abs(duration - length) > 0.05 {
            duration = length
            updateNowPlaying()
        }
        if seconds.isFinite, seconds >= 0 {
            elapsed = seconds
            let isAdvancing = wantsPlayback && player.timeControlStatus == .playing && player.rate > 0
            localHistoryRecorder.sample(position: seconds, advancing: isAdvancing)
        }
    }

    private func updateBuffering() {
        isBuffering = wantsPlayback && player.timeControlStatus != .playing
    }

    private func beginReporting(for track: Track, resolved: ResolvedPlaybackItem) {
        localHistoryRecorder.begin(track)
        if track.provider == .netease, track.id > 0 {
            activeNeteaseSession = neteaseHistoryReporter.start(
                trackID: track.id,
                sourceID: playSource.sourceID,
                duration: track.duration,
                quality: resolved.quality?.rawValue,
                fee: track.fee,
                bitrate: resolved.bitrate
            )
        } else {
            activeNeteaseSession = nil
        }

        if didRetry, activeTelemetryPlayback?.trackID == track.id {
            return
        }
        let sourcePlatform = track.isGoCoLocal ? "local" : track.provider.rawValue
        let pluginOrigin = Self.telemetryPluginOrigin(forPluginID: resolved.pluginID)
        let active = ActiveTelemetryPlayback(
            trackID: track.id,
            sourcePlatform: sourcePlatform,
            deliveryMode: resolved.deliveryMode,
            unblockSource: resolved.unblockSource,
            pluginID: resolved.pluginID,
            pluginOrigin: pluginOrigin,
            servedQuality: resolved.quality?.rawValue
        )
        activeTelemetryPlayback = active

        var properties: [String: TelemetryValue] = [
            "source_platform": .string(sourcePlatform),
            "delivery_mode": .string(resolved.deliveryMode),
            "plugin_origin": .string(pluginOrigin),
            "watch_route": .string("local"),
            "audio_output": .string(telemetryAudioOutput),
        ]
        if let unblockSource = resolved.unblockSource, !unblockSource.isEmpty {
            properties["unblock_source"] = .string(unblockSource)
        }
        if let pluginID = resolved.pluginID, !pluginID.isEmpty {
            properties["plugin_id"] = .string(pluginID)
        }
        if let requestedQuality = resolved.requestedQuality?.rawValue {
            properties["requested_quality"] = .string(requestedQuality)
        }
        if let servedQuality = resolved.quality?.rawValue {
            properties["served_quality"] = .string(servedQuality)
        }
        TelemetryManager.shared.track(.playbackStart, properties: properties)
    }

    private func finishActiveReporting(completed: Bool) {
        localHistoryRecorder.finish()
        if let session = activeNeteaseSession {
            activeNeteaseSession = nil
            neteaseHistoryReporter.finish(
                session,
                playbackTime: elapsed,
                duration: duration,
                completed: completed
            )
        }
        guard let active = activeTelemetryPlayback else { return }
        activeTelemetryPlayback = nil
        let reportedSeconds = (completed && duration > 0)
            ? duration
            : (elapsed > 0 ? elapsed : duration)
        let durationMs = SafeNumericConversion.milliseconds(fromSeconds: reportedSeconds)
        var properties: [String: TelemetryValue] = [
            "source_platform": .string(active.sourcePlatform),
            "delivery_mode": .string(active.deliveryMode),
            "completed": .bool(completed),
            "duration_bucket": .string(TelemetryBuckets.duration(ms: durationMs)),
        ]
        if let servedQuality = active.servedQuality, !servedQuality.isEmpty {
            properties["served_quality"] = .string(servedQuality)
        }
        TelemetryManager.shared.track(.playbackComplete, properties: properties)
    }

    private func trackPlaybackError(_ error: Error?, isWaitingForNetwork: Bool) {
        let active = activeTelemetryPlayback
        let sourcePlatform = active?.sourcePlatform
            ?? currentTrack.map { $0.isGoCoLocal ? "local" : $0.provider.rawValue }
        let deliveryMode = active?.deliveryMode
            ?? lastAttemptedDeliveryMode
            ?? currentTrack.map { $0.isGoCoLocal ? "local" : (currentTrackIsOffline ? "offline" : "stream_official") }
            ?? "stream_official"
        let unblockSource = active?.unblockSource ?? lastAttemptedUnblockSource
        let pluginID = active?.pluginID ?? lastAttemptedPluginID
        let pluginOrigin = active?.pluginOrigin ?? Self.telemetryPluginOrigin(forPluginID: pluginID)
        let errorCategory = isWaitingForNetwork
            ? "network"
            : Self.classifyWatchPlaybackError(error)
        let isTerminal = !isWaitingForNetwork
        let retryCount = isWaitingForNetwork ? networkRetryAttempt : (didRetry ? 1 : 0)

        var properties: [String: TelemetryValue] = [
            "delivery_mode": .string(deliveryMode),
            "plugin_origin": .string(pluginOrigin),
            "error_category": .string(errorCategory),
            "is_terminal": .bool(isTerminal),
            "retry_count": .int(retryCount),
            "watch_route": .string("local"),
        ]
        if let sourcePlatform, !sourcePlatform.isEmpty {
            properties["source_platform"] = .string(sourcePlatform)
        }
        if let unblockSource, !unblockSource.isEmpty {
            properties["unblock_source"] = .string(unblockSource)
        }
        if let pluginID, !pluginID.isEmpty {
            properties["plugin_id"] = .string(pluginID)
        }
        TelemetryManager.shared.track(.playbackError, properties: properties)

        if isTerminal {
            activeTelemetryPlayback = nil
        }
    }

    private var telemetryAudioOutput: String {
        if hasExternalAudioOutput {
            return "bluetooth_external"
        }
        if activeAudioSessionPolicy == .speakerCompat {
            return "speaker_compat"
        }
        return "speaker_longform"
    }

    private static func telemetryPluginOrigin(forPluginID pluginID: String?) -> String {
        guard let pluginID = pluginID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !pluginID.isEmpty else {
            return "none"
        }
        let isOfficial = WatchCompanionClient.shared.builtInPluginFeed.entries.contains {
            $0.id == pluginID
        }
        return isOfficial ? "official" : "custom"
    }

    private static func classifyWatchPlaybackError(_ error: Error?) -> String {
        if let localError = error as? WatchLocalPlaybackError {
            switch localError {
            case .offlineUnavailable: return "network"
            case .localFileNotOnWatch: return "local_missing"
            case .cellularStreamingDisabled: return "cellular_disabled"
            case .unplayable(let reason):
                if let reason, !reason.isEmpty {
                    let temp = NSError(
                        domain: "WatchLocalPlaybackError",
                        code: 0,
                        userInfo: [NSLocalizedDescriptionKey: reason]
                    )
                    let classified = TelemetryErrorClassifier.classifyPlayback(temp)
                    return classified == "other" ? "no_stream" : classified
                }
                return "no_stream"
            }
        }
        return TelemetryErrorClassifier.classifyPlayback(error)
    }

    // MARK: - MPNowPlayingInfoCenter & MPRemoteCommandCenter

    private func updateNowPlaying() {
        updateRemoteCommands()
        guard managesNowPlayingInfo else {
            nowPlaying.nowPlayingInfo = nil
            nowPlaying.playbackState = .stopped
            return
        }
        guard let track = currentTrack else {
            nowPlaying.nowPlayingInfo = nil
            nowPlaying.playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.name,
            MPMediaItemPropertyArtist: track.artistNames,
            MPMediaItemPropertyAlbumTitle: track.album.name,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: wantsPlayback ? Double(player.rate) : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let currentArtwork { info[MPMediaItemPropertyArtwork] = currentArtwork }
        nowPlaying.nowPlayingInfo = info
        nowPlaying.playbackState = wantsPlayback ? .playing : .paused
    }

    private func updateRemoteCommands() {
        let hasTrack = currentIndex != nil || remoteCommandDelegate != nil
        remoteCommands.playCommand.isEnabled = hasTrack
        remoteCommands.pauseCommand.isEnabled = hasTrack
        remoteCommands.togglePlayPauseCommand.isEnabled = hasTrack
        remoteCommands.previousTrackCommand.isEnabled = hasTrack
        remoteCommands.nextTrackCommand.isEnabled = remoteCommandDelegate != nil ? true : canAdvance
        remoteCommands.changePlaybackPositionCommand.isEnabled = duration > 0 || remoteCommandDelegate != nil
    }

    private func registerRemoteCommands() {
        register(remoteCommands.playCommand) { player in
            if let delegate = player.remoteCommandDelegate { delegate.handleRemotePlay() }
            else { player.resume() }
        }
        register(remoteCommands.pauseCommand) { player in
            if let delegate = player.remoteCommandDelegate { delegate.handleRemotePause() }
            else { player.pause() }
        }
        register(remoteCommands.togglePlayPauseCommand) { player in
            if let delegate = player.remoteCommandDelegate { delegate.handleRemoteTogglePlayPause() }
            else { player.togglePlayback() }
        }
        register(remoteCommands.nextTrackCommand) { player in
            if let delegate = player.remoteCommandDelegate { delegate.handleRemoteNext() }
            else { player.next() }
        }
        register(remoteCommands.previousTrackCommand) { player in
            if let delegate = player.remoteCommandDelegate { delegate.handleRemotePrevious() }
            else { player.previous() }
        }

        let seekCommand = remoteCommands.changePlaybackPositionCommand
        let seekTarget = seekCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in
                guard let self else { return }
                if let delegate = self.remoteCommandDelegate {
                    delegate.handleRemoteSeek(to: position)
                } else {
                    self.seek(to: position)
                }
            }
            return .success
        }
        remoteTargets.append((seekCommand, seekTarget))
    }

    private func register(_ command: MPRemoteCommand, action: @escaping @MainActor (WatchLocalPlayer) -> Void) {
        let target = command.addTarget { [weak self] _ in
            Task { @MainActor in
                if let self { action(self) }
            }
            return .success
        }
        remoteTargets.append((command, target))
    }
}
