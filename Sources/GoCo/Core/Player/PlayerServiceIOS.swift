#if os(iOS)
    import Combine
    import AVFoundation
    import GoCoMusicKit
    import Foundation
    import UIKit

    enum RightPanel {
        case lyrics, queue
    }

    /// Pure gate policy for playback so unit tests can verify local vs
    /// non-local decisions across all remote-config flag combinations.
    enum SponsorPlaybackGate {
        static func decision(
            isLocal: Bool,
            isDownloadedOrOffline: Bool,
            canUsePlugins: Bool,
            canPlayDownloadedPluginTracks: Bool
        ) -> SponsorGateReason? {
            if isLocal { return nil }
            if isDownloadedOrOffline {
                return canPlayDownloadedPluginTracks ? nil : .downloadedTrack
            }
            return canUsePlugins ? nil : .plugins
        }

        static func blockedMessage(for reason: SponsorGateReason) -> String {
            switch reason {
            case .downloadedTrack:
                return String(localized: "赞助权益已到期或未解锁，暂无法播放已下载的在线曲目，本地导入音乐仍可免费播放")
            default:
                return String(localized: "赞助权益已到期或未解锁，暂无法使用插件与在线播放，本地导入音乐仍可免费播放")
            }
        }
    }

    /// The playback engine: queue, shuffle/repeat, personal FM, URL resolution,
    /// lyrics and playback history, backed by the iOS streaming deck.
    /// High-frequency playback position, isolated so per-tick updates only
    /// re-render the scrubbers/lyrics that observe it — not every view holding
    /// the PlayerService.
    @MainActor
    final class PlaybackClock: ObservableObject {
        @Published var progress: TimeInterval = 0
    }

    @MainActor
    final class PlayerService: ObservableObject {
        static let shared = PlayerService()

        // MARK: - Observable state

        @Published private(set) var queue: [Track] = []
        @Published private(set) var shuffledQueue: [Track] = []
        @Published private(set) var playNextList: [Track] = []
        @Published private(set) var currentIndex = -1
        @Published private(set) var currentTrack: Track? {
            didSet {
                // A retry can start a new attempt with the same track ID.
                if playbackStoppedByFailure { playbackStoppedByFailure = false }
                guard currentTrack?.id != oldValue?.id else { return }
                lyricsTimingSteps =
                    currentTrack.map {
                        UserDefaults.standard.integer(forKey: "lyrics.timing.\($0.id)")
                    } ?? 0
            }
        }
        /// Positive values display lyrics earlier; integer tenths avoid rounding drift.
        @Published private(set) var lyricsTimingSteps = 0 {
            didSet {
                updateLyricsCursor(at: livePlaybackTime)
                lyricsCursor.seekRevision &+= 1
            }
        }
        var lyricsTimeOffset: TimeInterval { Double(lyricsTimingSteps) / 10 }

        func adjustLyricsTiming(by steps: Int) {
            setLyricsTiming(steps: lyricsTimingSteps + steps)
        }

        func setLyricsTiming(steps: Int) {
            guard let track = currentTrack else { return }
            lyricsTimingSteps = steps
            scheduleLyricsResync()
            let key = "lyrics.timing.\(track.id)"
            if steps == 0 {
                UserDefaults.standard.removeObject(forKey: key)
            } else {
                UserDefaults.standard.set(steps, forKey: key)
            }
        }
        private var playbackAccountID: Int?
        @Published private(set) var source: PlaySource = .none
        private let qishuiContinuation = QishuiQueueContinuation()
        private var qishuiFeedDrained = false
        @Published private var isLoadingQishuiFeed = false
        @Published private(set) var pendingQishuiScene: QishuiListeningScene?
        @Published private var fmLoadID: UUID?

        var showsPlaybackLoading: Bool {
            isLoadingQishuiFeed || fmLoadID != nil
                || (isPlaying && (trackResolution?.generation == resolveGeneration || isBuffering))
        }
        @Published private var trackResolution: (generation: Int, task: Task<Void, Never>)?
        private var qishuiPrefetch:
            (trackID: String, quality: AudioQuality, task: Task<Void, Never>)?
        @Published private(set) var isPlaying = false {
            didSet {
                updateLyricsCursor(at: livePlaybackTime)
                samplePlaybackReporting()
                updateTelemetryPlayTimer(isPlaying: isPlaying)
                updateClockSampling()
            }
        }
        @Published private(set) var isBuffering = false {
            didSet {
                updateLyricsCursor(at: livePlaybackTime)
                samplePlaybackReporting()
            }
        }
        @Published private(set) var hasLoadedPlaybackItem = false
        @Published private(set) var playbackStoppedByFailure = false
        @Published private(set) var duration: TimeInterval = 0
        typealias AudioQualityBadgeState = PlaybackState.AudioQualityBadge
        /// Keep the last resolved badge while the next stream is being resolved.
        @Published private(set) var audioQualityBadgeState: AudioQualityBadgeState?
        @Published private(set) var servedQishuiQualityOption: AudioQualityOption?
        @Published private(set) var servedQuality: String? {
            didSet {
                // A third-party stream keeps its "external source" badge; the
                // badge reads the served tier alongside it.
                if let servedQuality, !servedQuality.isEmpty, unblockSource == nil {
                    audioQualityBadgeState = .quality(servedQuality)
                }
            }
        }
        @Published private(set) var isSwitchingAudioQuality = false
        private var isReplacingQualityStream = false
        /// The quality title of the third-party stream, with its bitrate.
        @Published private(set) var externalQualityTitle: String?
        /// Bits per second the third-party source reported, kept with its cached copy.
        private var externalBitrate: Int?
        @Published private(set) var unblockSource: String? {
            didSet {
                if unblockSource == nil {
                    externalQualityTitle = nil
                    externalBitrate = nil
                }
                if unblockSource != nil {
                    audioQualityBadgeState = .externalSource
                } else if oldValue != nil, let servedQuality, !servedQuality.isEmpty {
                    audioQualityBadgeState = .quality(servedQuality)
                }
            }
        }
        @Published private(set) var isTrial = false
        let clock = PlaybackClock()
        let lyricsCursor = LyricsCursor()
        let sleepTimer = SleepTimer()
        /// Passthrough to the clock so existing `progress` reads/writes keep working.
        var progress: TimeInterval {
            get { clock.progress }
            set { clock.progress = newValue }
        }
        @Published var repeatMode: RepeatMode = .off {
            didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: "player.repeat") }
        }

        @Published private(set) var shuffleEnabled = false
        @Published var volume: Float = 1 {
            didSet {
                engine.volume = volume
                UserDefaults.standard.set(volume, forKey: "player.volume")
            }
        }

        @Published private(set) var isFMMode = false
        /// The QQ listening mode FM is playing; nil is the regular FM feed.
        @Published private(set) var qqFMSceneID: String?
        @Published private(set) var fmUpcoming: [Track] = []
        /// Where playback was most recently started from, newest first —
        /// surfaced as "Recently Played" in the Dock menu.
        @Published private(set) var recentContexts: [PlayContext] = []
        @Published private(set) var lyrics: ParsedLyrics? {
            didSet {
                lyricsRevision &+= 1
                lyricsHaveWordTiming =
                    lyrics?.lines.contains(where: { $0.words?.isEmpty == false }) == true
                updateLyricsCursor(at: livePlaybackTime)
            }
        }
        /// Lets the lyric clock, sampled many times a second, skip comparing the whole lyrics.
        private var lyricsRevision: UInt = 0
        private var lyricsHaveWordTiming = false
        private var lyricsSettingsObservation: AnyCancellable?
        @Published private(set) var lyricsLoadFailed = false
        @Published private(set) var lyricsSource: LyricsSource = .automatic
        @Published private(set) var resolvedLyricsSource: LyricsSource?
        @Published private(set) var lyricsSourceLoading = false
        private var lyricsRequestID = UUID()
        @Published var activePanel: RightPanel?
        @Published var showNowPlaying = false

        /// The list the player is walking through (shuffled or ordered).
        var activeQueue: [Track] { shuffleEnabled ? shuffledQueue : queue }

        var upcomingTracks: [Track] {
            guard !activeQueue.isEmpty, currentIndex >= 0 else { return playNextList }
            let rest = activeQueue.suffix(from: min(currentIndex + 1, activeQueue.count))
            return playNextList + Array(rest.prefix(200))
        }

        var hasCurrentTrack: Bool { currentTrack != nil }

        // MARK: - Engine

        private let engine = AudioPlaybackDeck()
        private var lastPlaybackCheckpoint = ContinuousClock.now

        /// Live playback position straight from the player, for smooth per-frame
        /// karaoke highlighting (the published `progress` is intentionally coarse).
        var livePlaybackTime: TimeInterval {
            if let pendingSeek, engine.itemID == pendingSeek.itemID { return pendingSeek.target }
            return engine.currentPlaybackTime ?? progress
        }
        private var pendingSeek: (target: TimeInterval, itemID: UUID)?
        private var seekCompletion: (@MainActor () -> Void)?
        private var clockSampling: Task<Void, Never>?
        private var lyricsResync: Task<Void, Never>?
        private var streamCache: StreamingAudioCacheWriter?
        private var audioCacheLease: UUID?
        private var engineInstallationID = UUID()
        private var resolveGeneration = 0
        private var lyricsLoad:
            (trackID: Int, generation: Int, requestID: UUID, task: Task<Void, Never>)?
        private var consecutiveFailures = 0
        private var attemptedUnblockSources: Set<AudioSourceID> = []
        /// Keep per-source failures for diagnostics without interrupting playback.
        private var playbackFailure: PlaybackFailure?
        /// The unblock loop owns failures of the stream it is opening.
        private var openingUnblockGeneration: Int?
        @Published private(set) var currentUnblockSourceID: AudioSourceID?
        /// The custom source the user picked for the current song, if any.
        @Published private(set) var pinnedSource: PinnedPlaybackSource?
        /// The resolve generation that already spent its one reload after a
        /// failed item, so a reload that fails too gives up instead of looping.
        private var itemRetryGeneration: Int?
        private var itemRetryTask: Task<Void, Never>?
        /// Set when a failure skips to the next song, so that skip keeps counting
        /// toward the stop after five in a row instead of resetting it.
        private var advancingAfterFailure = false
        private var scrobbled = false
        private var telemetryTrackStarted = false
        private var telemetryTrackCompleted = false
        private var telemetryPlayAccumulated: TimeInterval = 0
        private var telemetryPlaySegmentStart: Date?
        private var telemetryAutoUpgraded = false
        private var telemetryDeliveryMode = "stream_official"
        private var telemetryRetryCount = 0
        private var telemetryLastError: Error?
        private var reportingBitrate: Int?
        private let historyReporter = PlaybackHistoryReporter()
        private let kugouReporter = KugouPlaybackReporter()
        private let cloudHistoryReporter = CloudHistoryReporter()
        private let localHistory = LocalHistoryRecorder()
        private var historySession: PlaybackHistoryReporter.Session?

        // MARK: - Offline playback (downloads)

        /// The song that could not play because it is not on this device.
        @Published var offlineIssue: OfflinePlaybackIssue?
        /// Held while the player item reads a downloaded file, so the download
        /// cannot be deleted from under it.
        private var offlinePlaybackLease: OfflinePlaybackLease?
        /// Whether the current song plays from its downloaded copy.
        var playsDownloadedCopy: Bool { offlinePlaybackLease != nil }
        private var offlineScan: Task<Void, Never>?
        private var offlineScanID = UUID()
        private var networkState = DownloadNetworkState.unknown
        private var networkObservation: AnyCancellable?
        /// Set by an automatic advance and consumed by `startPlaying`: a song that
        /// turns out to be missing offline is skipped rather than reported.
        private var pendingAutoAdvance = false
        private var currentWasAdvanced = false

        // MARK: - Queue prefetch (song cache)

        /// Fills the cache with the next few songs while the network is free.
        private let queuePrefetcher = QueuePrefetcher()
        private var prefetchObservations: Set<AnyCancellable> = []
        private var prefetchUpdateScheduled = false

        private enum ResolvedURLLoadResult {
            case loaded
            /// The stream was still wanted but could not be opened.
            case failed
            case superseded
        }

        private init() {
            sleepTimer.onDeadlineReached = { [weak self] in
                self?.pause()
            }
            // The iPad uses the system volume control; avoid a second persisted
            // gain underneath it. Other layouts retain their in-app volume control.
            volume =
                UIDevice.current.userInterfaceIdiom == .pad
                ? 1 : (UserDefaults.standard.object(forKey: "player.volume") as? Float ?? 0.8)
            engine.volume = volume
            repeatMode =
                UserDefaults.standard.string(forKey: "player.repeat")
                .flatMap(RepeatMode.init) ?? .off

            #if os(iOS)
                if UIApplication.shared.applicationState != .background {
                    try? setSessionCategory(mixing: sessionMixesWithOthers)
                }
                // @Published delivers before the setting is stored; apply afterwards.
                mixSettingObservation = SettingsManager.shared.$mixWithOtherApps
                    .removeDuplicates().dropFirst().sink { [weak self] _ in
                        Task { @MainActor in self?.applyMixSetting() }
                    }

                // Resume after interruptions (phone calls, WeChat voice messages, …).
                NotificationCenter.default.addObserver(
                    forName: AVAudioSession.interruptionNotification,
                    object: AVAudioSession.sharedInstance(), queue: .main
                ) { [weak self] note in
                    runOnMainActorCompat {
                        self?.handleAudioInterruption(note)
                    }
                }
                // Pause when the output route disappears (headphones unplugged).
                NotificationCenter.default.addObserver(
                    forName: UIApplication.willTerminateNotification, object: nil, queue: .main
                ) { [weak self] _ in
                    runOnMainActorCompat {
                        guard let self else { return }
                        self.kugouReporter.finish(
                            position: self.engine.currentPlaybackTime ?? self.progress,
                            completed: false)
                    }
                }
                NotificationCenter.default.addObserver(
                    forName: AVAudioSession.routeChangeNotification,
                    object: AVAudioSession.sharedInstance(), queue: .main
                ) { [weak self] note in
                    runOnMainActorCompat {
                        guard let self,
                            let reasonValue = note.userInfo?[AVAudioSessionRouteChangeReasonKey]
                                as? UInt,
                            let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue)
                        else { return }
                        self.handleAudioRouteChange(reason)
                    }
                }
                // A media-services reset destroys every audio object this process owns;
                // Apple's documented recovery is to build new ones. Without this, the
                // deck's engine is silently dead until the app is relaunched.
                NotificationCenter.default.addObserver(
                    forName: AVAudioSession.mediaServicesWereLostNotification,
                    object: nil, queue: .main
                ) { [weak self] _ in
                    runOnMainActorCompat {
                        self?.handleMediaServicesLost()
                    }
                }
                NotificationCenter.default.addObserver(
                    forName: AVAudioSession.mediaServicesWereResetNotification,
                    object: nil, queue: .main
                ) { [weak self] _ in
                    runOnMainActorCompat {
                        self?.handleMediaServicesReset()
                    }
                }
            #endif

            updateClockSampling()

            lyricsSettingsObservation = SettingsManager.shared.$verbatimLyrics
                .removeDuplicates().dropFirst().sink { [weak self] enabled in
                    guard let self else { return }
                    // This switch changes presentation and lead time, not
                    // the authored source timeline. @Published delivers before
                    // the setting is stored, so use its incoming value explicitly.
                    self.updateLyricsCursor(at: self.livePlaybackTime, wordByWord: enabled)
                    self.lyricsCursor.seekRevision &+= 1
                }

            NowPlayingManager.shared.attach(to: self)
            AutoSourcePreference.shared.attach(to: self)
            networkObservation = DownloadManager.shared.$network.removeDuplicates().sink {
                [weak self] network in
                self?.networkState = network
            }
            observePrefetchInputs()
            // The cache keeps its default limit until something writes to it, and
            // trims to that on every release; a cache-only session must not lose
            // songs on the way.
            if SettingsManager.shared.enableAudioCache {
                Task {
                    try? await AudioCache.shared.enforce(
                        maximumSizeMB: await SettingsManager.shared.effectiveAudioCacheSizeMB())
                }
            }
            restoreState()
            // Restoring a paused session does not call startPlaying. Its lyrics
            // still need to load before the player is opened for the first time.
            Task { await loadCurrentLyricsIfNeeded() }
        }

        /// Set while the user drags the seek bar so the time observer doesn't fight the thumb.
        var isScrubbing = false

        #if os(iOS)
            private var wasPlayingBeforeInterruption = false
            private var sessionMixesWithOthers = SettingsManager.shared.mixWithOtherApps
            private var mixSettingObservation: AnyCancellable?
            /// Whether playback should survive a media-services reset, recorded while
            /// the audio system is down. Cleared by any deliberate pause or new track.
            private var wasPlayingBeforeMediaReset = false
            /// Throttles audio rebuilds: activating the session can itself post a
            /// route change, and one system event must not start a recovery loop.
            private var lastAudioRecoveryAt: ContinuousClock.Instant?

            /// The long-form policy and `mixWithOthers` cannot be combined.
            private func setSessionCategory(mixing: Bool) throws {
                try AVAudioSession.sharedInstance().setCategory(
                    .playback, mode: .default,
                    policy: mixing ? .default : .longFormAudio,
                    options: mixing ? .mixWithOthers : [])
            }

            /// The one place the session is configured and activated. After an
            /// interruption, a route change or a media-services reset the session is
            /// inactive and its category reset, so every recovery path goes through
            /// here instead of duplicating the call.
            private func activateSession() {
                do {
                    try setSessionCategory(mixing: sessionMixesWithOthers)
                    try AVAudioSession.sharedInstance().setActive(true)
                } catch {
                    print("Failed to activate audio session: \(error)")
                    GoCoRunLog.error(
                        .playback, "配置音频会话失败 reason=\(GoCoRunLog.describe(error))")
                }
            }

            private func applyMixSetting() {
                let mixing = SettingsManager.shared.mixWithOtherApps
                guard mixing != sessionMixesWithOthers else { return }
                // Changing the policy can reroute the output: stop the hardware first
                // and let the resume reactivate the session and restart the engine.
                let resumes = engine.state == .playing
                if resumes { engine.pause() }
                do {
                    try setSessionCategory(mixing: mixing)
                    sessionMixesWithOthers = mixing
                } catch {
                    // Keep the previous behavior, and the switch in step with it.
                    SettingsManager.shared.mixWithOtherApps = sessionMixesWithOthers
                    ToastCenter.shared.show("无法切换播放方式，请稍后重试")
                }
                guard resumes else { return }
                activateSession()
                engine.play()
                isPlaying = engine.state == .playing || engine.state == .loading
                NowPlayingManager.shared.updateElapsed(progress, rate: isPlaying ? 1 : 0)
            }

            private func handleAudioInterruption(_ note: Notification) {
                guard let typeValue = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                    let type = AVAudioSession.InterruptionType(rawValue: typeValue)
                else { return }
                switch type {
                case .began:
                    wasPlayingBeforeInterruption = isPlaying
                    if isPlaying {
                        // Freeze decoding too, so resume can restart the hardware after
                        // the system releases our audio session.
                        engine.pause()
                        isPlaying = false
                        NowPlayingManager.shared.updateElapsed(progress, rate: 0)
                        persistState()
                    }
                case .ended:
                    let optionsValue =
                        note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                    let shouldResume =
                        wasPlayingBeforeInterruption && options.contains(.shouldResume)
                    wasPlayingBeforeInterruption = false
                    guard shouldResume else { return }
                    // `engine.play()` alone cannot reopen hardware the system stopped;
                    // this reactivates the session and restarts the engine first.
                    recoverPlayback(after: "interruption.ended", resuming: true)
                @unknown default:
                    break
                }
            }

            /// `.oldDeviceUnavailable` is the only route change with an obvious answer.
            /// Every other one can stop the audio hardware underneath a player that
            /// still believes it is playing, which is what used to freeze playback.
            private func handleAudioRouteChange(_ reason: AVAudioSession.RouteChangeReason) {
                switch reason {
                case .oldDeviceUnavailable:
                    // Pausing is what iOS expects when the output is unplugged.
                    if isPlaying { pause() }
                default:
                    // Do not cut the audio on a harmless route change: wait to see
                    // whether the clock actually stopped before rebuilding.
                    verifyPlaybackResumes(after: "routeChange(\(reason.rawValue))")
                }
            }

            /// The deck only leaves a seek when the player reports `.playing`, so a
            /// player the system stopped looks exactly like a slow buffer. Confirm the
            /// clock really stopped before treating a system event as a stall.
            private func verifyPlaybackResumes(after event: String) {
                // Only a deck that still believes it is playing can be silently dead;
                // one that is loading is buffering on purpose, and a seek is covered by
                // the deck's own bound.
                guard isPlaying, engine.state == .playing, engine.hasCurrentItem,
                    !engine.isSeekInFlight,
                    let trackID = currentTrack?.id,
                    let itemID = engine.itemID,
                    let before = engine.currentPlaybackTime
                else { return }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(700))
                    guard let self, self.isPlaying,
                        self.currentTrack?.id == trackID, self.engine.itemID == itemID
                    else { return }
                    // A seek in flight is the deck's business: its own timeout covers
                    // a player that never settles, and reloading here would throw away
                    // a seek the user just made.
                    guard !self.engine.isSeekInFlight,
                        self.engine.state == .playing,
                        let after = self.engine.currentPlaybackTime
                    else { return }
                    // A clock that moved means the player survived the event; leave it
                    // alone. A clock that did not move is a player the system stopped.
                    guard abs(after - before) < 0.05 else { return }
                    self.recoverPlayback(after: event)
                }
            }

            /// Rebuilds audio the system took away. The deck is tried first because it
            /// keeps the item and its position; a player that cannot be reused (one
            /// invalidated by a media-services reset) is replaced by a fresh resolve.
            /// - Parameter resuming: whether sound should continue. Defaults to the
            ///   current `isPlaying`; an interruption passes what it remembered.
            private func recoverPlayback(
                after event: String, resuming: Bool? = nil, attempt: Int = 0
            ) {
                let shouldPlay = resuming ?? isPlaying
                guard shouldPlay, let track = currentTrack, engine.hasCurrentItem else { return }
                // A seek the user just made owns the deck and its mute. It settles on
                // its own, so come back after it has rather than racing it — but only
                // for as long as its own bound could still be running.
                if engine.isSeekInFlight {
                    guard attempt < 15 else { return }
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(900))
                        guard !Task.isCancelled else { return }
                        self?.recoverPlayback(
                            after: event, resuming: shouldPlay, attempt: attempt + 1)
                    }
                    return
                }
                if let lastAudioRecoveryAt, lastAudioRecoveryAt.duration(to: .now) < .seconds(2) {
                    return
                }
                lastAudioRecoveryAt = .now
                let position = engine.currentPlaybackTime ?? progress
                activateSession()
                if engine.restartRendering() {
                    zzTrace("audio recovery event=\(event) mode=restart t=\(position)")
                    isPlaying = true
                    isBuffering = engine.state == .loading
                    NowPlayingManager.shared.updateElapsed(position, rate: 1)
                    scheduleLyricsResync()
                    return
                }
                zzTrace("audio recovery event=\(event) mode=reload t=\(position)")
                startPlaying(track, resumeAt: position, followsPlatformOrder: false)
            }

            /// A reset is imminent: every audio object is already invalid, so there is
            /// nothing to drive. Record what the user wanted and stop the UI from
            /// projecting a clock that can no longer advance.
            private func handleMediaServicesLost() {
                guard isPlaying || engine.hasCurrentItem else { return }
                wasPlayingBeforeMediaReset = isPlaying
                lastAudioRecoveryAt = .now
                guard isPlaying else { return }
                isPlaying = false
                isBuffering = false
                NowPlayingManager.shared.updateElapsed(progress, rate: 0)
                persistState()
            }

            /// Apple's documented recovery: after a reset every audio object must be
            /// recreated. The deck's player cannot be reused, so playback continues
            /// from the last position on a freshly built one.
            private func handleMediaServicesReset() {
                let resumes = wasPlayingBeforeMediaReset || isPlaying
                wasPlayingBeforeMediaReset = false
                let track = currentTrack
                let position = engine.currentPlaybackTime ?? progress
                if resumes {
                    activateSession()
                }
                zzTrace("audio services reset resumes=\(resumes) t=\(position)")
                if resumes, let track {
                    // The player was invalidated with the reset, so it cannot be
                    // restarted: rebuild it and continue from where the user was.
                    // `startPlaying` clears the old engine and its callbacks first.
                    startPlaying(track, resumeAt: position, followsPlatformOrder: false)
                    isBuffering = true
                } else {
                    clearEngine()
                    releaseCurrentPlaybackResources()
                    isPlaying = false
                    isBuffering = false
                    progress = position
                    AudioSpectrum.shared.reset()
                    NowPlayingManager.shared.updateElapsed(position, rate: 0)
                    persistState()
                }
            }
        #endif

        // MARK: - Entry points

        /// - Parameter context: the place these tracks came from. Supplying it
        ///   lists that place in the Dock menu's recently played section; callers
        ///   playing an ad-hoc selection (search results, a single track) omit it.
        func play(
            tracks: [Track], source: PlaySource, startAt track: Track? = nil,
            context: PlayContext? = nil
        ) {
            guard !tracks.isEmpty else { return }
            tracks.forEach { PlatformMusicAPI.shared.restore($0) }
            if let context { recordRecent(context) }
            isFMMode = false
            queue = tracks
            self.source = source
            playNextList.removeAll()
            let startTrack = track ?? tracks[0]
            if shuffleEnabled {
                reshuffle(keeping: startTrack)
                currentIndex = 0
            } else {
                currentIndex = tracks.firstIndex(where: { $0.id == startTrack.id }) ?? 0
            }
            startPlaying(activeQueue[currentIndex])
            qishuiContinuation.reset()
        }

        func playQishuiScene(_ scene: QishuiListeningScene, provider: MusicProvider = .qishui) {
            guard pendingQishuiScene != scene else { return }
            guard SponsorEntitlementManager.shared.canUsePlugins else {
                pause()
                ToastCenter.shared.show(SponsorPlaybackGate.blockedMessage(for: .plugins))
                SponsorEntitlementManager.shared.requestGateUI(.plugins)
                return
            }
            pause()
            let outgoing = currentTrack
            let played = QishuiPlayedMedia(track: outgoing, position: progress)
            var state = QishuiMusicAPI.shared.feedState(.scene(scene))
            state.provider = provider
            pendingQishuiScene = scene
            isLoadingQishuiFeed = true
            qishuiContinuation.load(
                state, excluding: [outgoing].compactMap { $0 },
                played: [played].compactMap { $0 }
            ) { [weak self] result in
                guard let self else { return }
                self.pendingQishuiScene = nil
                self.isLoadingQishuiFeed = false
                switch result {
                case .success(let batch):
                    guard !batch.tracks.isEmpty else {
                        ToastCenter.shared.show(String(localized: "此场景无推荐歌曲"))
                        return
                    }
                    self.play(
                        tracks: batch.tracks, source: .qishuiFeed(batch.state, playlistID: nil))
                case .failure(let error):
                    ToastCenter.shared.show(error.localizedDescription)
                }
            }
        }

        private func cancelQishuiFeedLoad() {
            qishuiContinuation.cancel()
            pendingQishuiScene = nil
            isLoadingQishuiFeed = false
        }

        /// Songs play from the highest-ranked platform in account management that
        /// has them. Continuous recommendations, offline playback and downloaded
        /// songs keep their own platform.
        private func prefersRankedPlatform(for track: Track) -> Bool {
            !track.isGoCoLocal && !isFMMode && source.qishuiFeed == nil && networkState.connected
                && SponsorEntitlementManager.shared.canUsePlugins
                && !DownloadManager.shared.isDownloaded(trackID: track.id)
        }

        /// Plays the ranked platform's version in place of the song, before any of it was heard.
        private func adoptRankedVersion(_ version: Track, replacing track: Track) {
            func replace(_ queued: Track) -> Track { queued.id == track.id ? version : queued }
            queue = queue.map(replace)
            shuffledQueue = shuffledQueue.map(replace)
            // Still the same step through the queue: keep how it was reached.
            let failures = consecutiveFailures
            pendingAutoAdvance = currentWasAdvanced
            startPlaying(version, followsPlatformOrder: false)
            consecutiveFailures = failures
        }

        /// Swaps the current song for its version on another platform: same place in
        /// the queue, same position in the song.
        func continueCurrent(as track: Track) {
            guard let current = currentTrack, current.id != track.id else { return }
            // Every order of the queue must keep listing the same songs.
            func replace(_ queued: Track) -> Track { queued.id == current.id ? track : queued }
            let position = track.duration > 0 ? min(progress, max(0, track.duration - 1)) : progress
            queue = queue.map(replace)
            shuffledQueue = shuffledQueue.map(replace)
            startPlaying(track, resumeAt: position, followsPlatformOrder: false)
        }

        func playTrack(_ track: Track) {
            if let idx = activeQueue.firstIndex(where: { $0.id == track.id }) {
                currentIndex = idx
                startPlaying(track)
            } else {
                play(tracks: [track], source: .none)
            }
        }

        /// Insert a track right after the current one.
        func addToPlayNext(_ track: Track, playNow: Bool = false) {
            playNextList.append(track)
            if playNow || currentTrack == nil {
                advanceToNext(userInitiated: true)
            } else {
                ToastCenter.shared.show(String(localized: "已添加到待播清单顶部"))
            }
        }

        func togglePlayPause() {
            if isLoadingQishuiFeed || fmLoadID != nil {
                pause()
                return
            }
            guard let track = currentTrack else { return }
            if !isPlaying, qishuiFeedDrained, source.qishuiFeed?.hasMore == true {
                advanceToNext(userInitiated: true)
                return
            }
            if isPlaying {
                pause()
                return
            } else if !engine.hasCurrentItem {
                #if os(iOS)
                    activateSession()
                #endif
                zzTrace("toggle restart resumeAt=\(progress)")
                // Restored session: re-resolve the source.
                startPlaying(track, resumeAt: progress, followsPlatformOrder: false)
                return
            } else {
                #if os(iOS)
                    activateSession()
                #endif
                engine.play()
                zzTrace(
                    "toggle engine.play state=\(engine.state) t=\(String(describing: engine.currentPlaybackTime)) progress=\(progress)"
                )
                isPlaying = engine.state == .playing || engine.state == .loading
                if isPlaying {
                    scrobbleStartIfNeeded()
                    emitTelemetryPlaybackStartIfNeeded()
                }
            }
            NowPlayingManager.shared.updateElapsed(progress, rate: isPlaying ? 1 : 0)
        }

        func pause() {
            fmLoadID = nil
            cancelQishuiFeedLoad()
            #if os(iOS)
                // A pause while the audio system is down is the user's answer for the
                // reset that follows; do not let the pending reset override it.
                wasPlayingBeforeMediaReset = false
                wasPlayingBeforeInterruption = false
            #endif
            itemRetryTask?.cancel()
            itemRetryTask = nil
            if let resolution = trackResolution, resolution.generation == resolveGeneration {
                resolveGeneration += 1
                resolution.task.cancel()
                trackResolution = nil
                clearEngine()
                releaseCurrentPlaybackResources()
            }
            engine.pause()
            isPlaying = false
            AudioSpectrum.shared.reset()
            NowPlayingManager.shared.updateElapsed(progress, rate: 0)
            persistState()
        }

        /// Whether a skip was accepted, including an asynchronous queue refill.
        @discardableResult
        func next() -> Bool {
            advanceToNext(userInitiated: true)
        }

        @discardableResult
        func previous() -> Bool {
            guard
                let idx = PlaybackAdvancePlan.previousIndex(
                    queueCount: activeQueue.count, currentIndex: currentIndex,
                    isFM: isFMMode, repeatMode: repeatMode)
            else { return false }
            currentIndex = idx
            startPlaying(activeQueue[idx])
            return true
        }

        /// Recomputes the current lyric line, publishing only on a change.
        /// Uses the same media-time basis as karaoke word highlighting.
        private func updateLyricsCursor(at seconds: TimeInterval, wordByWord: Bool? = nil) {
            let wordTimed =
                (wordByWord ?? SettingsManager.shared.verbatimLyrics) && lyricsHaveWordTiming
            // Line lyrics lead by 0.2s. Authored word timing uses its original timestamps.
            lyricsCursor.synchronize(
                lyrics: lyrics, revision: lyricsRevision, at: seconds,
                playing: isPlaying && !isBuffering && pendingSeek == nil,
                rate: Double(engine.rate), duration: duration, advanceTime: wordTimed ? 0 : 0.2,
                timeOffset: lyricsTimeOffset)
        }

        /// After a user adjustment (progress, lyrics timing/source, audio quality),
        /// wait until the engine is actually rendering again, then re-anchor the
        /// lyrics to its media time. A few follow-up checks catch a stream that
        /// settles late; they only redraw when the lyric clock has drifted.
        private func scheduleLyricsResync() {
            lyricsResync?.cancel()
            lyricsResync = Task { @MainActor [weak self] in
                let deadline = ContinuousClock.now + .seconds(20)
                while ContinuousClock.now < deadline {
                    guard !Task.isCancelled, let self else { return }
                    if self.pendingSeek == nil, !self.isBuffering, !self.isScrubbing,
                        self.engine.currentPlaybackTime != nil
                    {
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                for (index, delay) in [0, 400, 1200, 3000].enumerated() {
                    if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                    guard !Task.isCancelled, let self else { return }
                    self.resyncLyricsToPlayback(force: index == 0)
                }
            }
        }

        private func resyncLyricsToPlayback(force: Bool) {
            guard !isScrubbing, pendingSeek == nil, !isBuffering,
                let seconds = engine.currentPlaybackTime, seconds.isFinite
            else { return }
            let drift = abs(lyricsCursor.playbackTime - lyricsTimeOffset - seconds)
            progress = seconds
            updateLyricsCursor(at: seconds)
            if force || drift > 0.12 {
                zzTrace("lyricsResync t=\(seconds) drift=\(drift) force=\(force)")
                lyricsCursor.seekRevision &+= 1
                NowPlayingManager.shared.updateElapsed(seconds, rate: Double(engine.rate))
            }
        }

        func seek(to seconds: TimeInterval, completion: (@MainActor () -> Void)? = nil) {
            guard seconds.isFinite else { return }
            scheduleLyricsResync()
            cancelQishuiFeedLoad()
            qishuiFeedDrained = false
            cloudHistoryReporter.discontinuity()
            localHistory.discontinuity()
            kugouReporter.willSeek(position: engine.currentPlaybackTime ?? progress)
            let target = min(max(0, seconds), duration > 0 ? duration : max(0, seconds))
            zzTrace(
                "seek target=\(target) item=\(engine.itemID != nil) state=\(engine.state) progress=\(progress)"
            )
            progress = target
            guard let itemID = engine.itemID else {
                updateLyricsCursor(at: target)
                lyricsCursor.seekRevision &+= 1
                persistState()
                completion?()
                return
            }
            seekCompletion?()
            pendingSeek = (target, itemID)
            seekCompletion = completion
            engine.seek(to: target)
            updateLyricsCursor(at: target)
            lyricsCursor.seekRevision &+= 1
            NowPlayingManager.shared.updateElapsed(target, rate: 0)
            persistState()
        }

        /// Resolve first while the old stream keeps playing. Only swap after a
        /// usable URL arrives; the queue, lyrics and current play/pause state stay put.
        func switchAudioQuality(to quality: AudioQuality?, alwaysHighest: Bool) async {
            await switchStream(to: quality, alwaysHighest: alwaysHighest, choice: nil)
        }

        /// Plays the current song from one source the user picked, without
        /// touching the quality preference.
        func switchSource(to choice: PlaybackSourceChoice) async {
            await switchStream(to: nil, alwaysHighest: true, choice: choice)
        }

        private func switchStream(
            to quality: AudioQuality?, alwaysHighest: Bool, choice: PlaybackSourceChoice?
        ) async {
            guard !isSwitchingAudioQuality else { return }
            let settings = SettingsManager.shared
            if choice == nil {
                settings.alwaysHighestAudioQuality = alwaysHighest
                if let quality { settings.audioQuality = quality }
            }
            guard let track = currentTrack else { return }
            guard networkState.connected else {
                ToastCenter.shared.show(
                    choice == nil
                        ? String(localized: "音质偏好已保存，联网播放时生效") : String(localized: "联网后才能切换音源"))
                return
            }
            guard engine.hasCurrentItem, !isBuffering else {
                ToastCenter.shared.show(
                    choice == nil
                        ? String(localized: "音质偏好已保存，下次载入时生效") : String(localized: "播放此歌曲后再切换音源"))
                return
            }
            let generation = resolveGeneration
            let scope = offlineAccountScope
            isSwitchingAudioQuality = true
            defer { isSwitchingAudioQuality = false }
            do {
                let url: URL
                let served: String?
                var qishuiOption: AudioQualityOption?
                var bitrate: Int?
                var durationMS: Int?
                var trial = false
                var external: ResolvedAudioSource?
                if case .custom(let pin)? = choice {
                    let resolved: ResolvedAudioSource
                    do {
                        resolved = try await CustomUnblockSource.resolve(track: track, pin: pin)
                    } catch is CancellationError {
                        return
                    } catch {
                        guard generation == resolveGeneration, currentTrack?.id == track.id else {
                            return
                        }
                        ToastCenter.shared.show(
                            String(localized: "此音源暂时无法播放：\(PlaybackFailure.describe(error))"))
                        return
                    }
                    guard !Task.isCancelled, generation == resolveGeneration,
                        currentTrack?.id == track.id, scope == offlineAccountScope
                    else { return }
                    url = resolved.url
                    served = resolved.quality?.rawValue
                    external = resolved
                } else if let sourceID = choice?.pluginSelection?.id
                    ?? (choice == nil ? currentUnblockSourceID : nil)
                {
                    let resolution = await UnblockResolver.resolve(
                        track, source: sourceID,
                        quality: choice?.pluginSelection?.quality
                            ?? settings.preferredPlaybackQuality)
                    guard !Task.isCancelled, generation == resolveGeneration,
                        currentTrack?.id == track.id, scope == offlineAccountScope
                    else { return }
                    guard let resolved = resolution.source else {
                        ToastCenter.shared.show("当前音源不支持此音质，将继续使用原音质播放")
                        return
                    }
                    url = resolved.url
                    served = resolved.quality?.rawValue
                    external = resolved
                } else {
                    let result: SongURLData?
                    if case .official(let level)? = choice {
                        result = try await NeteaseAPI.songURL(
                            ids: [track.id], level: level.rawValue
                        ).first
                    } else if alwaysHighest {
                        result = try await NeteaseAPI.preferredSongURL(
                            id: track.id,
                            quality: settings.preferredPlaybackQuality, alwaysHighest: true)
                    } else {
                        result = try await NeteaseAPI.songURL(
                            ids: [track.id], level: settings.preferredPlaybackQuality.rawValue
                        ).first
                    }
                    guard !Task.isCancelled, generation == resolveGeneration,
                        currentTrack?.id == track.id, scope == offlineAccountScope
                    else { return }
                    guard let data = result, let address = data.url,
                        let platformURL = track.playbackURL(address)
                    else {
                        ToastCenter.shared.show("当前歌曲或账户不支持此音质，将继续使用原音质播放")
                        return
                    }
                    guard data.freeTrialInfo == nil || isTrial else {
                        ToastCenter.shared.show("此音质仅支持试听，将继续使用原音质播放完整歌曲")
                        return
                    }
                    url = platformURL
                    served = data.resolvedAudioQuality?.rawValue ?? data.level
                    qishuiOption =
                        (track.platformSong?.source.isBuiltIn == true
                            && track.platformSong?.source == .qishui)
                        ? data.qishuiQualityOption : nil
                    bitrate = data.br > 0 ? data.br / 1000 : nil
                    durationMS = data.time
                    trial = data.freeTrialInfo != nil
                }
                let actual = served.flatMap(AudioQuality.init(rawValue:))
                if choice == nil || external == nil, let served, served == servedQuality,
                    external?.id == currentUnblockSourceID, trial == isTrial
                {
                    if choice != nil {
                        pinnedSource = nil
                        return
                    }
                    if let actual, !alwaysHighest, actual != quality {
                        ToastCenter.shared.show("当前播放音质：\(actual.displayName)")
                    }
                    return
                }
                let position = livePlaybackTime
                let previousURL = engine.sourceURL
                let previousQuality = servedQuality
                let previousQishuiQualityOption = servedQishuiQualityOption
                let previousBitrate = reportingBitrate
                let previousDuration = duration
                let previousTrial = isTrial
                let previousUnblock = unblockSource
                let previousExternalTitle = externalQualityTitle
                let previousExternalBitrate = externalBitrate
                let previousSourceID = currentUnblockSourceID
                let previousDeliveryMode = telemetryDeliveryMode
                // Hold a file lease until the replacement succeeds, so a cache trim
                // cannot remove the rollback file while the new stream is buffering.
                let previousCacheLease = audioCacheLease
                let previousOfflineLease = offlinePlaybackLease
                audioCacheLease = nil
                offlinePlaybackLease = nil
                var transferredPreviousLeases = false
                defer {
                    isReplacingQualityStream = false
                    if !transferredPreviousLeases {
                        if let previousCacheLease { releaseAudioCacheLease(previousCacheLease) }
                        if let previousOfflineLease {
                            Task { try? await OfflineStore.shared.release(previousOfflineLease) }
                        }
                    }
                }
                isReplacingQualityStream = true
                progress = position
                servedQuality = served
                servedQishuiQualityOption = qishuiOption
                reportingBitrate = bitrate
                isTrial = trial
                unblockSource = external?.displayName
                externalQualityTitle = external?.title
                externalBitrate = external?.bitrate
                if let external { reportingBitrate = external.bitrate.map { $0 / 1000 } }
                currentUnblockSourceID = external?.id
                telemetryDeliveryMode =
                    external.map { Self.telemetryDeliveryMode(forUnblock: $0.id) }
                    ?? "stream_official"
                AudioSpectrum.shared.beginPreparing()
                let loaded = await loadResolvedURL(
                    track, url: url, durationMS: durationMS,
                    generation: generation, resumeAt: position)
                guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
                if case .loaded = loaded {
                    if choice != nil, previousSourceID == nil, external != nil,
                        let actual,
                        DownloadSourceSearch.rank(actual)
                            > AutoSourcePreference.officialRank(
                                served: previousQuality, trial: previousTrial)
                    {
                        telemetryAutoUpgraded = true
                    }
                    scheduleLyricsResync()
                    persistState()
                    if case .custom(let pin)? = choice {
                        pinnedSource = PinnedPlaybackSource(trackID: track.id, pin: pin)
                    } else {
                        pinnedSource = nil
                    }
                    if choice != nil {
                        ToastCenter.shared.show(
                            PlaybackSourceChoice.switchedMessage(external: external, served: actual)
                        )
                    }
                    if let actual, !alwaysHighest, actual != quality {
                        ToastCenter.shared.show("当前播放音质：\(actual.displayName)")
                    }
                } else if let previousURL {
                    servedQuality = previousQuality
                    servedQishuiQualityOption = previousQishuiQualityOption
                    reportingBitrate = previousBitrate
                    duration = previousDuration
                    NowPlayingManager.shared.updateMetadata(for: track, duration: duration)
                    isTrial = previousTrial
                    unblockSource = previousUnblock
                    externalQualityTitle = previousExternalTitle
                    externalBitrate = previousExternalBitrate
                    currentUnblockSourceID = previousSourceID
                    telemetryDeliveryMode = previousDeliveryMode
                    transferredPreviousLeases = true
                    let restored = await installResolvedAsset(
                        AVURLAsset(url: previousURL), for: track,
                        generation: generation, durationMS: nil,
                        remoteURL: previousURL.isFileURL ? nil : previousURL,
                        cacheLease: previousCacheLease, offlineLease: previousOfflineLease,
                        resumeAt: position)
                    guard generation == resolveGeneration, currentTrack?.id == track.id else {
                        return
                    }
                    if case .loaded = restored {
                        scheduleLyricsResync()
                        ToastCenter.shared.show("无法切换音质，已恢复原音源")
                    } else if case .failed = restored {
                        isPlaying = false
                        NowPlayingManager.shared.updateElapsed(progress, rate: 0)
                        ToastCenter.shared.show("无法切换音质，请重试")
                    }
                } else if case .failed = loaded {
                    isPlaying = false
                    NowPlayingManager.shared.updateElapsed(progress, rate: 0)
                    ToastCenter.shared.show("无法切换音质，请重试")
                }
            } catch is CancellationError { return } catch {
                guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
                ToastCenter.shared.show("无法切换音质，将继续使用原音质播放")
            }
        }

        private func finishSeek() {
            guard let pendingSeek, engine.itemID == pendingSeek.itemID else { return }
            self.pendingSeek = nil
            progress = livePlaybackTime
            zzTrace("finishSeek progress=\(progress)")
            updateLyricsCursor(at: progress)
            lyricsCursor.seekRevision &+= 1
            NowPlayingManager.shared.updateElapsed(progress, rate: Double(engine.rate))
            let completion = seekCompletion
            seekCompletion = nil
            completion?()
            persistState()
        }

        private func clearEngine() {
            engineInstallationID = UUID()
            engine.onStateChanged = nil
            engine.onSeekCompleted = nil
            engine.onEnded = nil
            engine.onFailure = nil
            pendingSeek = nil
            let completion = seekCompletion
            seekCompletion = nil
            engine.clear()
            engine.httpDataSink = nil
            isBuffering = false
            hasLoadedPlaybackItem = false
            completion?()
        }

        /// Reanchor from the engine before showing lyrics after system overlays or
        /// background suspension; a projected clock may span missed engine events.
        func refreshPlaybackPresentation() {
            samplePlaybackClock()
            updateLyricsCursor(at: livePlaybackTime)
            lyricsCursor.seekRevision &+= 1
        }

        private func updateClockSampling() {
            if isPlaying {
                guard clockSampling == nil || clockSampling?.isCancelled == true else { return }
                clockSampling = Task { @MainActor [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(33))
                        guard !Task.isCancelled else { return }
                        self?.samplePlaybackClock()
                    }
                }
            } else {
                clockSampling?.cancel()
                clockSampling = nil
            }
        }

        private func samplePlaybackClock() {
            guard !isScrubbing, pendingSeek == nil,
                let seconds = engine.currentPlaybackTime, seconds.isFinite
            else { return }
            samplePlaybackReporting(
                position: seconds, advancing: isPlaying && engine.state == .playing && !isBuffering)
            updateLyricsCursor(at: seconds)
            if let actualDuration = engine.playbackDuration(
                referenceDuration: currentTrack?.duration ?? duration),
                abs(actualDuration - duration) > 0.1
            {
                duration = actualDuration
                if let track = currentTrack {
                    NowPlayingManager.shared.updateMetadata(for: track, duration: duration)
                }
            }
            if abs(seconds - progress) > 0.45 {
                progress = seconds
                NowPlayingManager.shared.updateElapsed(seconds, rate: Double(engine.rate))
            }
            if isPlaying, lastPlaybackCheckpoint.duration(to: .now) >= .seconds(20) {
                persistState()
            }
        }

        func toggleShuffle() {
            guard !isFMMode else { return }
            shuffleEnabled.toggle()
            guard let current = currentTrack else { return }
            if shuffleEnabled {
                reshuffle(keeping: current)
                currentIndex = 0
            } else {
                currentIndex = queue.firstIndex(where: { $0.id == current.id }) ?? 0
            }
        }

        func cycleRepeatMode() {
            guard !isFMMode else { return }
            repeatMode = repeatMode.next
        }

        /// Jump to a track in the upcoming list (queue panel click).
        func jumpTo(_ track: Track) {
            if let nextIdx = playNextList.firstIndex(where: { $0.id == track.id }) {
                playNextList.removeSubrange(0...nextIdx)
                startPlaying(track)
                return
            }
            if let idx = activeQueue.firstIndex(where: { $0.id == track.id }) {
                currentIndex = idx
                startPlaying(track)
            }
        }

        func removeFromUpcoming(_ track: Track) {
            if let idx = playNextList.firstIndex(where: { $0.id == track.id }) {
                playNextList.remove(at: idx)
                return
            }
            if let idx = queue.firstIndex(where: { $0.id == track.id }),
                idx != currentIndex || shuffleEnabled
            {
                queue.remove(at: idx)
            }
            if let idx = shuffledQueue.firstIndex(where: { $0.id == track.id }) {
                shuffledQueue.remove(at: idx)
            }
        }

        /// Queue rows carry their occurrence, so a repeated song selects the row
        /// the listener clicked rather than its first occurrence.
        func jumpToUpcoming(at index: Int, matching trackID: Int) {
            guard let selected = upcomingCandidate(at: index, matching: trackID) else { return }
            switch selected.origin {
            case .inserted(let offset):
                playNextList.removeSubrange(0...offset)
            case .queue(let offset):
                if !playNextList.isEmpty { playNextList.removeAll() }
                currentIndex = offset
            case .fm: return
            }
            startPlaying(selected.track)
        }

        /// Removes the row itself: a repeated song leaves the occurrence the
        /// listener chose, not its first one, so the current index stays put.
        func removeUpcoming(at index: Int, matching trackID: Int) {
            guard let selected = upcomingCandidate(at: index, matching: trackID) else { return }
            switch selected.origin {
            case .inserted(let offset): playNextList.remove(at: offset)
            case .queue(let offset): removeQueueRow(at: offset, trackID: selected.track.id)
            case .fm: return
            }
        }

        /// Match the displayed snapshot so a drag cannot edit a different row if
        /// playback advances before it is dropped. Index-based movement preserves
        /// separate occurrences of the same song.
        @discardableResult
        func moveUpcoming(from offsets: IndexSet, to destination: Int, matching trackIDs: [Int])
            -> Bool
        {
            guard !isFMMode, upcomingTracks.map(\.id) == trackIDs,
                offsets.allSatisfy({ trackIDs.indices.contains($0) }),
                (0...trackIDs.count).contains(destination),
                let reordered = PlaybackQueuePlan.reorderingUpcoming(
                    queue: activeQueue, currentIndex: currentIndex, inserted: playNextList,
                    from: offsets, to: destination
                )
            else { return false }
            if shuffleEnabled {
                // Keep the canonical order's membership in sync when priority
                // entries are promoted; only the active shuffled order is edited.
                queue.append(contentsOf: playNextList)
                shuffledQueue = reordered
            } else {
                queue = reordered
            }
            playNextList.removeAll()
            persistState()
            return true
        }

        /// The row sits after the current index in the active order; the other
        /// order drops one copy of the same song so both stay the same length.
        private func removeQueueRow(at offset: Int, trackID: Int) {
            if shuffleEnabled {
                shuffledQueue.remove(at: offset)
                if let idx = queue.firstIndex(where: { $0.id == trackID }) { queue.remove(at: idx) }
            } else {
                queue.remove(at: offset)
                if let idx = shuffledQueue.firstIndex(where: { $0.id == trackID }) {
                    shuffledQueue.remove(at: idx)
                }
            }
        }

        /// The row at `index` of `upcomingTracks`, if it still shows `trackID`.
        private func upcomingCandidate(at index: Int, matching trackID: Int)
            -> PlaybackQueueCandidate?
        {
            let candidates = PlaybackQueuePlan.next(
                queue: activeQueue, currentIndex: currentIndex, inserted: playNextList,
                fm: [], isFM: false, repeatAll: false, limit: max(0, index + 1))
            guard candidates.indices.contains(index), candidates[index].track.id == trackID else {
                return nil
            }
            return candidates[index]
        }

        // MARK: - Personal FM

        /// - Parameter provider: the platform to roam; defaults to the active one.
        func startFM(provider: MusicProvider? = nil, qqScene: QQMusicRecommendationMode? = nil) {
            if !usesOfflineQueue && !SponsorEntitlementManager.shared.canUsePlugins {
                pause()
                ToastCenter.shared.show(SponsorPlaybackGate.blockedMessage(for: .plugins))
                SponsorEntitlementManager.shared.requestGateUI(.plugins)
                return
            }
            let context = MusicProviderContext.shared
            let provider = provider ?? context.current
            let switchesProvider = context.fmProvider != provider
            let switchesScene = qqScene?.id != qqFMSceneID || switchesProvider
            guard fmLoadID == nil, !isFMMode || !isPlaying || switchesScene else { return }
            context.fmProvider = provider
            if switchesProvider { fmUpcoming = [] }
            if provider.isBuiltIn && provider == .qq {
                PlatformMusicAPI.shared.resetQQFM(scene: qqScene)
                // Songs prefetched for another mode must not play in this one.
                if switchesScene { fmUpcoming = [] }
                qqFMSceneID = qqScene?.id
            }
            qishuiContinuation.reset()
            qishuiFeedDrained = false
            recordRecent(.fm)
            isFMMode = true
            shuffleEnabled = false
            repeatMode = .off
            queue = []
            shuffledQueue = []
            playNextList = []
            currentIndex = -1
            source = .none
            Task { await fmAdvance() }
        }

        @discardableResult
        func fmNext() -> Bool {
            guard isFMMode, fmLoadID == nil else { return false }
            Task { await fmAdvance() }
            return true
        }

        func fmTrash() {
            guard isFMMode, let track = currentTrack else { return }
            Task {
                await fmAdvance()
                try? await NeteaseAPI.fmTrash(id: track.id)
            }
        }

        private func fmAdvance() async {
            guard isFMMode, fmLoadID == nil else { return }
            if usesOfflineQueue {
                advanceOffline()
                return
            }
            guard SponsorEntitlementManager.shared.canUsePlugins else {
                pause()
                ToastCenter.shared.show(SponsorPlaybackGate.blockedMessage(for: .plugins))
                SponsorEntitlementManager.shared.requestGateUI(.plugins)
                return
            }
            if fmUpcoming.isEmpty {
                pause()
                let requestID = UUID()
                fmLoadID = requestID
                let refill = await PersonalFMRefill.load { self.fmLoadID == requestID }
                if refill == .superseded { return }
                if case .loaded(let tracks) = refill { fmUpcoming = tracks }
                fmLoadID = nil
            }
            guard !fmUpcoming.isEmpty else { return }
            let track = fmUpcoming.removeFirst()
            pendingAutoAdvance = true
            startPlaying(track)
            if fmUpcoming.isEmpty {
                let generation = resolveGeneration
                if let more = try? await NeteaseAPI.personalFM(),
                    isFMMode, fmLoadID == nil, generation == resolveGeneration
                {
                    fmUpcoming.append(contentsOf: more)
                }
            }
        }

        // MARK: - Advancing

        @discardableResult
        private func advanceToNext(userInitiated: Bool) -> Bool {
            if pendingQishuiScene != nil { cancelQishuiFeedLoad() }
            let step = PlaybackAdvancePlan.next(
                queueCount: activeQueue.count, currentIndex: currentIndex,
                hasPlayNext: !playNextList.isEmpty, isFM: isFMMode,
                offlineHasCandidates: usesOfflineQueue && !nextCandidates().isEmpty,
                repeatMode: repeatMode, qishuiFeed: source.qishuiFeed,
                isLoadingQishuiFeed: isLoadingQishuiFeed)
            switch step {
            case .offline:
                pendingAutoAdvance = !userInitiated
                advanceOffline()
            case .personalFM:
                return fmNext()
            case .playNext:
                let track = playNextList.removeFirst()
                pendingAutoAdvance = !userInitiated
                startPlaying(track)
            case .queue(let idx):
                currentIndex = idx
                pendingAutoAdvance = !userInitiated
                startPlaying(activeQueue[idx])
            case .loadMoreQishui(let feed):
                loadMoreQishui(feed, userInitiated: userInitiated)
            case .endOfQueue:
                if userInitiated {
                    ToastCenter.shared.show(String(localized: "已到最后一首"))
                } else {
                    isPlaying = false
                    NowPlayingManager.shared.updateElapsed(progress, rate: 0)
                }
                return false
            case .waitForQishui, .idle:
                return false
            }
            return true
        }

        private func loadMoreQishui(_ state: QishuiFeedState, userInitiated: Bool) {
            guard SponsorEntitlementManager.shared.canUsePlugins else {
                pause()
                ToastCenter.shared.show(SponsorPlaybackGate.blockedMessage(for: .plugins))
                SponsorEntitlementManager.shared.requestGateUI(.plugins)
                return
            }
            pause()
            qishuiFeedDrained = true
            isLoadingQishuiFeed = true
            qishuiContinuation.record(currentTrack, position: progress)
            let excluded = PlaybackAdvancePlan.qishuiExclusions(
                queue: queue, playNext: playNextList, current: currentTrack)
            qishuiContinuation.load(state, excluding: excluded) { [weak self] result in
                guard let self else { return }
                self.isLoadingQishuiFeed = false
                let message: String
                switch result {
                case .success(let batch):
                    self.source = self.source.withQishuiFeed(batch.state)
                    let tracks = batch.tracks
                    if !tracks.isEmpty {
                        self.queue.append(contentsOf: tracks)
                        if self.shuffleEnabled { self.shuffledQueue.append(contentsOf: tracks) }
                        self.advanceToNext(userInitiated: userInitiated)
                        return
                    }
                    message = String(localized: "\(state.provider.shortName) 暂时没有新的推荐歌曲")
                case .failure(let error):
                    message = error.localizedDescription
                }
                self.persistState()
                ToastCenter.shared.show(message)
            }
        }

        private func handleItemEnded() {
            scrobbleIfNeeded(completed: true)

            if sleepTimer.consumeEndOfCurrentTrack() {
                progress = duration
                updateLyricsCursor(at: duration)
                pause()
                clearEngine()
                releaseCurrentPlaybackResources()
                return
            }

            guard isPlaying else { return }

            if repeatMode == .one, !isFMMode {
                scrobbled = false
                historySession = nil
                resetTelemetryTrackState(preservingSource: true)
                seek(to: 0)
                engine.play()
                isPlaying = true
                scrobbleStartIfNeeded()
                emitTelemetryPlaybackStartIfNeeded()
                return
            }
            advanceToNext(userInitiated: false)
        }

        // MARK: - Source resolution

        /// - Parameter followsPlatformOrder: false once the platform is chosen, by
        ///   the user or by the account order, so the song plays as given.
        private func startPlaying(
            _ track: Track,
            localLease: OfflinePlaybackLease? = nil, resumeAt: TimeInterval = 0,
            followsPlatformOrder: Bool = true
        ) {
            fmLoadID = nil
            cancelQishuiFeedLoad()
            qishuiFeedDrained = false
            PlatformMusicAPI.shared.restore(track)
            offlineScan?.cancel()
            offlineScan = nil
            offlineScanID = UUID()
            offlineIssue = nil
            currentWasAdvanced = pendingAutoAdvance
            pendingAutoAdvance = false
            scrobbleIfNeeded(completed: false)
            clearEngine()
            releaseCurrentPlaybackResources()
            currentTrack = track
            playbackAccountID = AccountStore.shared.profile?.userId
            progress = resumeAt
            duration = track.duration
            reportingBitrate = nil
            servedQishuiQualityOption = nil
            servedQuality = nil
            unblockSource = nil
            currentUnblockSourceID = nil
            attemptedUnblockSources.removeAll()
            playbackFailure = nil
            isTrial = false
            lyrics = nil
            resolvedLyricsSource = nil
            lyricsLoadFailed = false
            scrobbled = false
            historySession = nil
            itemRetryTask?.cancel()
            itemRetryTask = nil
            resetTelemetryTrackState(preservingSource: false)
            resolveGeneration += 1
            let generation = resolveGeneration
            if advancingAfterFailure {
                advancingAfterFailure = false
            } else {
                consecutiveFailures = 0
            }

            trackResolution?.task.cancel()
            if !track.isGoCoLocal {
                let sponsor = SponsorEntitlementManager.shared
                if let localLease,
                   let reason = SponsorPlaybackGate.decision(
                       isLocal: false,
                       isDownloadedOrOffline: true,
                       canUsePlugins: sponsor.canUsePlugins,
                       canPlayDownloadedPluginTracks: sponsor.canPlayDownloadedPluginTracks
                   ) {
                    Task { try? await OfflineStore.shared.release(localLease) }
                    blockPlaybackForSponsor(reason: reason, generation: generation)
                    return
                }
                if localLease == nil,
                   !sponsor.canUsePlugins,
                   !sponsor.canPlayDownloadedPluginTracks {
                    let isOffline = usesOfflineQueue || DownloadManager.shared.isDownloaded(trackID: track.id)
                    blockPlaybackForSponsor(
                        reason: isOffline ? .downloadedTrack : .plugins,
                        generation: generation
                    )
                    return
                }
            }

            isPlaying = true
            lyricsCursor.activeIndex = nil
            // Before the URL is even resolved: holds the bars still rather than
            // letting them fall back to the decorative animation for the moment it
            // takes to find out whether this source can be tapped.
            AudioSpectrum.shared.beginPreparing()
            NowPlayingManager.shared.updateMetadata(for: track, duration: track.duration)
            persistState()

            let resolution = Task {
                defer {
                    if trackResolution?.generation == generation { trackResolution = nil }
                }
                if followsPlatformOrder, localLease == nil, resumeAt == 0,
                    prefersRankedPlatform(for: track),
                    let preferred = await PlaybackPlatforms.shared.preferredVersion(of: track)
                {
                    guard generation == resolveGeneration, currentTrack?.id == track.id else {
                        return
                    }
                    adoptRankedVersion(preferred, replacing: track)
                    return
                }
                guard generation == resolveGeneration else { return }
                await resolveAndLoad(
                    track, generation: generation, localLease: localLease, resumeAt: resumeAt)
            }
            trackResolution = (generation, resolution)
            Task {
                await loadLyrics(for: track, generation: generation)
            }
        }

        /// True when the player has no network and this track is a file the
        /// user imported: nothing about it is online, so the offline queue
        /// scan must treat it as playable instead of skipping it.
        private func isImportedFile(_ trackID: Int) async -> Bool {
            guard await LocalTrackLibrary.shared.record(for: trackID) != nil else { return false }
            return true
        }

        /// - Parameter skipsLocalCopies: set when the downloaded or cached copy
        ///   just failed to play, so the reload fetches the song again instead
        ///   of the same file.
        private func resolveAndLoad(
            _ track: Track, generation: Int,
            localLease: OfflinePlaybackLease? = nil,
            skipsLocalCopies: Bool = false,
            resumeAt: TimeInterval = 0
        ) async {
            // An imported file is the source: no account, API or stream search.
            if track.isGoCoLocal,
                let record = await LocalTrackLibrary.shared.record(for: track.id)
            {
                let url = record.audioURL(in: LocalTrackLibrary.shared.directory)
                if FileManager.default.fileExists(atPath: url.path) {
                    servedQuality = nil
                    telemetryDeliveryMode = "local"
                    GoCoRunLog.debug(
                        .playback,
                        "载入本地音频 trackID=\(track.id) source=local-file ext=\(url.pathExtension)"
                    )
                    _ = await installResolvedAsset(
                        AVURLAsset(url: url),
                        for: track,
                        generation: generation,
                        durationMS: Int(record.duration * 1000),
                        resumeAt: resumeAt
                    )
                    return
                }
            }
            let settings = SettingsManager.shared
            let sponsor = SponsorEntitlementManager.shared
            // Resolve the real highest tier before choosing a local cache key. A
            // lower-tier prefetch must never silently override "always highest".
            // Qishui decrypts a whole file per request, so it is asked only once nothing local plays.
            var official: PlaybackSourceResolver.Official?
            if settings.prefersHighestQuality, networkState.connected,
                track.platformSong?.source != .qishui,
                track.isGoCoLocal || sponsor.canUsePlugins
            {
                official = await PlaybackSourceResolver.official(track)
                guard generation == resolveGeneration else { return }
            }
            let quality =
                official?.data?.resolvedAudioQuality?.rawValue ?? official?.data?.level
                ?? settings.preferredPlaybackQuality.rawValue
            let cacheEnabled = SettingsManager.shared.enableAudioCache && !skipsLocalCopies
                && (track.isGoCoLocal || sponsor.canPlayDownloadedPluginTracks)

            // A downloaded copy beats the network, and is all there is without one.
            if !skipsLocalCopies,
                let lease = await acquireOfflineLease(
                    for: track, generation: generation, reusing: localLease,
                    preferredQuality: quality)
            {
                GoCoRunLog.debug(
                    .playback,
                    "载入已下载音频 trackID=\(track.id) provider=\(track.provider.rawValue) source=offline-lease quality=\(quality)"
                )
                await playOfflineFile(lease, for: track, generation: generation, resumeAt: resumeAt)
                return
            }
            guard generation == resolveGeneration else { return }

            if cacheEnabled {
                do {
                    if let cached = try await AudioCache.shared.entry(
                        for: track.id,
                        requestedQuality: quality,
                        requiresServedQuality: track.provider.isBuiltInNetease && !usesOfflineQueue
                    ) {
                        guard generation == resolveGeneration else { return }
                        let lease = await AudioCache.shared.retain(cached)
                        guard generation == resolveGeneration else {
                            releaseAudioCacheLease(lease)
                            return
                        }
                        servedQuality = AudioQualityCheck.localLevel(
                            url: cached.fileURL, reported: cached.metadata.servedQuality)
                        telemetryDeliveryMode = "cache"
                        if case .unblock(let source) = cached.metadata.source {
                            unblockSource = source
                            externalQualityTitle = cachedQualityTitle(cached, track: track)
                        }
                        GoCoRunLog.debug(
                            .playback,
                            "载入缓存音频 trackID=\(track.id) provider=\(track.provider.rawValue) source=audio-cache served=\(servedQuality ?? "-") unblock=\(unblockSource ?? "none")"
                        )
                        _ = await installResolvedAsset(
                            AVURLAsset(url: cached.fileURL),
                            for: track,
                            generation: generation,
                            durationMS: nil,
                            cacheLease: lease,
                            resumeAt: resumeAt
                        )
                        return
                    }
                } catch {
                    print("Audio cache lookup failed: \(error)")
                    GoCoRunLog.warning(
                        .storage,
                        "查询音频缓存失败 trackID=\(track.id) reason=\(GoCoRunLog.describe(error))"
                    )
                }
            }

            // Without a network, the cache is the last place to look.
            if usesOfflineQueue {
                if let reason = SponsorPlaybackGate.decision(
                    isLocal: track.isGoCoLocal,
                    isDownloadedOrOffline: true,
                    canUsePlugins: sponsor.canUsePlugins,
                    canPlayDownloadedPluginTracks: sponsor.canPlayDownloadedPluginTracks
                ) {
                    blockPlaybackForSponsor(reason: reason, generation: generation)
                    return
                }
                if cacheEnabled,
                    await loadFallbackCache(for: track, generation: generation, resumeAt: resumeAt)
                {
                    return
                }
                guard generation == resolveGeneration else { return }
                unavailableOffline(track, generation: generation)
                return
            }

            if let reason = SponsorPlaybackGate.decision(
                isLocal: track.isGoCoLocal,
                isDownloadedOrOffline: false,
                canUsePlugins: sponsor.canUsePlugins,
                canPlayDownloadedPluginTracks: sponsor.canPlayDownloadedPluginTracks
            ) {
                blockPlaybackForSponsor(reason: reason, generation: generation)
                return
            }

            let answer: PlaybackSourceResolver.Official
            if let official {
                answer = official
            } else {
                answer = await PlaybackSourceResolver.official(track)
            }
            guard generation == resolveGeneration else { return }
            if let officialError = answer.error { telemetryLastError = officialError }
            if answer.isConnectivityFailure {
                // A download covers a request that died on the network. Anything
                // else goes on to the other sources, then the cache.
                if let lease = await acquireOfflineLease(
                    for: track, generation: generation, anyQuality: true)
                {
                    await playOfflineFile(
                        lease, for: track, generation: generation, resumeAt: resumeAt)
                    return
                }
                guard generation == resolveGeneration else { return }
                if usesOfflineQueue {
                    if cacheEnabled,
                        await loadFallbackCache(
                            for: track, generation: generation, resumeAt: resumeAt)
                    {
                        return
                    }
                    guard generation == resolveGeneration else { return }
                    unavailableOffline(track, generation: generation)
                    return
                }
            }

            // The same chain for every platform: its own stream, then imported
            // sources and the other platforms, then the cache or a preview.
            guard
                let resolution = await openResolvedSource(
                    track, official: answer, generation: generation, resumeAt: resumeAt)
            else { return }
            guard let url = resolution.url else {
                if cacheEnabled,
                    await loadFallbackCache(
                        for: track,
                        generation: generation,
                        resumeAt: resumeAt
                    )
                {
                    return
                }
                guard generation == resolveGeneration else { return }
                handleUnplayable(track)
                return
            }
            let data = resolution.data

            servedQuality = data?.resolvedAudioQuality?.rawValue ?? data?.level
            telemetryDeliveryMode = "stream_official"
            servedQishuiQualityOption =
                (track.platformSong?.source.isBuiltIn == true
                    && track.platformSong?.source == .qishui) ? data?.qishuiQualityOption : nil
            reportingBitrate = data.flatMap { $0.br > 0 ? $0.br / 1000 : nil }
            if data?.freeTrialInfo != nil {
                isTrial = true
                ToastCenter.shared.show(String(localized: "需要会员才能播放完整歌曲，当前为试听片段"))
            }
            GoCoRunLog.debug(
                .playback,
                "载入在线音频流 trackID=\(track.id) provider=\(track.provider.rawValue) source=remote-stream served=\(servedQuality ?? "-") trial=\(isTrial) scheme=\(url.scheme ?? "-") host=\(url.host ?? "-")"
            )
            _ = await loadResolvedURL(
                track, url: url, durationMS: data?.time, generation: generation, resumeAt: resumeAt)
        }

        /// Resolves the track and opens replacement streams one after another until
        /// one plays. Returns nil when that happened (or the track was replaced),
        /// otherwise what is left: the platform's own stream, or nothing.
        private func openResolvedSource(
            _ track: Track,
            official: PlaybackSourceResolver.Official,
            generation: Int,
            requiresActivePlayback: Bool = false,
            resumeAt: TimeInterval = 0
        ) async -> PlaybackSourceResolver.Resolution? {
            while true {
                guard generation == resolveGeneration, !requiresActivePlayback || isPlaying else {
                    return nil
                }
                let resolution = await PlaybackSourceResolver.resolve(
                    track, official: official, excluding: attemptedUnblockSources)
                guard generation == resolveGeneration, !requiresActivePlayback || isPlaying else {
                    return nil
                }
                attemptedUnblockSources.formUnion(resolution.attemptedSources)
                noteFailure(resolution.failure)
                guard let unblocked = resolution.unblock else { return resolution }

                currentUnblockSourceID = unblocked.id
                telemetryDeliveryMode = Self.telemetryDeliveryMode(forUnblock: unblocked.id)
                unblockSource = unblocked.displayName
                externalQualityTitle = unblocked.title
                externalBitrate = unblocked.bitrate
                reportingBitrate = unblocked.bitrate.map { $0 / 1000 }
                servedQishuiQualityOption = nil
                servedQuality = unblocked.quality?.rawValue
                isTrial = false
                openingUnblockGeneration = generation
                GoCoRunLog.debug(
                    .unblock,
                    "打开替代音源流 trackID=\(track.id) source=\(unblocked.id.rawValue) quality=\(unblocked.quality?.rawValue ?? "-") host=\(unblocked.url.host ?? "-")"
                )
                let result = await loadResolvedURL(
                    track, url: unblocked.url, durationMS: nil,
                    generation: generation, resumeAt: resumeAt)
                if openingUnblockGeneration == generation { openingUnblockGeneration = nil }
                guard case .failed = result else { return nil }
                GoCoRunLog.debug(
                    .unblock,
                    "打开替代音源流失败，尝试下一个 trackID=\(track.id) source=\(unblocked.id.rawValue)"
                )
                let openError = engine.error
                telemetryLastError = openError
                emitTelemetryPlaybackError(for: track, error: openError, isTerminal: false)
                telemetryRetryCount += 1
                noteFailure(
                    source: unblocked.id,
                    reason: openError.map(PlaybackFailure.describe)
                        ?? String(localized: "音频无法播放"))
                currentUnblockSourceID = nil
                unblockSource = nil
                externalQualityTitle = nil
                externalBitrate = nil
                reportingBitrate = nil
                servedQuality = nil
                clearEngine()
                releaseCurrentPlaybackResources()
                AudioSpectrum.shared.beginPreparing()
            }
        }

        /// Keeps the first answer of each source: a later pass excludes the ones already tried.
        private func noteFailure(_ failure: PlaybackFailure) {
            guard let previous = playbackFailure else {
                playbackFailure = failure
                return
            }
            var merged = PlaybackFailure(
                platform: previous.platform, official: failure.official ?? previous.official,
                sources: previous.sources)
            for item in failure.sources
            where !merged.sources.contains(where: { $0.source == item.source }) {
                merged.sources.append(item)
            }
            playbackFailure = merged
        }

        private func noteFailure(source: AudioSourceID, reason: String) {
            GoCoRunLog.error(
                .playback,
                "播放源失败 source=\(source.rawValue) reason=\(reason)"
            )
            guard var failure = playbackFailure else { return }
            failure.sources.removeAll { $0.source == source }
            failure.sources.append(.init(source: source, reason: reason))
            playbackFailure = failure
        }

        private func handleUnplayable(_ track: Track) {
            consecutiveFailures += 1
            let failure =
                playbackFailure
                ?? PlaybackFailure(
                    platform: PlaybackSourceResolver.platformName(track),
                    official: String(localized: "未获取到播放地址"))
            let sourceSummary = failure.sources.prefix(5).map {
                "\($0.source.rawValue):\($0.reason)"
            }.joined(separator: "; ")
            GoCoRunLog.error(
                .playback,
                "播放失败 trackID=\(track.id) provider=\(track.provider.rawValue) consecutive=\(consecutiveFailures) official=\(failure.official ?? "none") failedSources=\(failure.sources.count)\(sourceSummary.isEmpty ? "" : " detail=\(sourceSummary)")"
            )
            let terminalError: Error? =
                telemetryLastError
                ?? (failure.official ?? failure.sources.last?.reason).map(
                    TelemetryFallbackError.init(message:))
            emitTelemetryPlaybackError(for: track, error: terminalError, isTerminal: true)
            guard isPlaying else {
                clearEngine()
                releaseCurrentPlaybackResources()
                return
            }
            if let reason = SponsorPlaybackGate.decision(
                isLocal: track.isGoCoLocal,
                isDownloadedOrOffline: false,
                canUsePlugins: SponsorEntitlementManager.shared.canUsePlugins,
                canPlayDownloadedPluginTracks: SponsorEntitlementManager.shared.canPlayDownloadedPluginTracks
            ) {
                blockPlaybackForSponsor(reason: reason, generation: resolveGeneration)
                return
            }
            if consecutiveFailures < 5 {
                advancingAfterFailure = true
                if advanceToNext(userInitiated: false) { return }
                advancingAfterFailure = false
            } else {
                isPlaying = false
            }
            // Only a stopped queue needs feedback. Automatic skips stay silent.
            if !isPlaying { playbackStoppedByFailure = true }
        }

        private func loadResolvedURL(
            _ track: Track,
            url: URL,
            durationMS: Int?,
            generation: Int,
            resumeAt: TimeInterval = 0
        ) async -> ResolvedURLLoadResult {
            // Skip a CDN host that just failed to connect (see NeteaseCDNHost).
            let remote = url.isFileURL ? url : NeteaseCDNHost.preferred(for: url)

            return await installResolvedAsset(
                AVURLAsset(url: remote), for: track, generation: generation,
                durationMS: durationMS, remoteURL: remote.isFileURL ? nil : remote,
                resumeAt: resumeAt
            )
        }

        private func loadFallbackCache(
            for track: Track,
            generation: Int,
            resumeAt: TimeInterval = 0
        ) async -> Bool {
            do {
                guard let cached = try await AudioCache.shared.fallbackEntry(for: track.id) else {
                    return false
                }
                guard generation == resolveGeneration else { return true }
                let lease = await AudioCache.shared.retain(cached)
                guard generation == resolveGeneration else {
                    releaseAudioCacheLease(lease)
                    return true
                }
                servedQuality = AudioQualityCheck.localLevel(
                    url: cached.fileURL, reported: cached.metadata.servedQuality)
                telemetryDeliveryMode = "cache"
                servedQishuiQualityOption = nil
                if case .unblock(let source) = cached.metadata.source {
                    unblockSource = source
                    externalQualityTitle = cachedQualityTitle(cached, track: track)
                }
                _ = await installResolvedAsset(
                    AVURLAsset(url: cached.fileURL),
                    for: track,
                    generation: generation,
                    durationMS: nil,
                    cacheLease: lease,
                    resumeAt: resumeAt
                )
                return true
            } catch {
                print("Audio cache fallback lookup failed: \(error)")
                return false
            }
        }

        /// The bitrate the source reported when the file was cached; only older
        /// entries without one fall back to measuring the file.
        private func cachedQualityTitle(_ cached: AudioCacheEntry, track: Track) -> String? {
            servedQuality.flatMap(AudioQuality.init(rawValue:)).map { quality in
                if let bitrate = cached.metadata.servedBitrate {
                    return AudioQualityOption.unifiedTitle(
                        quality: quality, bitrate: Double(bitrate))
                }
                return AudioQualityOption.unifiedLocal(
                    url: cached.fileURL, quality: quality, duration: track.duration
                ).title
            }
        }

        private func installResolvedAsset(
            _ asset: AVURLAsset,
            for track: Track,
            generation: Int,
            durationMS: Int?,
            remoteURL: URL? = nil,
            cacheLease: UUID? = nil,
            offlineLease: OfflinePlaybackLease? = nil,
            resumeAt: TimeInterval = 0
        ) async -> ResolvedURLLoadResult {
            guard generation == resolveGeneration else {
                if let cacheLease { releaseAudioCacheLease(cacheLease) }
                if let offlineLease {
                    Task { try? await OfflineStore.shared.release(offlineLease) }
                }
                return .superseded
            }
            clearEngine()
            releaseCurrentPlaybackResources()
            audioCacheLease = cacheLease
            offlinePlaybackLease = offlineLease
            let installationID = engineInstallationID
            let sourceID = currentUnblockSourceID
            if let remoteURL, SettingsManager.shared.enableAudioCache, !isTrial {
                let writer = await StreamingAudioCacheWriter.make(
                    url: remoteURL, track: track,
                    requestedQuality: SettingsManager.shared.prefersHighestQuality
                        ? (servedQuality ?? SettingsManager.shared.preferredPlaybackQuality.rawValue)
                        : SettingsManager.shared.preferredPlaybackQuality.rawValue,
                    servedQuality: servedQuality,
                    source: unblockSource.map(AudioCacheSource.unblock) ?? .netease,
                    servedBitrate: unblockSource == nil ? nil : externalBitrate)
                guard generation == resolveGeneration, installationID == engineInstallationID else {
                    writer?.cancel()
                    return .superseded
                }
                streamCache = writer
                engine.httpDataSink = writer.map { writer in { chunk in writer.receive(chunk) } }
            }
            engine.sampleSink = AudioSpectrum.shared.makeStreamingSink()
            engine.onStateChanged = { [weak self] in
                guard let self, generation == self.resolveGeneration,
                    installationID == self.engineInstallationID
                else { return }
                self.isBuffering = self.engine.state == .loading
                self.updateLyricsCursor(at: self.livePlaybackTime)
                NowPlayingManager.shared.updateElapsed(
                    self.livePlaybackTime, rate: Double(self.engine.rate))
            }
            engine.onSeekCompleted = { [weak self] in
                guard let self, installationID == self.engineInstallationID else { return }
                self.finishSeek()
            }
            engine.onEnded = { [weak self] in
                guard let self, generation == self.resolveGeneration,
                    installationID == self.engineInstallationID
                else { return }
                self.progress = self.engine.currentPlaybackTime ?? self.duration
                self.handleItemEnded()
            }
            engine.onFailure = { [weak self] error in
                // Leave the delegate stack before replacing/discarding its player.
                Task { @MainActor in
                    guard let self, generation == self.resolveGeneration,
                        installationID == self.engineInstallationID
                    else { return }
                    // A quality replacement owns its rollback. It must not trigger
                    // the ordinary failure path that may advance to another song.
                    guard !self.isReplacingQualityStream,
                        self.openingUnblockGeneration != generation
                    else { return }
                    GoCoRunLog.error(
                        .playback,
                        "音频引擎失败 trackID=\(track.id) source=\(sourceID?.rawValue ?? "official") replacing=\(self.isReplacingQualityStream) progress=\(Int(self.progress)) reason=\(GoCoRunLog.describe(ConnectivityFailure.unwrapped(error)))"
                    )
                    if let sourceID {
                        self.handleUnblockItemFailure(
                            track: track, generation: generation, sourceID: sourceID, error: error)
                    } else {
                        self.handleItemFailure(
                            track: track, generation: generation, remoteURL: remoteURL,
                            durationMS: durationMS, error: error)
                    }
                }
            }
            if let durationMS, durationMS > 0 {
                duration = TimeInterval(durationMS) / 1000
                NowPlayingManager.shared.updateMetadata(for: track, duration: duration)
            }
            let length = durationMS.map { TimeInterval($0) / 1000 } ?? duration
            let initialPosition = max(0, length > 0.1 ? min(resumeAt, length - 0.1) : resumeAt)
            zzTrace(
                "install start=\(initialPosition) resumeAt=\(resumeAt) file=\(asset.url.isFileURL) ext=\(asset.url.pathExtension)"
            )
            let extendedBuffer =
                !asset.url.isFileURL
                && ["lossless", "hires", "jyeffect", "sky", "jymaster"].contains(
                    servedQuality ?? "")
            #if os(iOS)
                if isPlaying {
                    activateSession()
                }
            #endif
            let loaded = await engine.load(
                asset.url, identifier: track.id, startAt: initialPosition,
                autoplay: isPlaying, bufferDuration: extendedBuffer ? 16 : 8)
            guard generation == resolveGeneration, installationID == engineInstallationID else {
                return .superseded
            }
            if loaded {
                itemBecameReady(generation: generation)
                if track.platformSong?.source.isBuiltIn == true
                    && track.platformSong?.source == .qishui, asset.url.isFileURL,
                    let option = AudioQualityOption.qishuiLocal(
                        url: asset.url, level: servedQuality, duration: duration)
                {
                    servedQishuiQualityOption = option
                }
                progress = livePlaybackTime
                updateLyricsCursor(at: progress)
                lyricsCursor.seekRevision &+= 1
                if isPlaying {
                    scrobbleStartIfNeeded()
                    emitTelemetryPlaybackStartIfNeeded()
                }
                zzTrace(
                    "install loaded t=\(String(describing: engine.currentPlaybackTime)) progress=\(progress)"
                )
            }
            return loaded ? .loaded : .failed
        }

        private func handleUnblockItemFailure(
            track: Track,
            generation: Int,
            sourceID: AudioSourceID,
            error: Error
        ) {
            guard generation == resolveGeneration,
                currentTrack?.id == track.id,
                currentUnblockSourceID == sourceID
            else { return }

            noteFailure(source: sourceID, reason: PlaybackFailure.describe(error))
            telemetryLastError = error
            emitTelemetryPlaybackError(for: track, error: error, isTerminal: !isPlaying)
            telemetryRetryCount += 1
            let resumeAt = progress > 1 ? progress : 0
            currentUnblockSourceID = nil
            unblockSource = nil
            clearEngine()
            releaseCurrentPlaybackResources()
            AudioSpectrum.shared.beginPreparing()

            guard isPlaying else {
                return
            }
            openAnotherSource(
                track, generation: generation, reason: nil, requiresActivePlayback: true,
                resumeAt: resumeAt)
        }

        /// The stream that was playing is beyond saving: try every source not yet
        /// tried, or say why nothing plays.
        private func openAnotherSource(
            _ track: Track, generation: Int, reason: Error?,
            requiresActivePlayback: Bool, resumeAt: TimeInterval
        ) {
            itemRetryTask?.cancel()
            itemRetryTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                if let reason, ConnectivityFailure.matches(reason),
                    track.isGoCoLocal || SponsorEntitlementManager.shared.canPlayDownloadedPluginTracks,
                    let lease = await self.acquireOfflineLease(
                        for: track, generation: generation, anyQuality: true)
                {
                    guard !Task.isCancelled, generation == self.resolveGeneration,
                        !requiresActivePlayback || self.isPlaying
                    else {
                        try? await OfflineStore.shared.release(lease)
                        return
                    }
                    await self.playOfflineFile(
                        lease, for: track, generation: generation, resumeAt: resumeAt)
                    return
                }
                guard !Task.isCancelled, generation == self.resolveGeneration,
                    !requiresActivePlayback || self.isPlaying
                else { return }
                if let gateReason = SponsorPlaybackGate.decision(
                    isLocal: track.isGoCoLocal,
                    isDownloadedOrOffline: false,
                    canUsePlugins: SponsorEntitlementManager.shared.canUsePlugins,
                    canPlayDownloadedPluginTracks: SponsorEntitlementManager.shared.canPlayDownloadedPluginTracks
                ) {
                    self.blockPlaybackForSponsor(reason: gateReason, generation: generation)
                    return
                }
                let official = PlaybackSourceResolver.Official(error: reason)
                guard
                    let rest = await self.openResolvedSource(
                        track, official: official, generation: generation,
                        requiresActivePlayback: requiresActivePlayback,
                        resumeAt: resumeAt)
                else { return }
                guard !Task.isCancelled, generation == self.resolveGeneration,
                    !requiresActivePlayback || self.isPlaying, rest.url == nil
                else { return }
                self.handleUnplayable(track)
            }
        }

        /// The song is playing for real: the failure streak is over.
        private func itemBecameReady(generation: Int) {
            guard generation == resolveGeneration else { return }
            consecutiveFailures = 0
            hasLoadedPlaybackItem = engine.hasCurrentItem
        }

        /// A NetEase stream or a cached file failed. The song gets one reload,
        /// resuming where it stopped: on the CDN twin when the host could not be
        /// reached (the caching loader already swaps hosts itself, so this covers
        /// streams that bypass it), otherwise from a freshly resolved URL, since a
        /// signature may have expired, the network changed, or the local file
        /// was bad. With no network at all, or when the reload fails for lack of
        /// one, a downloaded copy takes over; any other second failure goes to the
        /// third-party sources, then skips.
        private func handleItemFailure(
            track: Track,
            generation: Int,
            remoteURL: URL?,
            durationMS: Int?,
            error: Error?
        ) {
            guard generation == resolveGeneration,
                currentTrack?.id == track.id,
                currentUnblockSourceID == nil
            else { return }

            clearEngine()
            releaseCurrentPlaybackResources()
            telemetryLastError = error
            emitTelemetryPlaybackError(for: track, error: error, isTerminal: !isPlaying)
            guard isPlaying else { return }
            telemetryRetryCount += 1
            let connectivity = error.map(ConnectivityFailure.matches) ?? false

            guard itemRetryGeneration != generation else {
                if connectivity, usesOfflineQueue {
                    handleConnectivityItemFailure(track: track, generation: generation)
                    return
                }
                openAnotherSource(
                    track, generation: generation, reason: error, requiresActivePlayback: true,
                    resumeAt: progress > 1 ? progress : 0)
                return
            }
            itemRetryGeneration = generation
            // The reload must not be handed the address that just failed.
            if track.platformSong?.source.isBuiltIn == true && track.platformSong?.source == .qq {
                QQMusicAPI.shared.discardPlaybackAddresses()
            }
            let twin = remoteURL.flatMap { url in
                error.flatMap { NeteaseCDNHost.failover(from: url, after: $0) }
            }
            // No network at all: the downloaded copy is the only way on.
            if twin == nil, connectivity, usesOfflineQueue {
                handleConnectivityItemFailure(track: track, generation: generation)
                return
            }
            AudioSpectrum.shared.beginPreparing()
            let resumeAt = progress > 1 ? progress : 0
            zzTrace("itemFailure resumeAt=\(resumeAt) error=\(error.map(GoCoRunLog.describe) ?? "-")")
            itemRetryTask?.cancel()
            itemRetryTask = Task { [weak self] in
                guard let self, !Task.isCancelled, self.isPlaying,
                    generation == self.resolveGeneration
                else { return }
                if let twin {
                    _ = await self.loadResolvedURL(
                        track, url: twin, durationMS: durationMS, generation: generation,
                        resumeAt: resumeAt)
                } else {
                    await self.resolveAndLoad(
                        track, generation: generation, skipsLocalCopies: remoteURL == nil,
                        resumeAt: resumeAt)
                }
            }
        }

        private func releaseAudioCacheLease(_ leaseID: UUID) {
            Task {
                do {
                    try await AudioCache.shared.release(leaseID)
                } catch {
                    print("Audio cache could not release its playback lease: \(error)")
                }
            }
        }

        private func releaseCurrentPlaybackResources() {
            let cacheLease = audioCacheLease
            audioCacheLease = nil
            streamCache?.cancel()
            streamCache = nil
            if let cacheLease {
                releaseAudioCacheLease(cacheLease)
            }
            releaseOfflineLease()
        }

        private func displayLyrics(_ response: LyricResponse) {
            lyrics = LyricsParser.parse(response, track: currentTrack)
        }

        func selectLyricsSource(_ source: LyricsSource) async {
            guard let track = currentTrack else { return }
            lyricsLoad?.task.cancel()
            lyricsLoad = nil
            source.save(for: track.id)
            await loadLyrics(for: track, generation: resolveGeneration, userInitiated: true)
            scheduleLyricsResync()
        }

        func loadCurrentLyricsIfNeeded() async {
            guard lyrics == nil, let track = currentTrack else { return }
            await loadLyrics(for: track, generation: resolveGeneration)
        }

        private func loadLyrics(for track: Track, generation: Int, userInitiated: Bool = false)
            async
        {
            guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
            if let pending = lyricsLoad, pending.trackID == track.id,
                pending.generation == generation
            {
                await pending.task.value
                return
            }
            lyricsLoad?.task.cancel()
            lyricsLoadFailed = false
            // Owned by the player, so closing the lyric view does not cancel a
            // useful request. Startup and presentation share this same task.
            let requestID = UUID()
            lyricsRequestID = requestID
            let source = LyricsSource.saved(for: track.id)
            if lyrics == nil { lyricsSource = source }
            lyricsSourceLoading = true
            let task = Task {
                await fetchLyrics(
                    for: track, generation: generation, source: source, requestID: requestID,
                    userInitiated: userInitiated)
            }
            lyricsLoad = (track.id, generation, requestID, task)
            await task.value
            if lyricsLoad?.requestID == requestID {
                lyricsLoad = nil
            }
        }

        private func fetchLyrics(
            for track: Track, generation: Int, source: LyricsSource, requestID: UUID,
            userInitiated: Bool
        ) async {
            defer { if lyricsRequestID == requestID { lyricsSourceLoading = false } }
            let startedAt = Date()
            let trackPlatform = track.isGoCoLocal ? "local" : track.provider.rawValue
            let requestedSource = Self.telemetryLyricsSource(source)
            // Imported files have no platform lyric source. Read embedded tags
            // locally and never issue network requests or failure toasts.
            if track.isGoCoLocal {
                let embedded = await LocalEmbeddedLyricsLoader.load(for: track)
                guard !Task.isCancelled, lyricsRequestID == requestID,
                    generation == resolveGeneration, currentTrack?.id == track.id
                else { return }
                if let embedded {
                    GoCoRunLog.debug(.lyrics, "命中内嵌歌词 trackID=\(track.id)")
                    displayLyrics(embedded)
                    lyricsSource = source
                    resolvedLyricsSource = nil
                    updateLyricsCursor(at: livePlaybackTime)
                    emitTelemetryLyricsLoaded(
                        trackPlatform: trackPlatform,
                        requestedSource: requestedSource,
                        resolvedSource: "embedded",
                        outcome: "hit",
                        cacheHit: false,
                        wordTimed: Self.lyricsHaveWordTiming(lyrics),
                        hasTranslation: Self.lyricsHaveTranslation(lyrics),
                        userInitiated: userInitiated,
                        startedAt: startedAt
                    )
                } else {
                    GoCoRunLog.debug(.lyrics, "未找到内嵌歌词 trackID=\(track.id)")
                    lyrics = ParsedLyrics()
                    emitTelemetryLyricsLoaded(
                        trackPlatform: trackPlatform,
                        requestedSource: requestedSource,
                        resolvedSource: "none",
                        outcome: "miss",
                        cacheHit: false,
                        wordTimed: false,
                        hasTranslation: false,
                        userInitiated: userInitiated,
                        startedAt: startedAt
                    )
                }
                lyricsLoadFailed = false
                return
            }
            guard SponsorEntitlementManager.shared.canUsePlugins else { return }
            do {
                guard !usesOfflineQueue else { throw URLError(.notConnectedToInternet) }
                let cacheHit: Bool
                if source == .automatic {
                    cacheHit = await LyricsSelectionCache.shared.value(for: track) != nil
                } else {
                    cacheHit = false
                }
                let selection = try await AlternativeLyricsAPI.resolve(
                    track: track, source: source,
                    onUpdate: { [weak self] interim in
                        await MainActor.run {
                            guard let self, self.lyricsRequestID == requestID,
                                self.resolveGeneration == generation,
                                self.currentTrack?.id == track.id
                            else { return }
                            GoCoRunLog.debug(
                                .lyrics,
                                "更新临时歌词 trackID=\(track.id) requested=\(source.rawValue) resolved=\(interim.source.rawValue)"
                            )
                            self.displayLyrics(interim.response)
                            self.lyricsSource = source
                            self.resolvedLyricsSource = interim.source
                            self.updateLyricsCursor(at: self.livePlaybackTime)
                        }
                    })
                guard !Task.isCancelled, lyricsRequestID == requestID,
                    generation == resolveGeneration, currentTrack?.id == track.id
                else { return }
                GoCoRunLog.debug(
                    .lyrics,
                    "显示歌词 trackID=\(track.id) requested=\(source.rawValue) resolved=\(selection.source.rawValue)"
                )
                displayLyrics(selection.response)
                lyricsSource = source
                resolvedLyricsSource = selection.source
                updateLyricsCursor(at: livePlaybackTime)
                emitTelemetryLyricsLoaded(
                    trackPlatform: trackPlatform,
                    requestedSource: requestedSource,
                    resolvedSource: Self.telemetryLyricsSource(selection.source),
                    outcome: "hit",
                    cacheHit: cacheHit,
                    wordTimed: Self.lyricsHaveWordTiming(lyrics),
                    hasTranslation: Self.lyricsHaveTranslation(lyrics),
                    userInitiated: userInitiated,
                    startedAt: startedAt
                )
                if SettingsManager.shared.enableAudioCache
                    || DownloadManager.shared.isDownloaded(trackID: track.id)
                {
                    await QueuePrefetcher.keepPlaybackData(track: track)
                }
            } catch {
                guard !Task.isCancelled, lyricsRequestID == requestID,
                    generation == resolveGeneration, currentTrack?.id == track.id
                else { return }
                let isCancelledError =
                    error is CancellationError || (error as? URLError)?.code == .cancelled
                if !isCancelledError {
                    let isNoMatch = (error as? AlternativeLyricsAPI.Failure) == .noMatch
                    emitTelemetryLyricsLoaded(
                        trackPlatform: trackPlatform,
                        requestedSource: requestedSource,
                        resolvedSource: "none",
                        outcome: isNoMatch ? "miss" : "error",
                        cacheHit: false,
                        wordTimed: false,
                        hasTranslation: false,
                        userInitiated: userInitiated,
                        startedAt: startedAt
                    )
                }
                if (error as? AlternativeLyricsAPI.Failure) == .noMatch && !userInitiated {
                    GoCoRunLog.debug(
                        .lyrics,
                        "未匹配到歌词 trackID=\(track.id) source=\(source.rawValue) keptExisting=\(lyrics != nil)"
                    )
                } else {
                    GoCoRunLog.warning(
                        .lyrics,
                        "载入歌词失败 trackID=\(track.id) source=\(source.rawValue) keptExisting=\(lyrics != nil) reason=\(GoCoRunLog.describe(error))"
                    )
                }
                if (error as? AlternativeLyricsAPI.Failure) == .noMatch, lyrics == nil {
                    lyrics = ParsedLyrics()
                    lyricsLoadFailed = false
                } else {
                    lyricsLoadFailed = lyrics == nil
                }
                // Keep the displayed lyrics and their selection if a replacement fails.
                if lyrics != nil { lyricsSource.save(for: track.id) }
                if let message = source.failureToast(
                    for: error, userInitiated: userInitiated, keptLyrics: !(lyrics?.isEmpty ?? true)
                ) {
                    ToastCenter.shared.show(message)
                }
            }
        }

        // MARK: - Offline playback

        /// The signed-in account a quality switch started under.
        private var offlineAccountScope: String? { AccountStore.shared.offlineScope }
        private var usesOfflineQueue: Bool { networkState.isKnown && !networkState.connected }

        private func nextCandidates() -> [PlaybackQueueCandidate] {
            PlaybackQueuePlan.next(
                queue: activeQueue, currentIndex: currentIndex, inserted: playNextList,
                fm: fmUpcoming, isFM: isFMMode,
                repeatAll: repeatMode == .all && source.qishuiFeed == nil)
        }

        /// Everything the prefetch window depends on. `@Published` fires before
        /// the value lands, so the update itself waits for the next turn.
        private func observePrefetchInputs() {
            let player: [AnyPublisher<Void, Never>] = [
                $queue.map { _ in }.eraseToAnyPublisher(),
                $shuffledQueue.map { _ in }.eraseToAnyPublisher(),
                $shuffleEnabled.map { _ in }.eraseToAnyPublisher(),
                $playNextList.map { _ in }.eraseToAnyPublisher(),
                $currentIndex.map { _ in }.eraseToAnyPublisher(),
                $currentTrack.map { _ in }.eraseToAnyPublisher(),
                $fmUpcoming.map { _ in }.eraseToAnyPublisher(),
                $isFMMode.map { _ in }.eraseToAnyPublisher(),
                $repeatMode.map { _ in }.eraseToAnyPublisher(),
                $isPlaying.map { _ in }.eraseToAnyPublisher(),
                $isBuffering.map { _ in }.eraseToAnyPublisher(),
            ]
            let environment: [AnyPublisher<Void, Never>] = [
                DownloadManager.shared.$network.map { _ in }.eraseToAnyPublisher(),
                DownloadManager.shared.$jobs.map { _ in }.eraseToAnyPublisher(),
                SettingsManager.shared.$enableAudioCache.map { _ in }.eraseToAnyPublisher(),
                SettingsManager.shared.$audioQuality.map { _ in }.eraseToAnyPublisher(),
                SettingsManager.shared.$alwaysHighestAudioQuality.map { _ in }
                    .eraseToAnyPublisher(),
                PlaybackNetworkMonitor.shared.$kind.map { _ in }.eraseToAnyPublisher(),
                NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).map {
                    _ in
                }.eraseToAnyPublisher(),
            ]
            Publishers.MergeMany(player + environment)
                .sink { [weak self] _ in self?.scheduleUpdatePrefetch() }
                .store(in: &prefetchObservations)
        }

        private func scheduleUpdatePrefetch() {
            guard !prefetchUpdateScheduled else { return }
            prefetchUpdateScheduled = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.prefetchUpdateScheduled = false
                self.updatePrefetch()
            }
        }

        private func updatePrefetch() {
            guard isPlaying, !isBuffering, SettingsManager.shared.enableAudioCache,
                let current = currentTrack,
                QueuePrefetcher.permits(
                    network: networkState, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
            else {
                cancelQishuiPrefetch()
                queuePrefetcher.update(nil)
                return
            }
            if current.platformSong?.source.isBuiltIn == true
                && current.platformSong?.source == .qishui
            {
                queuePrefetcher.update(nil)
                guard let next = nextCandidates().first?.track.platformSong?.qishui?.trackID else {
                    cancelQishuiPrefetch()
                    return
                }
                let quality = SettingsManager.shared.preferredPlaybackQuality
                guard qishuiPrefetch?.trackID != next || qishuiPrefetch?.quality != quality else {
                    return
                }
                cancelQishuiPrefetch()
                qishuiPrefetch = (
                    next, quality,
                    Task {
                        _ = try? await QishuiMusicAPI.shared.playback(
                            trackID: next, quality: quality)
                    }
                )
                return
            }
            cancelQishuiPrefetch()
            guard !SettingsManager.shared.prefersHighestQuality else {
                queuePrefetcher.update(nil)
                return
            }
            let upcoming = PrefetchLimits().window(nextCandidates().map(\.track))
            guard !upcoming.isEmpty else {
                queuePrefetcher.update(nil)
                return
            }
            let pending = Set(DownloadManager.shared.pendingJobs.map(\.track.id))
            queuePrefetcher.update(
                .init(
                    currentTrackID: current.id, tracks: upcoming,
                    quality: SettingsManager.shared.preferredPlaybackQuality.rawValue,
                    pendingDownloadTrackIDs: pending))
        }

        private func cancelQishuiPrefetch() {
            qishuiPrefetch?.task.cancel()
            qishuiPrefetch = nil
        }

        /// A downloaded copy of the track. Online it must match the chosen quality
        /// or better; offline, any quality will do.
        private func acquireOfflineLease(
            for track: Track, generation: Int, reusing lease: OfflinePlaybackLease? = nil,
            anyQuality: Bool = false,
            preferredQuality: String? = nil
        ) async -> OfflinePlaybackLease? {
            var lease = lease
            if lease == nil {
                lease = try? await OfflineStore.shared.acquire(
                    accountScope: DownloadManager.scope, trackID: track.id,
                    preferredQuality: preferredQuality
                        ?? SettingsManager.shared.preferredPlaybackQuality.rawValue,
                    allowLowerQuality: anyQuality || SettingsManager.shared.prefersHighestQuality
                        || !networkState.connected)
            }
            guard let lease else { return nil }
            guard generation == resolveGeneration else {
                try? await OfflineStore.shared.release(lease)
                return nil
            }
            return lease
        }

        private func blockPlaybackForSponsor(reason: SponsorGateReason, generation: Int) {
            guard generation == resolveGeneration else { return }
            clearEngine()
            releaseCurrentPlaybackResources()
            isPlaying = false
            isBuffering = false
            pendingAutoAdvance = false
            advancingAfterFailure = false
            consecutiveFailures = 0
            NowPlayingManager.shared.updateElapsed(progress, rate: 0)
            ToastCenter.shared.show(SponsorPlaybackGate.blockedMessage(for: reason))
            SponsorEntitlementManager.shared.requestGateUI(reason)
        }

        private func playOfflineFile(
            _ lease: OfflinePlaybackLease, for track: Track, generation: Int,
            resumeAt: TimeInterval = 0
        ) async {
            if let reason = SponsorPlaybackGate.decision(
                isLocal: track.isGoCoLocal,
                isDownloadedOrOffline: true,
                canUsePlugins: SponsorEntitlementManager.shared.canUsePlugins,
                canPlayDownloadedPluginTracks: SponsorEntitlementManager.shared.canPlayDownloadedPluginTracks
            ) {
                try? await OfflineStore.shared.release(lease)
                blockPlaybackForSponsor(reason: reason, generation: generation)
                return
            }
            servedQishuiQualityOption = nil
            telemetryDeliveryMode = "offline"
            servedQuality = AudioQualityCheck.localLevel(
                url: lease.url, reported: lease.descriptor.identity.quality)
            _ = await installResolvedAsset(
                AVURLAsset(url: lease.url), for: track, generation: generation,
                durationMS: Int(lease.descriptor.duration * 1000),
                offlineLease: lease, resumeAt: resumeAt)
        }

        /// The stream died for lack of network. A download of the same song picks
        /// up where it stopped; otherwise the song is reported or skipped.
        private func handleConnectivityItemFailure(track: Track, generation: Int) {
            guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
            let position = max(progress, livePlaybackTime)
            resolveGeneration += 1
            let recovery = resolveGeneration
            itemRetryTask?.cancel()
            clearEngine()
            releaseCurrentPlaybackResources()
            itemRetryTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                if track.isGoCoLocal || SponsorEntitlementManager.shared.canPlayDownloadedPluginTracks,
                   let lease = await self.acquireOfflineLease(
                    for: track, generation: recovery, anyQuality: true)
                {
                    guard !Task.isCancelled, recovery == self.resolveGeneration else {
                        try? await OfflineStore.shared.release(lease)
                        return
                    }
                    await self.playOfflineFile(
                        lease, for: track, generation: recovery, resumeAt: position)
                    return
                }
                guard !Task.isCancelled, recovery == self.resolveGeneration else { return }
                self.unavailableOffline(
                    track, generation: recovery, autoAdvance: self.currentWasAdvanced && position < 0.5)
            }
        }

        private func releaseOfflineLease() {
            guard let lease = offlinePlaybackLease else { return }
            offlinePlaybackLease = nil
            Task { try? await OfflineStore.shared.release(lease) }
        }

        private func unavailableOffline(_ track: Track, generation: Int, autoAdvance: Bool? = nil) {
            guard generation == resolveGeneration else { return }
            if autoAdvance ?? currentWasAdvanced {
                advanceOffline(initialSkipped: 1, excludingFailedCurrent: true)
                return
            }
            clearEngine()
            releaseCurrentPlaybackResources()
            isPlaying = false
            isBuffering = false
            offlineIssue = .init(kind: .missingTrack, trackName: track.name)
            NowPlayingManager.shared.updateElapsed(progress, rate: 0)
        }

        func playNextAvailableOffline() {
            offlineIssue = nil
            advanceOffline()
        }

        /// Walks the upcoming list for the first song that is on this device.
        private func advanceOffline(initialSkipped: Int = 0, excludingFailedCurrent: Bool = false) {
            offlineScan?.cancel()
            let requestID = UUID()
            offlineScanID = requestID
            resolveGeneration += 1
            let generation = resolveGeneration
            var candidates = nextCandidates()
            if excludingFailedCurrent { candidates.removeAll { $0.origin == .queue(currentIndex) } }
            let blockedNonLocalCount: Int
            if !SponsorEntitlementManager.shared.canPlayDownloadedPluginTracks {
                let before = candidates.count
                candidates.removeAll { !$0.track.isGoCoLocal }
                blockedNonLocalCount = before - candidates.count
            } else {
                blockedNonLocalCount = 0
            }
            clearEngine()
            releaseCurrentPlaybackResources()
            isPlaying = false
            offlineScan = Task { [weak self] in
                guard let self, !Task.isCancelled, self.offlineScanID == requestID else { return }
                let selected = try? await OfflineQueueSelector.firstAvailable(
                    candidates,
                    quality: SettingsManager.shared.preferredPlaybackQuality.rawValue,
                    store: .shared,
                    isCached: { await self.isCachedForOffline($0) },
                    isImported: { await self.isImportedFile($0) })
                guard !Task.isCancelled, self.offlineScanID == requestID,
                    self.resolveGeneration == generation
                else {
                    if let lease = selected?.lease { try? await OfflineStore.shared.release(lease) }
                    return
                }
                self.offlineScan = nil
                guard let selected else {
                    self.pendingAutoAdvance = false
                    self.isBuffering = false
                    if blockedNonLocalCount > 0 {
                        self.offlineIssue = nil
                        NowPlayingManager.shared.updateElapsed(self.progress, rate: 0)
                        ToastCenter.shared.show(SponsorPlaybackGate.blockedMessage(for: .downloadedTrack))
                        SponsorEntitlementManager.shared.requestGateUI(.downloadedTrack)
                    } else {
                        self.offlineIssue = .init(kind: .emptyQueue, trackName: nil)
                        NowPlayingManager.shared.updateElapsed(self.progress, rate: 0)
                    }
                    return
                }
                // The queue may have been edited while the scan ran.
                guard self.stillHolds(selected.candidate) else {
                    if let lease = selected.lease { try? await OfflineStore.shared.release(lease) }
                    self.advanceOffline(
                        initialSkipped: initialSkipped,
                        excludingFailedCurrent: excludingFailedCurrent)
                    return
                }
                switch selected.candidate.origin {
                case .inserted(let index): self.playNextList.removeSubrange(0...index)
                case .queue(let index):
                    if !self.playNextList.isEmpty { self.playNextList.removeAll() }
                    self.currentIndex = index
                case .fm(let index): self.fmUpcoming.removeSubrange(0...index)
                }
                let skipped = initialSkipped + selected.skipped
                self.pendingAutoAdvance = true
                self.startPlaying(selected.candidate.track, localLease: selected.lease)
                if skipped > 0 {
                    ToastCenter.shared.show(String(localized: "已跳过 \(skipped) 首未下载歌曲"))
                }
            }
        }

        /// Whether the song cache can play the track without the network.
        private func isCachedForOffline(_ trackID: Int) async -> Bool {
            guard SettingsManager.shared.enableAudioCache else { return false }
            return (try? await AudioCache.shared.fallbackEntry(for: trackID)) != nil
        }

        private func stillHolds(_ candidate: PlaybackQueueCandidate) -> Bool {
            switch candidate.origin {
            case .inserted(let index):
                return playNextList.indices.contains(index)
                    && playNextList[index].id == candidate.track.id
            case .queue(let index):
                return activeQueue.indices.contains(index)
                    && activeQueue[index].id == candidate.track.id
            case .fm(let index):
                return fmUpcoming.indices.contains(index)
                    && fmUpcoming[index].id == candidate.track.id
            }
        }

        // MARK: - Scrobble

        private func samplePlaybackReporting() {
            guard !isScrubbing, pendingSeek == nil else { return }
            samplePlaybackReporting(
                position: engine.currentPlaybackTime ?? progress,
                advancing: isPlaying && !isBuffering && engine.state == .playing)
        }

        private func samplePlaybackReporting(position: TimeInterval, advancing: Bool) {
            kugouReporter.sample(position: position, advancing: advancing)
            cloudHistoryReporter.sample(position: position, advancing: advancing)
            localHistory.sample(position: position, advancing: advancing)
        }

        private func scrobbleStartIfNeeded() {
            guard let track = currentTrack else { return }
            localHistory.begin(track)
            if !isTrial {
                cloudHistoryReporter.begin(
                    track, position: engine.currentPlaybackTime ?? progress, quality: servedQuality)
            }
            kugouReporter.begin(track: track, position: engine.currentPlaybackTime ?? progress)
            guard historySession == nil else { return }
            let sourceID = source.sourceID > 0 ? source.sourceID : track.album.id
            historySession = historyReporter.start(
                trackID: track.id, sourceID: sourceID,
                duration: track.duration, quality: servedQuality, fee: track.fee,
                bitrate: reportingBitrate)
        }

        private func scrobbleIfNeeded(completed: Bool) {
            emitTelemetryPlaybackCompleteIfNeeded(completed: completed)
            cloudHistoryReporter.finish(
                position: engine.currentPlaybackTime ?? progress, progress: progress,
                duration: duration, completed: completed)
            localHistory.finish()
            if source.qishuiFeed != nil {
                qishuiContinuation.record(currentTrack, position: progress)
            }
            kugouReporter.finish(
                position: engine.currentPlaybackTime ?? progress, completed: completed)
            guard let session = historySession, !scrobbled else { return }
            scrobbled = true
            historyReporter.finish(
                session, playbackTime: progress, duration: duration, completed: completed)
        }

        // MARK: - Telemetry helpers

        private struct TelemetryFallbackError: LocalizedError {
            let message: String
            var errorDescription: String? { message }
        }

        private func resetTelemetryTrackState(preservingSource: Bool) {
            telemetryTrackStarted = false
            telemetryTrackCompleted = false
            telemetryPlayAccumulated = 0
            telemetryPlaySegmentStart = nil
            telemetryAutoUpgraded = false
            telemetryRetryCount = 0
            telemetryLastError = nil
            if !preservingSource {
                telemetryDeliveryMode = "stream_official"
            }
        }

        private func updateTelemetryPlayTimer(isPlaying: Bool) {
            guard telemetryTrackStarted, !telemetryTrackCompleted else { return }
            if isPlaying {
                if telemetryPlaySegmentStart == nil {
                    telemetryPlaySegmentStart = Date()
                }
            } else if let started = telemetryPlaySegmentStart {
                telemetryPlayAccumulated += max(0, Date().timeIntervalSince(started))
                telemetryPlaySegmentStart = nil
            }
        }

        private func telemetryPluginInfo(for track: Track, unblockSourceID: AudioSourceID?) -> (
            pluginID: String?, origin: String
        ) {
            if let unblockSourceID {
                if let owner = PluginManager.shared.owner(ofSource: unblockSourceID.rawValue) {
                    return (owner.id, TelemetryPluginOriginHelper.origin(for: owner.origin))
                }
                if unblockSourceID == .custom {
                    return (nil, "custom")
                }
                if let provider = MusicProvider(rawValue: unblockSourceID.rawValue),
                    let desc = PluginSourceDirectory.shared.descriptor(for: provider)
                {
                    return (
                        desc.pluginID,
                        TelemetryPluginOriginHelper.pluginOrigin(forPluginID: desc.pluginID)
                    )
                }
                return (nil, "none")
            }
            if track.isGoCoLocal {
                return (nil, "none")
            }
            let provider = track.provider
            if let desc = PluginSourceDirectory.shared.descriptor(for: provider) {
                return (
                    desc.pluginID,
                    TelemetryPluginOriginHelper.pluginOrigin(forPluginID: desc.pluginID)
                )
            }
            if let owner = PluginManager.shared.owner(ofSource: provider.rawValue) {
                return (owner.id, TelemetryPluginOriginHelper.origin(for: owner.origin))
            }
            return (nil, "none")
        }

        private static func telemetryDeliveryMode(forUnblock sourceID: AudioSourceID) -> String {
            if sourceID == .custom || sourceID.platform != nil {
                return "stream_unblock"
            }
            if PluginManager.shared.owner(ofSource: sourceID.rawValue) != nil
                || PluginSourceDirectory.shared.audioSourceName(sourceID.rawValue) != nil
            {
                return "stream_plugin_proxy"
            }
            return "stream_unblock"
        }

        private func emitTelemetryPlaybackStartIfNeeded() {
            guard !telemetryTrackStarted, let track = currentTrack else { return }
            telemetryTrackStarted = true
            telemetryTrackCompleted = false
            if isPlaying {
                telemetryPlaySegmentStart = Date()
            }
            let plugin = telemetryPluginInfo(for: track, unblockSourceID: currentUnblockSourceID)
            var properties: [String: TelemetryValue] = [
                "source_platform": .string(track.isGoCoLocal ? "local" : track.provider.rawValue),
                "delivery_mode": .string(telemetryDeliveryMode),
                "plugin_origin": .string(plugin.origin),
                "requested_quality": .string(
                    SettingsManager.shared.preferredPlaybackQuality.rawValue),
                "is_trial": .bool(isTrial),
            ]
            if let unblockID = currentUnblockSourceID?.rawValue, !unblockID.isEmpty {
                properties["unblock_source"] = .string(unblockID)
            }
            if let pluginID = plugin.pluginID, !pluginID.isEmpty {
                properties["plugin_id"] = .string(pluginID)
            }
            if let servedQuality, !servedQuality.isEmpty {
                properties["served_quality"] = .string(servedQuality)
            }
            TelemetryManager.shared.track(.playbackStart, properties: properties)
        }

        private func emitTelemetryPlaybackCompleteIfNeeded(completed: Bool) {
            guard telemetryTrackStarted, !telemetryTrackCompleted, let track = currentTrack else {
                return
            }
            telemetryTrackCompleted = true
            var played = telemetryPlayAccumulated
            if let started = telemetryPlaySegmentStart {
                played += max(0, Date().timeIntervalSince(started))
                telemetryPlaySegmentStart = nil
            }
            telemetryPlayAccumulated = played
            var properties: [String: TelemetryValue] = [
                "source_platform": .string(track.isGoCoLocal ? "local" : track.provider.rawValue),
                "delivery_mode": .string(telemetryDeliveryMode),
                "completed": .bool(completed),
                "duration_bucket": .string(
                    TelemetryBuckets.duration(ms: Int((max(0, played) * 1_000).rounded()))),
                "auto_upgraded": .bool(telemetryAutoUpgraded),
            ]
            if let servedQuality, !servedQuality.isEmpty {
                properties["served_quality"] = .string(servedQuality)
            }
            TelemetryManager.shared.track(.playbackComplete, properties: properties)
        }

        private func emitTelemetryPlaybackError(for track: Track, error: Error?, isTerminal: Bool) {
            let plugin = telemetryPluginInfo(for: track, unblockSourceID: currentUnblockSourceID)
            var properties: [String: TelemetryValue] = [
                "source_platform": .string(track.isGoCoLocal ? "local" : track.provider.rawValue),
                "delivery_mode": .string(telemetryDeliveryMode),
                "plugin_origin": .string(plugin.origin),
                "error_category": .string(TelemetryErrorClassifier.classifyPlayback(error)),
                "is_terminal": .bool(isTerminal),
                "retry_count": .int(max(0, telemetryRetryCount)),
            ]
            if let unblockID = currentUnblockSourceID?.rawValue, !unblockID.isEmpty {
                properties["unblock_source"] = .string(unblockID)
            }
            if let pluginID = plugin.pluginID, !pluginID.isEmpty {
                properties["plugin_id"] = .string(pluginID)
            }
            TelemetryManager.shared.track(.playbackError, properties: properties)
        }

        private func emitTelemetryLyricsLoaded(
            trackPlatform: String,
            requestedSource: String,
            resolvedSource: String,
            outcome: String,
            cacheHit: Bool,
            wordTimed: Bool,
            hasTranslation: Bool,
            userInitiated: Bool,
            startedAt: Date
        ) {
            TelemetryManager.shared.track(
                .lyricsLoaded,
                properties: [
                    "track_platform": .string(trackPlatform),
                    "requested_source": .string(requestedSource),
                    "resolved_source": .string(resolvedSource),
                    "outcome": .string(outcome),
                    "cache_hit": .bool(cacheHit),
                    "word_timed": .bool(wordTimed),
                    "has_translation": .bool(hasTranslation),
                    "user_initiated": .bool(userInitiated),
                    "latency_bucket": .string(
                        TelemetryBuckets.latency(ms: GoCoRunLog.elapsedMS(since: startedAt))),
                ])
        }

        private static func telemetryLyricsSource(_ source: LyricsSource) -> String {
            switch source {
            case .automatic: return "automatic"
            case .amll: return "amll"
            case .netease: return "netease"
            case .qqMusic: return "qq"
            case .kugou: return "kugou"
            case .qishui: return "qishui"
            case .bodian: return "bodian"
            case .lrclib: return "lrclib"
            default: return "plugin"
            }
        }

        private static func lyricsHaveWordTiming(_ parsed: ParsedLyrics?) -> Bool {
            parsed?.lines.contains(where: { $0.words?.isEmpty == false }) == true
        }

        private static func lyricsHaveTranslation(_ parsed: ParsedLyrics?) -> Bool {
            parsed?.lines.contains(where: { $0.translation?.isEmpty == false }) == true
        }

        // MARK: - Shuffle helpers

        private func reshuffle(keeping first: Track) {
            var rest = queue
            if let index = rest.firstIndex(where: { $0.id == first.id }) { rest.remove(at: index) }
            rest.shuffle()
            shuffledQueue = [first] + rest
        }

        // MARK: - Persistence

        private static let recentContextsLimit = 6

        private func recordRecent(_ context: PlayContext) {
            recentContexts.removeAll { $0 == context }
            recentContexts.insert(context, at: 0)
            if recentContexts.count > Self.recentContextsLimit {
                recentContexts.removeLast(recentContexts.count - Self.recentContextsLimit)
            }
        }

        /// Reloads a place from the recents list and starts playing it again.
        func play(context: PlayContext) {
            // Personal FM is a stream, not a fixed list — restart it in place.
            guard context.kind != .fm else { return startFM() }
            Task {
                do {
                    guard let resolved = try await resolve(context) else { return }
                    play(tracks: resolved.tracks, source: resolved.source, context: context)
                } catch {
                    ToastCenter.shared.show(error.localizedDescription)
                }
            }
        }

        func resolve(_ context: PlayContext) async throws -> (tracks: [Track], source: PlaySource)?
        {
            try await OfflineContextResolver.resolve(context, offline: usesOfflineQueue) {
                try await resolveOnline(context)
            }
        }

        private func resolveOnline(_ context: PlayContext) async throws -> (
            tracks: [Track], source: PlaySource
        )? {
            switch context.kind {
            case .fm:
                return nil
            case .album:
                return (try await NeteaseAPI.album(id: context.id).songs, .album(context.id))
            case .artist:
                return (try await NeteaseAPI.artist(id: context.id).hotSongs, .artist(context.id))
            case .daily:
                return (try await NeteaseAPI.dailyRecommendSongs(), .daily)
            case .cloud:
                let songs = try await NeteaseAPI.cloudSongs().data?.compactMap(\.simpleSong) ?? []
                return (songs, .cloud)
            case .recents:
                await LocalPlaybackHistory.shared.load()
                let local = LocalPlaybackHistory.shared.tracks
                if !local.isEmpty { return (local, .none) }
                if MusicProviderContext.shared.current.isBuiltIn
                    && MusicProviderContext.shared.current == .qishui
                {
                    return (try await NeteaseAPI.recentSongs().map(\.song), .none)
                }
                guard let uid = AccountStore.shared.profile?.userId else { return nil }
                return (try await NeteaseAPI.playRecords(uid: uid, week: false).map(\.song), .none)
            case .heartbeat:
                // Regenerated from a fresh seed, the same way the Home card does it.
                guard let liked = AccountStore.shared.likedSongsPlaylist,
                    let seed = AccountStore.shared.likedTrackIDs.randomElement()
                else { return nil }
                let tracks = try await NeteaseAPI.intelligenceList(
                    songID: seed, playlistID: liked.id)
                return (tracks, .playlist(liked.id))
            case .playlist:
                let response = try await NeteaseAPI.playlistDetail(id: context.id)
                if response.playlist.qishuiFeed != nil {
                    return (response.playlist.tracks, response.playlist.playSource)
                }
                var tracks = response.playlist.tracks
                // /v6/playlist/detail only carries the first page of tracks.
                let remaining = response.playlist.trackIds.map(\.id).dropFirst(tracks.count)
                for chunk in stride(from: 0, to: remaining.count, by: 500)
                    .map({ Array(remaining.dropFirst($0).prefix(500)) })
                {
                    guard let more = try? await NeteaseAPI.songDetails(ids: chunk) else { break }
                    tracks += more.songs
                }
                return (tracks, .playlist(context.id))
            }
        }

        var playbackSession: PlaybackSession? {
            guard let currentTrack else { return nil }
            return PlaybackSession(
                accountID: playbackAccountID, queue: queue, orderedQueue: activeQueue,
                currentIndex: currentIndex, currentTrack: currentTrack, playNext: playNextList,
                source: source, repeatMode: repeatMode.rawValue, shuffled: shuffleEnabled,
                automaticOrder: false, isFM: isFMMode, progress: progress)
        }

        func resume(_ session: PlaybackSession) throws {
            let accountID = AccountStore.shared.authenticatedAccountID
            try session.validateAccess(accountID: accountID)
            scrobbleIfNeeded(completed: false)
            pause()
            applyPlaybackSession(session)
            startPlaying(session.currentTrack, resumeAt: session.progress)
        }

        private func applyPlaybackSession(_ session: PlaybackSession) {
            // Materialize a Mac AutoMix order on iOS, which has no AutoMix engine.
            queue = session.automaticOrder ? session.orderedQueue : session.queue
            shuffledQueue = session.shuffled ? session.orderedQueue : []
            shuffleEnabled = session.shuffled
            currentIndex = session.currentIndex
            currentTrack = session.currentTrack
            playbackAccountID = session.accountID
            playNextList = session.playNext
            qishuiContinuation.reset()
            qishuiFeedDrained = false
            source = PlatformMusicAPI.shared.restoredPlaySource(session.source)
            if let mode = RepeatMode(rawValue: session.repeatMode) { repeatMode = mode }
            isFMMode = session.isFM
            fmUpcoming = []
            progress = session.progress
            duration = session.currentTrack.duration
            scrobbled = true
            resetTelemetryTrackState(preservingSource: false)
        }

        func checkpointPlayback() {
            samplePlaybackReporting()
            persistState()
        }

        func finishPlaybackReporting() async {
            pause()
            kugouReporter.finish(position: engine.currentPlaybackTime ?? progress, completed: false)
            await kugouReporter.waitForPendingSubmissions(timeout: 3)
        }

        func suspendForAccountChange() {
            cloudHistoryReporter.finish()
            localHistory.finish()
            resolveGeneration += 1
            trackResolution?.task.cancel()
            trackResolution = nil
            itemRetryTask?.cancel()
            itemRetryTask = nil
            cancelQishuiPrefetch()
            scrobbled = true
            resetTelemetryTrackState(preservingSource: false)
            pause()
            clearEngine()
            releaseCurrentPlaybackResources()
        }

        func resetForMusicAccountChange() {
            suspendForAccountChange()
            qishuiContinuation.reset()
            qishuiFeedDrained = false
            queue = []
            shuffledQueue = []
            playNextList = []
            currentTrack = nil
            currentIndex = -1
            recentContexts = []
            source = .none
            fmUpcoming = []
            progress = 0
            duration = 0
            isPlaying = false
            isBuffering = false
            isFMMode = false
            showNowPlaying = false
            audioQualityBadgeState = nil
            lyricsLoad?.task.cancel()
            lyricsLoad = nil
            lyricsRequestID = UUID()
            lyrics = nil
            lyricsSourceLoading = false
            persistState()
            NowPlayingManager.shared.clear()
        }

        private func persistState() {
            lastPlaybackCheckpoint = .now
            let state = PlaybackState(
                session: playbackSession, recentContexts: recentContexts,
                audioQualityBadge: audioQualityBadgeState)
            PlaybackStateStorage.save(state, to: Self.stateFileURL)
        }

        private func restoreState() {
            guard let data = try? Data(contentsOf: Self.stateFileURL),
                let state = try? JSONDecoder().decode(PlaybackState.self, from: data)
            else { return }
            // Recents outlive the queue: restore them before bailing out on an
            // empty queue, or the next played track persists an empty list over
            // them and the Dock menu loses its history for good.
            recentContexts = Array((state.recentContexts ?? []).prefix(Self.recentContextsLimit))
            if let session = state.session {
                do {
                    try session.validate()
                    session.queue.forEach { PlatformMusicAPI.shared.restore($0) }
                    applyPlaybackSession(session)
                    audioQualityBadgeState = state.audioQualityBadge
                    NowPlayingManager.shared.updateMetadata(
                        for: session.currentTrack, duration: duration)
                } catch { ToastCenter.shared.show(error.localizedDescription) }
                return
            }
            guard MusicProviderContext.shared.current.isBuiltInNetease, let legacy = state.legacy,
                !legacy.queue.isEmpty
            else { return }
            queue = legacy.queue
            shuffleEnabled = legacy.shuffle
            if shuffleEnabled {
                shuffledQueue = queue.shuffled()
            }
            if let id = legacy.currentID,
                let idx = activeQueue.firstIndex(where: { $0.id == id })
            {
                currentIndex = idx
                currentTrack = activeQueue[idx]
                duration = activeQueue[idx].duration
                NowPlayingManager.shared.updateMetadata(for: activeQueue[idx], duration: duration)
            }
        }

        private static var stateFileURL: URL {
            // GoCoPaths.applicationSupport already carries the product namespace
            // (GoCo or GoCo Dev), keeping each app's queue and progress
            // in its own sandbox folder.
            let support = GoCoPaths.applicationSupport
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            return support.appendingPathComponent("player-state.json")
        }
    }
#endif

#if os(iOS)
    import os
    private let zzLog = Logger(subsystem: "com.iodevo.goco", category: "seek")
    func zzTrace(_ m: String) {
        zzLog.notice("ZZ \(m, privacy: .public)")
        GoCoRunLog.debug(.playback, m)
    }
#endif
