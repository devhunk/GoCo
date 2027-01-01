// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX a41ea0e1 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
#if os(iOS) || GOCO_STREAMING_TESTS
@preconcurrency import AVFoundation

enum AudioPlaybackState: Equatable { case idle, loading, paused, playing }

/// A seek the player could not finish. Reported through `onFailure` — the same
/// channel a player error uses — so the service reloads the item instead of
/// leaving the deck muted and stuck in `.loading` forever.
enum AudioPlaybackDeckError: LocalizedError, Equatable {
    /// The player accepted the seek but never started rendering again.
    case seekTimedOut
    /// The player stopped or failed while the seek was in flight.
    case seekInterrupted

    var errorDescription: String? {
        switch self {
        case .seekTimedOut: return String(localized: "播放器没有响应，正在重新加载")
        case .seekInterrupted: return String(localized: "播放已中断，正在重新加载")
        }
    }
}

/// The playback surface `AudioPlaybackDeck` drives. `AudioPlayer` is the only
/// production conformer; a test substitutes one whose seek never settles, which
/// is the failure this deck has to survive without audio hardware.
protocol AudioPlaybackDeckPlayer: AnyObject {
    var delegate: AudioPlayerDelegate? { get set }
    var volume: Float { get set }
    var rate: Float { get set }
    var state: AudioPlayerState { get }
    var isSeeking: Bool { get }
    var progress: Double { get }
    var exactDuration: Double { get }
    func play(url: URL)
    func resume()
    func pause()
    func seek(to time: Double)
    func stopPlayback()
    func addSampleFilter(named name: String, filter: @escaping FilterCallback)
}

extension AudioPlayer: AudioPlaybackDeckPlayer {
    /// `stop(clearQueue:)` has a default argument, which cannot satisfy a
    /// parameterless protocol requirement.
    func stopPlayback() { stop() }

    func addSampleFilter(named name: String, filter: @escaping FilterCallback) {
        frameFiltering.add(entry: name, filter: filter)
    }
}

@MainActor
final class AudioPlaybackDeck: NSObject, @preconcurrency AudioPlayerDelegate {
    var onStateChanged: (() -> Void)?
    var onSeekCompleted: (() -> Void)?
    var onEnded: (() -> Void)?
    var onFailure: ((Error) -> Void)?

    private(set) var state: AudioPlaybackState = .idle
    private(set) var itemIdentifier: Int?
    private(set) var itemID: UUID?
    private(set) var error: Error?
    private(set) var channelCount: AVAudioChannelCount = 2
    private var player: (any AudioPlaybackDeckPlayer)?
    private var loadContinuation: CheckedContinuation<Bool, Never>?
    private var source: URL?
    private var finishedPosition: TimeInterval?
    private var currentEntryID: AudioEntryId?
    private var initialSeek: TimeInterval?
    private var isSeeking = false
    private var wantsPlayback = false
    private var playbackRate: Float = 1
    private var outputVolume: Float = 1
    /// Bounds how long a seek may stay in flight. A route change or a lost
    /// session can stop the player before it ever reports `.playing`, and the
    /// mute that covers a seek must not outlive it. Twelve seconds admits a
    /// buffered seek on a weak connection and is still short of the point where
    /// a user concludes the app has frozen.
    var seekTimeout: Duration = .seconds(12)
    /// A load that never starts leaves the deck in the same muted `.loading`
    /// state a stuck seek does, so it gets a (much more generous) bound too.
    /// A cold lossless stream on a slow link can legitimately buffer for a
    /// while; this is a last resort, not a buffering budget.
    var loadTimeout: Duration = .seconds(60)
    /// Test seam: builds the player for a load. Production leaves this nil.
    var playerFactory: ((AVAudioFormat?) -> any AudioPlaybackDeckPlayer)?
    private var seekTimeoutTask: Task<Void, Never>?
    /// Lets a timeout that already woke up notice it no longer owns the seek.
    private var seekGeneration = 0
    /// Set while `restartRendering()` cycles pause/resume: the `.paused` step is
    /// part of reopening the engine, not a state the user asked for.
    private var isRestartingRendering = false
    var httpDataSink: ((HTTPAudioDataChunk) -> Void)?
    var sampleSink: ((AVAudioPCMBuffer) -> Void)?

    var hasCurrentItem: Bool { itemID != nil }
    var sourceURL: URL? { source }
    var isReady: Bool { state == .playing || state == .paused }
    /// Whether a seek is still settling. The service must not reload an item on
    /// top of a seek the user just made; the deck's own bound covers that.
    var isSeekInFlight: Bool { isSeeking }
    var currentPlaybackTime: TimeInterval? {
        guard let player, !isSeeking, initialSeek == nil else { return nil }
        return finishedPosition ?? max(player.progress, 0)
    }
    func playbackDuration(referenceDuration: TimeInterval) -> TimeInterval? {
        Self.validatedDuration(player?.exactDuration, referenceDuration: referenceDuration)
    }

    /// Some external streams contain bogus packet/frame counts. Even a parser's
    /// "exact" duration must agree with the catalog before replacing its clock.
    /// Shorter media remains valid (for example a 30-second preview).
    static func validatedDuration(_ duration: TimeInterval?, referenceDuration: TimeInterval) -> TimeInterval? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        if referenceDuration.isFinite, referenceDuration > 0,
           duration > referenceDuration + max(30, referenceDuration * 0.2) {
            return nil
        }
        return duration
    }
    var rate: Float {
        get { state == .playing ? playbackRate : 0 }
        set {
            if newValue == 0 { pause() }
            else {
                playbackRate = newValue
                player?.rate = newValue
                play()
            }
        }
    }
    var volume: Float {
        get { outputVolume }
        set {
            outputVolume = newValue
            if isReady { player?.volume = newValue }
        }
    }

    deinit { seekTimeoutTask?.cancel() }

    func load(_ source: URL, identifier: Int? = nil,
              startAt: TimeInterval = 0, autoplay: Bool = false, bufferDuration: TimeInterval = 8) async -> Bool {
        clear()
        let id = UUID()
        itemID = id
        itemIdentifier = identifier
        self.source = source
        wantsPlayback = autoplay
        initialSeek = startAt > 0 ? startAt : nil
        isSeeking = true
        transition(to: .loading)
        let format = await AudioPlaybackFormat.load(from: source)
        guard itemID == id, !Task.isCancelled else { return false }
        let player: any AudioPlaybackDeckPlayer
        if let playerFactory {
            player = playerFactory(format)
        } else {
            player = AudioPlayer(
                configuration: AudioPlayerConfiguration(
                    bufferSizeInSeconds: max(bufferDuration, 8),
                    secondsRequiredToStartPlaying: 0.3, gracePeriodAfterSeekInSeconds: 0.1),
                outputFormat: format, httpDataSink: httpDataSink)
        }
        self.player = player
        channelCount = format?.channelCount ?? 2
        player.volume = 0
        player.delegate = self
        if let sampleSink {
            player.addSampleFilter(named: "goco.spectrum") { buffer, _ in sampleSink(buffer) }
        }
        return await withCheckedContinuation { continuation in
            loadContinuation = continuation
            scheduleTimeout(after: loadTimeout)
            player.play(url: source)
        }
    }

    func play() {
        wantsPlayback = true
        #if os(iOS)
        zzTrace("deck.play playerState=\(String(describing: player?.state)) progress=\(String(describing: player?.progress))")
        #endif
        if player?.state == .stopped { seek(to: 0) }
        player?.resume()
        // resume() can fail while the system audio session is unavailable.
        // Only report playing once the underlying player accepted the resume.
        if isReady, let player, player.state != .paused { transition(to: .playing) }
    }

    func play(atRate rate: Float) { self.rate = rate }

    func pause() {
        wantsPlayback = false
        // A muted seek keeps decoding until it can settle at the requested
        // sample, so a pause cannot simply resume the player here. A seek the
        // user is not waiting on a load for is ended outright — the player is
        // stopped before the volume returns, so nothing from the position being
        // left becomes audible. A seek that is still loading keeps waiting: its
        // `.playing` (or its bound) settles it paused and unmuted.
        guard !isSeeking else {
            if loadContinuation == nil { settleSeekAsPaused() }
            return
        }
        player?.pause()
        if hasCurrentItem { transition(to: .paused) }
    }

    func seek(to seconds: TimeInterval) {
        let target = max(seconds, 0)
        guard let player else {
            initialSeek = target > 0 ? target : nil
            return
        }
        isSeeking = true
        finishedPosition = nil
        player.volume = 0
        transition(to: .loading)
        // The mute above is only safe to hold while the seek is bounded.
        scheduleTimeout(after: seekTimeout)
        if player.state == .stopped, let source {
            initialSeek = target > 0 ? target : nil
            currentEntryID = nil
            player.play(url: source)
            return
        }
        player.seek(to: target)
        player.resume()
    }

    /// Re-opens the audio hardware after the system stopped it — an output
    /// route change, a media-services reset, an interruption — without losing
    /// the item or its position. `AudioPlayer` keeps its state across those
    /// events, so `play()` alone cannot restart it; cycling pause/resume
    /// reopens the engine and resumes the same read head.
    /// Returns whether the player accepted the restart.
    @discardableResult
    func restartRendering() -> Bool {
        guard let player, hasCurrentItem, state != .idle else { return false }
        // A seek in flight owns the mute and the position. Restarting hardware
        // underneath it would make audio from the position being left audible,
        // so let the seek's own bound settle it and retry afterwards.
        guard !isSeeking else { return false }
        switch player.state {
        case .stopped:
            // `play()` would restart a stopped player from zero, so seek back
            // to where the user was and let the normal seek path settle it.
            seek(to: finishedPosition ?? max(player.progress, 0))
            return true
        case .playing, .bufferring, .running, .paused:
            break
        case .ready, .error, .disposed:
            // The player itself is unusable; only a reload brings it back.
            return false
        }
        // The session itself is reactivated by the caller before this runs;
        // here the player just needs its hardware reopened.
        wantsPlayback = true
        isRestartingRendering = true
        player.pause()
        player.resume()
        isRestartingRendering = false
        guard player.state != .paused else {
            // The engine refused to reopen (no usable session). Stay paused so
            // the UI is honest, and let the play button retry the resume.
            wantsPlayback = false
            transition(to: .paused)
            return false
        }
        transition(to: .playing)
        return true
    }

    func clear() {
        cancelTimeout()
        itemID = nil
        itemIdentifier = nil
        source = nil
        finishedPosition = nil
        currentEntryID = nil
        player?.delegate = nil
        player?.stopPlayback()
        player = nil
        initialSeek = nil
        isSeeking = false
        wantsPlayback = false
        playbackRate = 1
        error = nil
        loadContinuation?.resume(returning: false)
        loadContinuation = nil
        transition(to: .idle)
    }

    private func transition(to newState: AudioPlaybackState) {
        guard state != newState else { return }
        state = newState
        onStateChanged?()
    }

    // MARK: - Player events
    //
    // Both the delegate callbacks and, in tests, a substituted player land
    // here, so the state machine has one implementation whatever drives it.

    func handlePlayerStartedPlaying(entryId: AudioEntryId) {
        currentEntryID = entryId
        guard let target = initialSeek else { return }
        initialSeek = nil
        guard target > 0 else { return }
        player?.seek(to: target)
    }

    func handlePlayerStateChange(to newState: AudioPlayerState,
                                 playerIsSeeking: Bool, playerState: AudioPlayerState) {
        switch newState {
        case .playing:
            guard initialSeek == nil, !playerIsSeeking, playerState == .playing else { return }
            completeSeek()
        case .bufferring, .running:
            transition(to: .loading)
        case .paused:
            // Only act on a pause the player is actually in: a notification
            // delivered late, after the deck already resumed it, must not pull
            // the deck back to `.paused`.
            guard playerState == .paused, !isRestartingRendering else { return }
            if isSeeking {
                // The player will not reach `.playing` for this seek, so end it
                // here rather than holding the mute until the timeout.
                resolveSeekWithoutPlaying(.seekInterrupted)
            } else {
                transition(to: .paused)
            }
        case .ready:
            break
        case .error:
            // raiseUnexpected sends the state before the concrete player error.
            // Keep the load/seek timeout armed until that callback arrives.
            break
        case .stopped, .disposed:
            if isSeeking { resolveSeekWithoutPlaying(.seekInterrupted) }
        }
    }

    func handlePlayerFinishedPlaying(entryId: AudioEntryId, stopReason: AudioPlayerStopReason, progress: Double) {
        #if os(iOS)
        zzTrace("deck.didFinish reason=\(stopReason) progress=\(progress) entryMatch=\(currentEntryID == entryId)")
        #endif
        guard currentEntryID == entryId, stopReason == .eof else { return }
        cancelTimeout()
        finishedPosition = progress
        isSeeking = false
        wantsPlayback = false
        player?.volume = outputVolume
        loadContinuation?.resume(returning: false)
        loadContinuation = nil
        transition(to: .paused)
        onEnded?()
    }

    func handlePlayerError(_ error: Error) {
        self.error = error
        cancelTimeout()
        isSeeking = false
        wantsPlayback = false
        // Stop the player before unmuting: it may still be rendering from the
        // position the seek was leaving.
        player?.pause()
        player?.volume = outputVolume
        transition(to: .paused)
        loadContinuation?.resume(returning: false)
        loadContinuation = nil
        onFailure?(error)
    }

    // MARK: - Seek settlement

    /// Ends a seek the player will not complete. A load that never started, or
    /// playback still being wanted, is a failure the service must act on;
    /// otherwise the user has already asked for pause and ending paused is the
    /// whole answer.
    private func resolveSeekWithoutPlaying(_ reason: AudioPlaybackDeckError) {
        guard isSeeking else { return }
        #if os(iOS)
        zzTrace("deck.seek stuck reason=\(reason) playerState=\(String(describing: player?.state)) wantsPlayback=\(wantsPlayback)")
        #endif
        if loadContinuation != nil || wantsPlayback {
            failSeek(reason)
        } else {
            settleSeekAsPaused()
        }
    }

    /// The player reached the sought position: unmute, settle into `.playing`
    /// or `.paused` (a pause may have arrived while the seek was in flight),
    /// and hand the result to anyone waiting.
    private func completeSeek() {
        cancelTimeout()
        let completedSeek = isSeeking
        isSeeking = false
        if !wantsPlayback { player?.pause() }
        player?.volume = outputVolume
        transition(to: wantsPlayback ? .playing : .paused)
        loadContinuation?.resume(returning: true)
        loadContinuation = nil
        if completedSeek { onSeekCompleted?() }
    }

    /// The player settled paused while a seek was in flight and will not reach
    /// `.playing` on its own. The item is still loaded, so the caller is told it
    /// is ready and playback sits paused and unmuted.
    private func settleSeekAsPaused() {
        guard isSeeking else { return }
        // A load waiting on its first start cannot be declared ready.
        guard loadContinuation == nil else {
            failSeek(.seekInterrupted)
            return
        }
        cancelTimeout()
        isSeeking = false
        wantsPlayback = false
        // Pause before unmuting: the player may still be mid-seek, and audio
        // from the position being left must never become audible.
        player?.pause()
        player?.volume = outputVolume
        transition(to: .paused)
    }

    /// Ends a seek the player cannot finish, through the same failure path as a
    /// player error, so the service reloads instead of showing a frozen clock.
    private func failSeek(_ error: AudioPlaybackDeckError) {
        guard isSeeking else { return }
        cancelTimeout()
        isSeeking = false
        wantsPlayback = false
        self.error = error
        // Stop the player before unmuting, for the same reason as above.
        player?.pause()
        player?.volume = outputVolume
        // A load waiting for its first `.playing` cannot finish either.
        loadContinuation?.resume(returning: false)
        loadContinuation = nil
        transition(to: .paused)
        onFailure?(error)
    }

    private func scheduleTimeout(after timeout: Duration) {
        cancelTimeout()
        seekGeneration &+= 1
        let generation = seekGeneration
        seekTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            // `cancel()` alone is not enough: a task that has already woken up
            // would otherwise act on a seek it no longer owns.
            guard !Task.isCancelled, let self,
                  generation == self.seekGeneration, self.isSeeking else { return }
            self.resolveSeekWithoutPlaying(.seekTimedOut)
        }
    }

    private func cancelTimeout() {
        seekTimeoutTask?.cancel()
        seekTimeoutTask = nil
        seekGeneration &+= 1
    }

    // MARK: - AudioPlayerDelegate
    //
    // Identity is checked here, before anything reaches the state machine, so
    // a player the deck already replaced cannot move it.

    private func isCurrent(_ player: AudioPlayer) -> Bool {
        guard let current = self.player else { return false }
        return (current as AnyObject) === player
    }

    func audioPlayerDidStartPlaying(player: AudioPlayer, with entryId: AudioEntryId) {
        guard isCurrent(player) else { return }
        handlePlayerStartedPlaying(entryId: entryId)
    }

    func audioPlayerStateChanged(player: AudioPlayer,
                                 with newState: AudioPlayerState, previous: AudioPlayerState) {
        guard isCurrent(player) else { return }
        handlePlayerStateChange(to: newState, playerIsSeeking: player.isSeeking, playerState: player.state)
    }

    func audioPlayerDidFinishPlaying(player: AudioPlayer, entryId: AudioEntryId,
                                     stopReason: AudioPlayerStopReason, progress: Double, duration: Double) {
        guard isCurrent(player) else { return }
        handlePlayerFinishedPlaying(entryId: entryId, stopReason: stopReason, progress: progress)
    }

    func audioPlayerUnexpectedError(player: AudioPlayer, error: AudioPlayerError) {
        guard isCurrent(player) else { return }
        handlePlayerError(error)
    }

    func audioPlayerDidFinishBuffering(player: AudioPlayer, with entryId: AudioEntryId) {}
    func audioPlayerDidCancel(player: AudioPlayer, queuedItems: [AudioEntryId]) {}
    func audioPlayerDidReadMetadata(player: AudioPlayer, metadata: [String: String]) {}
}

#endif
