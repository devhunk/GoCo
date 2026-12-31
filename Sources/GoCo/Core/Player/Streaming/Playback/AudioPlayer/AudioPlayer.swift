#if os(iOS) || GOCO_STREAMING_TESTS
//
//  Created by Dimitrios Chatzieleftheriou on 01/06/2020.
//  Copyright © 2020 Decimal. All rights reserved.
//

import AVFoundation
import CoreAudio

open class AudioPlayer {
    public weak var delegate: AudioPlayerDelegate?

    public var muted: Bool {
        get { playerContext.muted.value }
        set { playerContext.muted.write { $0 = newValue } }
    }

    /// The volume of the audio
    ///
    /// Defaults to 1.0. Valid ranges are 0.0 to 1.0
    /// The value is restricted from 0.0 to 1.0
    public var volume: Float {
        get { audioEngine.mainMixerNode.outputVolume }
        set { audioEngine.mainMixerNode.outputVolume = min(1.0, max(0.0, newValue)) }
    }

    /// The playback rate of the player.
    ///
    /// The default value is 1.0. Valid ranges are 1/32 to 32.0
    ///
    /// **NOTE:** Setting this to a value of more than `1.0` while playing a live broadcast stream would
    /// result in the audio being exhausted before it could fetch new data.
    public var rate: Float {
        get { rateNode.rate }
        set { rateNode.rate = newValue }
    }

    /// The player's current state.
    public var state: AudioPlayerState {
        playerContext.state.value
    }

    /// Indicates the reason that the player stopped.
    public var stopReason: AudioPlayerStopReason {
        playerContext.stopReason.value
    }

    /// The duration of the audio, in seconds.
    ///
    /// **NOTE** In live audio playback this will be `0.0`
    ///
    /// - Returns: A `Double` value indicating the total duration.
    public var duration: Double {
        guard playerContext.internalState != .pendingNext else { return 0 }
        playerContext.entriesLock.lock()
        let playingEntry = playerContext.audioPlayingEntry
        playerContext.entriesLock.unlock()
        guard let entry = playingEntry else { return 0 }

        let entryDuration = entry.duration()
        let progress = self.progress
        if entryDuration < progress, entryDuration > 0 {
            return progress
        }
        return entryDuration
    }

    /// Duration derived from valid frame or packet counts, without bitrate estimates.
    /// Returns zero until the stream supplies an exact duration.
    public var exactDuration: Double {
        guard playerContext.internalState != .pendingNext else { return 0 }
        playerContext.entriesLock.lock()
        let entry = playerContext.audioPlayingEntry
        playerContext.entriesLock.unlock()
        return entry?.duration(allowEstimate: false) ?? 0
    }

    /// The progress of the audio playback, in seconds.
    public var progress: Double {
        guard playerContext.internalState != .pendingNext else { return 0 }
        playerContext.entriesLock.lock()
        let playingEntry = playerContext.audioPlayingEntry
        playerContext.entriesLock.unlock()
        guard let entry = playingEntry else { return 0 }
        entry.seekRequest.lock.lock()
        let seekRequested = entry.seekRequest.requested
        let seekTime = entry.seekRequest.time
        entry.seekRequest.lock.unlock()
        if seekRequested {
            return seekTime
        }
        return entry.progress
    }

    /// The number of audio frames that have been played
    /// True until the source has been repositioned and decoded audio is ready.
    public var isSeeking: Bool {
        playerContext.entriesLock.lock()
        let entry = playerContext.audioPlayingEntry
        playerContext.entriesLock.unlock()
        let requested = entry?.seekRequest.lock.withLock { entry?.seekRequest.requested ?? false } ?? false
        return requested || playerContext.internalState == .waitingForDataAfterSeek
    }

    public var renderingAlgorithm: AVAudio3DMixingRenderingAlgorithm {
        get { audioEngine.mainMixerNode.renderingAlgorithm }
        set { audioEngine.mainMixerNode.renderingAlgorithm = newValue }
    }

    public var framesPlayed: Int {
        guard playerContext.internalState != .pendingNext else { return 0 }
        playerContext.entriesLock.lock()
        let playingEntry = playerContext.audioPlayingEntry
        playerContext.entriesLock.unlock()
        guard let entry = playingEntry else { return 0 }
        return entry.framesPlayed
    }

    public private(set) var customAttachedNodes = [AVAudioNode]()

    /// The current configuration of the player.
    public let configuration: AudioPlayerConfiguration

    /// A Boolean value that indicates whether the audio engine is running.
    /// `true` if the engine is running, otherwise, `false`
    public var isEngineRunning: Bool { audioEngine.isRunning }

    /// The `AVAudioMixerNode` as created by the underlying audio engine
    public var mainMixerNode: AVAudioMixerNode {
        audioEngine.mainMixerNode
    }

    public var frameFiltering: FrameFiltering {
        frameFilterProcessor
    }

    /// An `AVAudioFormat` object for the canonical audio stream
    private var outputAudioFormat: AVAudioFormat = .init(commonFormat: .pcmFormatFloat32, sampleRate: 44100.0, channels: 2, interleaved: true)!

    /// Keeps track of the player's state before being paused.
    private var stateBeforePaused: InternalState = .initial
    /// Tracks the entry suspended by `pause()` so `resume()` wakes the same entry.
    private weak var pausedEntry: AudioEntry?

    /// The underlying `AVAudioEngine` object
    private let audioEngine: AVAudioEngine
    private let playerUnitLock = UnfairLock()
    private var _player = AVAudioUnit()
    private var isPlayerUnitReady = false
    private var pendingStartResetBuffers: Bool?
    private var isDisposed = false
    /// An `AVAudioUnit` object that represents the audio player
    var player: AVAudioUnit {
        playerUnitLock.withLock { _player }
    }
    /// An `AVAudioUnitTimePitch` that controls the playback rate of the audio engine
    private let rateNode = AVAudioUnitTimePitch()

    /// An object representing the context of the audio render.
    /// Holds the audio buffer and in/out lists as required by the audio rendering
    private let rendererContext: AudioRendererContext
    /// An object representing the context of the player.
    /// Holds the player's state, current playing and reading entries.
    private let playerContext: AudioPlayerContext

    private let fileStreamProcessor: AudioFileStreamProcessor
    private let playerRenderProcessor: AudioPlayerRenderProcessor
    private let frameFilterProcessor: FrameFilterProcessor

    private let serializationQueue: DispatchQueue
    public let sourceQueue: DispatchQueue

    private let entryProvider: AudioEntryProviding

    var entriesQueue: PlayerQueueEntries

    public init(configuration: AudioPlayerConfiguration = .default, outputFormat: AVAudioFormat? = nil,
                httpDataSink: ((HTTPAudioDataChunk) -> Void)? = nil) {
        if let outputFormat { self.outputAudioFormat = outputFormat }
        self.configuration = configuration.normalizeValues()
        let engine = AVAudioEngine()
        audioEngine = engine
        rendererContext = AudioRendererContext(configuration: self.configuration, outputAudioFormat: outputAudioFormat)
        playerContext = AudioPlayerContext()
        entriesQueue = PlayerQueueEntries()

        serializationQueue = DispatchQueue(label: "streaming.core.queue", qos: .userInitiated)
        sourceQueue = DispatchQueue(label: "source.queue", qos: .default)

        entryProvider = AudioEntryProvider(
            networkingClient: NetworkingClient(httpDataSink: httpDataSink),
            underlyingQueue: sourceQueue,
            outputAudioFormat: outputAudioFormat
        )

        fileStreamProcessor = AudioFileStreamProcessor(
            playerContext: playerContext,
            rendererContext: rendererContext,
            outputAudioFormat: outputAudioFormat.basicStreamDescription
        )

        playerRenderProcessor = AudioPlayerRenderProcessor(
            playerContext: playerContext,
            rendererContext: rendererContext,
            outputAudioFormat: outputAudioFormat.basicStreamDescription
        )

        frameFilterProcessor = FrameFilterProcessor(
            mixerNodeProvider: {
                engine.mainMixerNode
            }
        )
        configPlayerContext()
        configPlayerNode()
        setupEngine()
    }

    deinit {
        // A quick track change can release this player right after a pass on
        // `sourceQueue` restarted its output. Stop every render path before
        // freeing the buffers the render callback reads.
        playerContext.setInternalState(to: .disposed)
        rendererContext.signalRenderWaiters()
        let unitToStop: AUAudioUnit? = playerUnitLock.withLock {
            isDisposed = true
            pendingStartResetBuffers = nil
            guard isPlayerUnitReady else { return nil }
            isPlayerUnitReady = false
            return _player.auAudioUnit as AUAudioUnit?
        }
        frameFilterProcessor.removeAll()
        audioEngine.stop()
        if let unit = unitToStop {
            unit.stopHardware()
            unit.deallocateRenderResources()
            unit.outputProvider = nil
        }
        let (readingEntry, playingEntry) = playerContext.entriesLock.withLock {
            let pair = (playerContext.audioReadingEntry, playerContext.audioPlayingEntry)
            playerContext.audioReadingEntry = nil
            playerContext.audioPlayingEntry = nil
            pausedEntry = nil
            return pair
        }
        readingEntry?.delegate = nil
        readingEntry?.close()
        playingEntry?.close()
        fileStreamProcessor.closeFileStreamIfNeeded()
        clearQueue()
        rendererContext.clean()
    }

    /// The output unit, or nil while it is not yet ready or disposed.
    private var outputUnit: AUAudioUnit? {
        playerUnitLock.withLock {
            guard isPlayerUnitReady, !isDisposed else { return nil }
            return _player.auAudioUnit as AUAudioUnit?
        }
    }

    // MARK: Public

    /// Starts the audio playback for the given URL
    ///
    /// - parameter url: A `URL` specifying the audio context to be played
    public func play(url: URL) {
        play(url: url, headers: [:])
    }

    /// Starts the audio playback for the given URL
    ///
    /// - parameter url: A `URL` specifying the audio context to be played.
    /// - parameter headers: A `Dictionary` specifying any additional headers to be pass to the network request.
    public func play(url: URL, headers: [String: String]) {
        let audioEntry = entryProvider.provideAudioEntry(url: url, headers: headers)
        play(audioEntry: audioEntry)
    }
    
    /// Starts the audio playback for the given URL
    ///
    /// - parameter url: A `URL` specifying the audio context to be played.
    /// - parameter httpMethod: A `String` specifying the HTTP method to use (e.g. "GET", "POST").
    /// - parameter httpBody: A "Data" specifying the HTTP request body, if any.
    /// - parameter headers: A `Dictionary` specifying any additional headers to be pass to the network request.
    public func play(url: URL, httpMethod: String?, httpBody: Data?, headers: [String: String]) {
        let audioEntry = entryProvider.provideAudioEntry(url: url, httpMethod: httpMethod, httpBody: httpBody, headers: headers)
        play(audioEntry: audioEntry)
    }

    /// Starts the audio playback for the supplied stream
    ///
    /// - parameter source: A `CoreAudioStreamSource` that will providing streaming data
    /// - parameter entryId: A `String` that provides a unique id for this item
    /// - parameter format: An `AVAudioFormat` the format of this audio source
    public func play(source: CoreAudioStreamSource, entryId: String, format: AVAudioFormat) {
        let audioEntry = AudioEntry(source: source, entryId: AudioEntryId(id: entryId), outputAudioFormat: format)
        play(audioEntry: audioEntry)
    }

    private func play(audioEntry: AudioEntry) {
        audioEntry.delegate = self

        serializationQueue.sync {
            clearQueue()
            playerContext.entriesLock.withLock { pausedEntry = nil }
            entriesQueue.enqueue(item: audioEntry, type: .upcoming)
            playerContext.setInternalState(to: .pendingNext)
            do {
                try self.startEngineIfNeeded()
            } catch {
                self.raiseUnexpected(error: .audioSystemError(.engineFailure))
            }
        }
        checkRenderWaitingAndNotifyIfNeeded()

        sourceQueue.async { [weak self] in
            guard let self = self else { return }
            self.processSource()
        }
    }

    public func playNextInQueue() {
        serializationQueue.sync {
            if entriesQueue.count(for: .upcoming) > 0 {
                playerContext.setInternalState(to: .pendingNext)
            }
            do {
                try self.startEngineIfNeeded()
            } catch {
                self.raiseUnexpected(error: .audioSystemError(.engineFailure))
            }
        }
        checkRenderWaitingAndNotifyIfNeeded()

        sourceQueue.async { [weak self] in
            guard let self = self else { return }
            self.processSource()
        }
    }

    /// Queues the specified URL
    ///
    /// - Parameter url: A `URL` specifying the audio content to be played.
    public func queue(url: URL) {
        queue(url: url, headers: [:])
    }

    /// Queues the specified URLs
    ///
    /// - Parameter url: A `URL` specifying the audio content to be played.
    public func queue(urls: [URL]) {
        queue(urls: urls, headers: [:])
    }

    public func queue(url: URL, after afterUrl: URL) {
        queue(url: url, headers: [:], after: afterUrl)
    }

    /// Queues the specified audio stream
    ///
    /// - parameter source: A `CoreAudioStreamSource` that will providing streaming data
    /// - parameter entryId: A `String` that provides a unique id for this item
    /// - parameter format: An `AVAudioFormat` the format of this audio source
    public func queue(source: CoreAudioStreamSource, entryId: String, format: AVAudioFormat) {
        let audioEntry = AudioEntry(source: source, entryId: AudioEntryId(id: entryId), outputAudioFormat: format)
        queue(audioEntry: audioEntry)
    }

    public func removeFromQueue(url: URL) {
        var shouldStop = false
        serializationQueue.sync {
            if let item = entriesQueue.items(type: .upcoming).first(where: { $0.id.id == url.absoluteString }) {
                entriesQueue.remove(item: item, type: .upcoming)

                let playingId = playerContext.entriesLock.withLock {
                    playerContext.audioPlayingEntry?.id.id
                }
                if playingId == item.id.id {
                    shouldStop = true
                }
            }
        }
        if shouldStop {
            stop(clearQueue: false)
        }
        checkRenderWaitingAndNotifyIfNeeded()
        sourceQueue.async { [weak self] in
            self?.processSource()
        }
    }

    /// Queues the specified URL
    ///
    /// - Parameter url: A `URL` specifying the audio content to be played.
    /// - parameter headers: A `Dictionary` specifying any additional headers to be pass to the network request.
    public func queue(url: URL, headers: [String: String], after afterUrl: URL? = nil) {
        let audioEntry = entryProvider.provideAudioEntry(url: url, headers: headers)
        queue(audioEntry: audioEntry, after: afterUrl)
    }

    /// Queues the specified URLs
    ///
    /// - Parameter url: A array of `URL`s specifying the audio content to be played.
    /// - parameter headers: A `Dictionary` specifying any additional headers to be pass to the network request.
    public func queue(urls: [URL], headers: [String: String]) {
        serializationQueue.sync {
            for url in urls {
                let audioEntry = entryProvider.provideAudioEntry(url: url, headers: headers)
                audioEntry.delegate = self
                entriesQueue.enqueue(item: audioEntry, type: .upcoming)
            }
        }
        checkRenderWaitingAndNotifyIfNeeded()
        sourceQueue.async { [weak self] in
            self?.processSource()
        }
    }

    private func queue(audioEntry: AudioEntry, after afterUrl: URL? = nil) {
        serializationQueue.sync {
            audioEntry.delegate = self
            if let afterUrl = afterUrl {
                if let afterUrlEntry = entriesQueue.items(type: .upcoming).first(where: { $0.id.id == afterUrl.absoluteString }) {
                    entriesQueue.insert(item: audioEntry, type: .upcoming, after: afterUrlEntry)
                }
            } else {
                entriesQueue.enqueue(item: audioEntry, type: .upcoming)
            }
        }
        checkRenderWaitingAndNotifyIfNeeded()
        sourceQueue.async { [weak self] in
            self?.processSource()
        }
    }

    /// Stops the audio playback
    public func stop(clearQueue: Bool = true) {
        guard playerContext.internalState != .stopped else { return }

        serializationQueue.sync {
            stopEngine(reason: .userAction)
        }
        checkRenderWaitingAndNotifyIfNeeded()
        sourceQueue.async { [weak self] in
            guard let self = self else { return }
            let (readingEntry, playingEntry) = self.playerContext.entriesLock.withLock {
                (self.playerContext.audioReadingEntry, self.playerContext.audioPlayingEntry)
            }
            readingEntry?.delegate = nil
            readingEntry?.close()
            if let playingEntry = playingEntry {
                self.processFinishPlaying(entry: playingEntry, with: nil)
            }

            if clearQueue {
                self.clearQueue()
            }
            self.playerContext.entriesLock.lock()
            self.playerContext.audioReadingEntry = nil
            self.playerContext.audioPlayingEntry = nil
            self.pausedEntry = nil
            self.playerContext.entriesLock.unlock()

            self.processSource()
        }
    }

    /// Pauses the audio playback
    public func pause() {
        var didPause = false
        serializationQueue.sync {
            guard playerContext.internalState != .paused, playerContext.internalState.contains(.running) else {
                return
            }
            didPause = true
            stateBeforePaused = playerContext.internalState
            playerContext.setInternalState(to: .paused)
            pauseEngine()
            let entryToSuspend = playerContext.entriesLock.withLock { () -> AudioEntry? in
                let target = playerContext.audioPlayingEntry ?? playerContext.audioReadingEntry
                pausedEntry = target
                return target
            }
            entryToSuspend?.suspend()
        }
        if didPause {
            sourceQueue.async { [weak self] in
                self?.processSource()
            }
        }
    }

    /// Resumes the audio playback, if previous paused
    public func resume() {
        guard playerContext.internalState == .paused else { return }
        serializationQueue.sync {
            guard playerContext.internalState == .paused else { return }
            do {
                #if os(iOS)
                // A suspended app may have lost its session while paused.
                try AVAudioSession.sharedInstance().setActive(true)
                #endif
                try startEngine()
            } catch {
                // Keep .paused so another resume can retry when hardware is available.
                StreamingLogger.debug("resuming audio engine failed: %@", category: .generic, args: error.localizedDescription)
                return
            }
            playerContext.setInternalState(to: stateBeforePaused)
            let entryToResume = playerContext.entriesLock.withLock { () -> AudioEntry? in
                let target = pausedEntry ?? playerContext.audioPlayingEntry ?? playerContext.audioReadingEntry
                pausedEntry = nil
                return target
            }
            if let activeEntry = entryToResume {
                if activeEntry.seekRequest.lock.withLock(body: { activeEntry.seekRequest.requested }) {
                    rendererContext.resetBuffers()
                }
                activeEntry.resume()
            }
            startPlayer(resetBuffers: false)
        }
        sourceQueue.async { [weak self] in self?.processSource() }
    }

    /// Seeks the audio to the specified time.
    /// - Parameter time: A `Double` value specifying the time of the requested seek in seconds
    public func seek(to time: Double) {
        guard let playingEntry = playerContext.entriesLock.withLock(body: { playerContext.audioPlayingEntry }) else {
            return
        }
        playingEntry.seekRequest.lock.lock()
        let alreadyRequestedToSeek = playingEntry.seekRequest.requested
        playingEntry.seekRequest.requested = true
        playingEntry.seekRequest.time = time
        playingEntry.seekRequest.lock.unlock()

        playingEntry.seekRequest.version.write { $0 += 1 }
        if !alreadyRequestedToSeek {
            checkRenderWaitingAndNotifyIfNeeded()
            sourceQueue.async { [weak self] in
                self?.processSource()
            }
        }
    }

    /// Attaches the given `AVAudioNode` to the engine
    /// - Note: The node will be added after the default rate node
    /// - Parameter node: An instance of `AVAudioNode`
    public func attach(node: AVAudioNode) {
        attach(nodes: [node])
    }

    /// Attaches the given `AVAudioNode`s to the engine
    /// - Note: The nodes will be added after the default rate node
    /// - Parameter node: An array of `AVAudioNode` instances
    public func attach(nodes: [AVAudioNode]) {
        for node in nodes {
            customAttachedNodes.append(node)
        }
        nodes.forEach(audioEngine.attach)

        reattachCustomNodes()
    }

    /// Detaches the given `AVAudioNode` from the engine
    /// - Parameter node: An instance of `AVAudioNode`
    public func detach(node: AVAudioNode) {
        guard customAttachedNodes.contains(node) else {
            return
        }
        customAttachedNodes.removeAll(where: { $0 == node })
        audioEngine.detach(node)
        reattachCustomNodes()
    }

    /// Detaches the given `AVAudioNode`s from the engine
    /// - Parameter node: An array of `AVAudioNode` instances
    public func detachCustomAttachedNodes() {
        for node in customAttachedNodes {
            audioEngine.detach(node)
        }
        attachAndConnectDefaultNodes()
    }

    // MARK: Private

    /// Setups the audio engine with manual rendering mode.
    private func setupEngine() {
        do {
            // audio engine must be stop before enabling manualRendering mode.
            audioEngine.stop()
            playerRenderProcessor.renderBlock = audioEngine.manualRenderingBlock

            try audioEngine.enableManualRenderingMode(.realtime,
                                                      format: outputAudioFormat,
                                                      maximumFrameCount: maxFramesPerSlice)

            let inputBlock = { [playerRenderProcessor] frameCount -> UnsafePointer<AudioBufferList>? in
                playerRenderProcessor.inRender(inNumberFrames: frameCount)
            }

            let success = audioEngine.inputNode.setManualRenderingInputPCMFormat(outputAudioFormat,
                                                                                 inputBlock: inputBlock)
            guard success else {
                assertionFailure("failure setting manual rendering mode")
                return
            }
            attachAndConnectDefaultNodes()

            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            StreamingLogger.error("⚠️ error setting up audio engine: %@", category: .generic, args: error.localizedDescription)
        }
    }

    /// Creates and configures an `AVAudioUnit` with an output configuration
    /// and assigns it to the `player` variable.
    private func configPlayerNode() {
        AVAudioUnit.createAudioUnit(with: UnitDescriptions.output) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case let .success(unit):
                let shouldDiscard = self.playerUnitLock.withLock {
                    self.isDisposed
                        || self.playerContext.internalState == .stopped
                        || self.playerContext.internalState == .disposed
                }
                if shouldDiscard {
                    unit.auAudioUnit.stopHardware()
                    unit.auAudioUnit.deallocateRenderResources()
                    unit.auAudioUnit.outputProvider = nil
                    return
                }
                self.playerRenderProcessor.attachCallback(on: unit, audioFormat: self.outputAudioFormat)
                var pendingReset: Bool?
                let discardedAfterAttach = self.playerUnitLock.withLock {
                    if self.isDisposed
                        || self.playerContext.internalState == .stopped
                        || self.playerContext.internalState == .disposed
                    {
                        return true
                    }
                    self._player = unit
                    self.isPlayerUnitReady = true
                    pendingReset = self.pendingStartResetBuffers
                    self.pendingStartResetBuffers = nil
                    return false
                }
                if discardedAfterAttach {
                    unit.auAudioUnit.stopHardware()
                    unit.auAudioUnit.deallocateRenderResources()
                    unit.auAudioUnit.outputProvider = nil
                    return
                }
                if let resetBuffers = pendingReset {
                    self.sourceQueue.async { [weak self] in
                        guard let self else { return }
                        let isActive = self.playerUnitLock.withLock {
                            !self.isDisposed
                                && self.playerContext.internalState != .stopped
                                && self.playerContext.internalState != .disposed
                                && self.playerContext.internalState != .paused
                        }
                        guard isActive else { return }
                        self.startPlayer(resetBuffers: resetBuffers)
                    }
                }
            case let .failure(error):
                let shouldRaise = self.playerUnitLock.withLock {
                    !self.isDisposed && self.playerContext.internalState != .disposed
                }
                guard shouldRaise else { return }
                assertionFailure("couldn't create player unit: \(error)")
                self.raiseUnexpected(error: .audioSystemError(.playerNotFound))
            }
        }
    }

    /// Attaches callbacks to the `playerContext` and `renderProcessor`.
    private func configPlayerContext() {
        playerContext.stateChanged = { [weak self] oldValue, newValue in
            guard let self = self else { return }
            asyncOnMain {
                self.delegate?.audioPlayerStateChanged(player: self, with: newValue, previous: oldValue)
            }
        }

        playerRenderProcessor.audioFinishedPlaying = { [weak self] entry in
            self?.handleAudioFinishedPlaying(entry: entry)
        }

        fileStreamProcessor.fileStreamCallback = { [weak self] effect in
            guard let self = self else { return }
            switch effect {
            case .processSource:
                self.sourceQueue.async {
                    self.processSource()
                }
            case let .raiseError(error):
                self.raiseUnexpected(error: error)
            }
        }
    }

    /// Attaches and connect nodes to the `AudioEngine`.
    private func attachAndConnectDefaultNodes() {
        audioEngine.attach(rateNode)

        audioEngine.connect(audioEngine.inputNode, to: rateNode, format: nil)
        audioEngine.connect(rateNode, to: audioEngine.mainMixerNode, format: nil)
    }

    private func reattachCustomNodes() {
        audioEngine.connect(audioEngine.inputNode, to: rateNode, format: nil)

        if !customAttachedNodes.isEmpty {
            if let first = customAttachedNodes.first {
                audioEngine.connect(rateNode, to: first, format: nil)
            }
            for index in 0 ..< customAttachedNodes.count - 1 {
                let current = customAttachedNodes[index]
                let next = customAttachedNodes[index + 1]
                let format = current.inputFormat(forBus: 0)
                audioEngine.connect(current, to: next, format: format)
            }
            if let last = customAttachedNodes.last {
                audioEngine.connect(last, to: audioEngine.mainMixerNode, format: nil)
            }
        } else {
            audioEngine.connect(rateNode, to: audioEngine.mainMixerNode, format: nil)
        }
    }

    /// Starts the engine, if not already running.
    ///
    /// - Throws: An `Error` when failed to start the engine.
    private func startEngineIfNeeded() throws {
        guard !isEngineRunning else {
            StreamingLogger.debug("engine already running 🛵", category: .generic)
            return
        }
        try startEngine()
    }

    /// Force starts the engine
    ///
    /// - Throws: An `Error` when failed to start the engine.
    private func startEngine() throws {
        try audioEngine.start()
        StreamingLogger.debug("engine started 🛵", category: .generic)
    }

    /// Pauses the audio engine and stops the player's hardware
    private func pauseEngine() {
        guard isEngineRunning else { return }
        audioEngine.reset()
        audioEngine.pause()
        outputUnit?.stopHardware()
        StreamingLogger.debug("engine paused ⏸", category: .generic)
    }

    /// Stops the audio engine and the player's hardware
    ///
    /// - parameter reason: A value of `AudioPlayerStopReason` indicating the reason the engine stopped.
    private func stopEngine(reason: AudioPlayerStopReason) {
        audioEngine.stop()
        playerUnitLock.withLock {
            pendingStartResetBuffers = nil
        }
        outputUnit?.stopHardware()
        rendererContext.resetBuffers()
        playerContext.stopReason.write { $0 = reason }
        playerContext.setInternalState(to: .stopped)
        checkRenderWaitingAndNotifyIfNeeded()
        StreamingLogger.debug("engine stopped 🛑", category: .generic)
    }

    /// Starts the audio player, resetting the buffers if requested
    ///
    /// - parameter resetBuffers: A `Bool` value indicating if the buffers should be reset, prior starting the player.
    private func startPlayer(resetBuffers: Bool) {
        // `stop()` may have landed while this pass was queued on `sourceQueue`;
        // restarting the hardware then would keep a released player rendering.
        guard playerContext.internalState != .stopped,
              playerContext.internalState != .disposed else { return }
        var unitReady = false
        let unit: AUAudioUnit? = playerUnitLock.withLock {
            guard !isDisposed else { return nil }
            guard isPlayerUnitReady else {
                pendingStartResetBuffers = (pendingStartResetBuffers ?? false) || resetBuffers
                return nil
            }
            unitReady = true
            return _player.auAudioUnit as AUAudioUnit?
        }
        guard unitReady else { return }
        guard let unit = unit else {
            raiseUnexpected(error: .audioSystemError(.playerNotFound))
            return
        }
        if resetBuffers {
            rendererContext.resetBuffers()
        }
        do {
            try startEngineIfNeeded()
            try unit.allocateRenderResources()
            try unit.startHardware()
        } catch {
            stopEngine(reason: .error)
            raiseUnexpected(error: .audioSystemError(.playerStartError))
        }
    }

    /// Processing the `playerContext` state to ensure correct behavior of playing/stop/seek
    private func processSource() {
        dispatchPrecondition(condition: .onQueue(sourceQueue))

        guard playerContext.internalState != .paused else { return }

        let (currentPlayingEntry, currentReadingEntry) = playerContext.entriesLock.withLock {
            (playerContext.audioPlayingEntry, playerContext.audioReadingEntry)
        }
        if playerContext.internalState == .pendingNext {
            let entry = entriesQueue.dequeue(type: .upcoming)
            playerContext.setInternalState(to: .waitingForData)
            setCurrentReading(entry: entry, startPlaying: true, shouldClearQueue: true)
            rendererContext.resetBuffers()
        } else if let playingEntry = currentPlayingEntry,
                  playingEntry.seekRequest.lock.withLock(body: { playingEntry.seekRequest.requested }),
                  playingEntry !== currentReadingEntry
        {
            playingEntry.lock.withLock { playingEntry.audioStreamState.processedDataFormat = false }
            playingEntry.reset()
            if let readingEntry = currentReadingEntry {
                readingEntry.delegate = nil
                readingEntry.close()
            }
            if configuration.flushQueueOnSeek {
                playerContext.setInternalState(to: .waitingForDataAfterSeek)
                setCurrentReading(entry: playingEntry, startPlaying: true, shouldClearQueue: true)
            } else {
                entriesQueue.requeueBufferingEntries { audioEntry in
                    audioEntry.reset()
                }
                playerContext.setInternalState(to: .waitingForDataAfterSeek)
                setCurrentReading(entry: playingEntry, startPlaying: true, shouldClearQueue: false)
            }

        } else if currentReadingEntry == nil {
            if entriesQueue.count(for: .upcoming) > 0 {
                let entry = entriesQueue.dequeue(type: .upcoming)
                let shouldStartPlaying = currentPlayingEntry == nil
                playerContext.setInternalState(to: .waitingForData)
                setCurrentReading(entry: entry, startPlaying: shouldStartPlaying, shouldClearQueue: false)
            } else if currentPlayingEntry == nil {
                if playerContext.internalState != .stopped {
                    stopEngine(reason: .eof)
                }
            }
        }

        let (activePlayingEntry, activeReadingEntry) = playerContext.entriesLock.withLock {
            (playerContext.audioPlayingEntry, playerContext.audioReadingEntry)
        }
        if let playingEntry = activePlayingEntry,
           playingEntry.lock.withLock(body: { playingEntry.audioStreamState.processedDataFormat }),
           playingEntry.calculatedBitrate() > 0.0
        {
            let currSeekVersion = playingEntry.seekRequest.version.value
            let originalSeekToTimeRequested = playingEntry.seekRequest.lock.withLock {
                playingEntry.seekRequest.requested
            }

            if originalSeekToTimeRequested, activeReadingEntry === playingEntry {
                processSeekTime()

                let version = playingEntry.seekRequest.version.value
                if currSeekVersion == version {
                    playingEntry.seekRequest.lock.withLock {
                        playingEntry.seekRequest.requested = false
                    }
                }
            }
        }
    }

    private func processSeekTime() {
        let sameEntry = playerContext.entriesLock.withLock {
            playerContext.audioReadingEntry === playerContext.audioPlayingEntry
        }
        assert(sameEntry, "reading and playing entry must be the same")
        fileStreamProcessor.processSeek()
    }

    private func setCurrentReading(entry: AudioEntry?, startPlaying: Bool, shouldClearQueue: Bool) {
        guard let entry = entry else { return }
        StreamingLogger.debug("Setting current reading entry to: %@", category: .generic, args: entry.debugDescription)
        if startPlaying {
            rendererContext.fillSilenceAudioBuffer()
        }

        fileStreamProcessor.closeFileStreamIfNeeded()

        let previousReadingEntry = playerContext.entriesLock.withLock { playerContext.audioReadingEntry }
        if let readingEntry = previousReadingEntry {
            readingEntry.delegate = nil
            readingEntry.close()
        }

        entry.delegate = self
        entry.seek(at: 0)
        playerContext.entriesLock.lock()
        playerContext.audioReadingEntry = entry
        playerContext.entriesLock.unlock()

        if startPlaying {
            if shouldClearQueue {
                clearQueue()
            }
            processFinishPlaying(entry: nil, with: entry, forceTransition: true)
            startPlayer(resetBuffers: true)
        } else {
            entriesQueue.enqueue(item: entry, type: .buffering)
        }
    }

    /// Real-time-safe entry transition invoked from CoreAudio render callback.
    /// Never acquires `serializationQueue` to avoid AB-BA deadlock with engine stop/pause.
    private func handleAudioFinishedPlaying(entry: AudioEntry?) {
        guard let entry else { return }
        var transitioned = false
        var nextEntry: AudioEntry?

        playerContext.entriesLock.lock()
        if playerContext.audioPlayingEntry === entry {
            nextEntry = entriesQueue.dequeue(type: .buffering)
            playerContext.audioPlayingEntry = nextEntry
            transitioned = true
        }
        playerContext.entriesLock.unlock()

        guard transitioned else { return }

        serializationQueue.async { [weak self] in
            guard let self else { return }
            self.completeFinishPlayingTransition(entry: entry, with: nextEntry, isPlayingSameItemProbablySeek: false)
        }
    }

    private func processFinishPlaying(entry: AudioEntry?, with nextEntry: AudioEntry?, forceTransition: Bool = false) {
        let displacedEntry: AudioEntry?
        let isPlayingSameItemProbablySeek: Bool

        playerContext.entriesLock.lock()
        let currentPlayingEntry = playerContext.audioPlayingEntry
        if forceTransition {
            displacedEntry = currentPlayingEntry
            isPlayingSameItemProbablySeek = currentPlayingEntry === nextEntry
            playerContext.audioPlayingEntry = nextEntry
        } else if entry === currentPlayingEntry {
            displacedEntry = currentPlayingEntry
            isPlayingSameItemProbablySeek = currentPlayingEntry === nextEntry
            playerContext.audioPlayingEntry = nextEntry
        } else {
            playerContext.entriesLock.unlock()
            return
        }
        playerContext.entriesLock.unlock()

        completeFinishPlayingTransition(
            entry: displacedEntry,
            with: nextEntry,
            isPlayingSameItemProbablySeek: isPlayingSameItemProbablySeek
        )
    }

    private func completeFinishPlayingTransition(
        entry: AudioEntry?,
        with nextEntry: AudioEntry?,
        isPlayingSameItemProbablySeek: Bool
    ) {
        if let nextEntry = nextEntry {
            if !isPlayingSameItemProbablySeek {
                nextEntry.lock.withLock {
                    nextEntry.seekTime = 0
                }
                nextEntry.seekRequest.lock.withLock {
                    nextEntry.seekRequest.requested = false
                }
            }
            let playingQueueEntryId = nextEntry.id

            if let entry = entry, !isPlayingSameItemProbablySeek {
                let entryId = entry.id
                let progressInFrames = entry.progressInFrames()
                let progress = Double(progressInFrames) / outputAudioFormat.basicStreamDescription.mSampleRate
                let duration = entry.duration()
                let finishedStopReason = self.stopReason
                asyncOnMain { [weak self] in
                    guard let self else { return }
                    self.delegate?.audioPlayerDidFinishPlaying(
                        player: self,
                        entryId: entryId,
                        stopReason: finishedStopReason,
                        progress: progress,
                        duration: duration
                    )
                }
            }
            if !isPlayingSameItemProbablySeek {
                let isStillCurrent = playerContext.entriesLock.withLock {
                    playerContext.audioPlayingEntry === nextEntry
                }
                if isStillCurrent {
                    playerContext.setInternalState(to: .waitingForData)
                    asyncOnMain { [weak self] in
                        guard let self = self else { return }
                        self.delegate?.audioPlayerDidStartPlaying(player: self, with: playingQueueEntryId)
                    }
                }
            }
            sourceQueue.async { [weak self] in
                self?.processSource()
            }
        } else {
            if let entry = entry, !isPlayingSameItemProbablySeek {
                let entryId = entry.id
                let progressInFrames = entry.progressInFrames()
                let progress = Double(progressInFrames) / outputAudioFormat.basicStreamDescription.mSampleRate
                let duration = entry.duration()

                sourceQueue.async { [weak self] in
                    guard let self else { return }
                    self.processSource()
                    let finishedStopReason = self.stopReason
                    asyncOnMain {
                        self.delegate?.audioPlayerDidFinishPlaying(
                            player: self,
                            entryId: entryId,
                            stopReason: finishedStopReason,
                            progress: progress,
                            duration: duration
                        )
                    }
                }
            } else {
                sourceQueue.async { [weak self] in
                    self?.processSource()
                }
            }
        }
        checkRenderWaitingAndNotifyIfNeeded()
    }

    /// Clears pending queues and informs the delegate
    private func clearQueue() {
        let pendingItems = entriesQueue.pendingEntriesId()
        entriesQueue.removeAll()
        if !pendingItems.isEmpty {
            asyncOnMain { [weak self] in
                guard let self = self else { return }
                self.delegate?.audioPlayerDidCancel(player: self, queuedItems: pendingItems)
            }
        }
    }

    /// Signals the packet process
    private func checkRenderWaitingAndNotifyIfNeeded() {
        rendererContext.signalRenderWaiters()
    }

    private func raiseUnexpected(error: AudioPlayerError) {
        playerContext.setInternalState(to: .error)
        asyncOnMain { [weak self] in
            guard let self = self else { return }
            self.delegate?.audioPlayerUnexpectedError(player: self, error: error)
        }
        StreamingLogger.error("Error: %@", category: .generic, args: error.localizedDescription)
    }
}

extension AudioPlayer: AudioStreamSourceDelegate {
    public func dataAvailable(source: CoreAudioStreamSource, data: Data) {
        let readingEntry = playerContext.entriesLock.withLock { playerContext.audioReadingEntry }
        guard let readingEntry, readingEntry.has(same: source) else {
            return
        }

        if !fileStreamProcessor.isFileStreamOpen {
            let hint = source.audioFileHint != 0 ? source.audioFileHint : audioFileType(sniffing: data)
            let openFileStreamStatus = fileStreamProcessor.openFileStream(with: hint)
            guard openFileStreamStatus == noErr else {
                let streamError = AudioFileStreamError(status: openFileStreamStatus)
                raiseUnexpected(error: .audioSystemError(.fileStreamError(streamError)))
                return
            }
        }

        readingEntry.noteStreamBytes(data)
        if fileStreamProcessor.isFileStreamOpen {
            let streamBytesStatus = fileStreamProcessor.parseFileStreamBytes(data: data)
            guard streamBytesStatus == noErr else {
                let playingEntry = playerContext.entriesLock.withLock { playerContext.audioPlayingEntry }
                if let playingEntry, playingEntry.has(same: source) {
                    let streamBytesError = AudioFileStreamError(status: streamBytesStatus)
                    raiseUnexpected(error: .streamParseBytesFailure(streamBytesError))
                }
                return
            }

            if playerContext.entriesLock.withLock(body: { playerContext.audioReadingEntry == nil }) {
                source.close()
            }
        }
    }

    public func errorOccurred(source: CoreAudioStreamSource, error: Error) {
        let entry = playerContext.entriesLock.withLock { playerContext.audioReadingEntry }
        guard let entry, entry.has(same: source) else { return }
        raiseUnexpected(error: .networkError(.failure(error)))
    }

    public func endOfFileOccurred(source: CoreAudioStreamSource) {
        let readingEntry = playerContext.entriesLock.withLock { playerContext.audioReadingEntry }
        let hasSameSource = readingEntry?.has(same: source) ?? false
        guard readingEntry == nil || hasSameSource else {
            source.delegate = nil
            source.close()
            return
        }
        let queuedItemId = readingEntry?.id
        asyncOnMain { [weak self] in
            guard let self = self else { return }
            guard let itemId = queuedItemId else { return }
            self.delegate?.audioPlayerDidFinishBuffering(player: self, with: itemId)
        }

        guard let readingEntry else {
            source.delegate = nil
            source.close()
            return
        }

        if let stream = fileStreamProcessor.audioFileStream {
            _ = AudioFileStreamParseBytes(stream, 0, nil, [])
        }
        readingEntry.lock.lock()
        readingEntry.framesState.lastFrameQueued = readingEntry.framesState.queued
        readingEntry.lock.unlock()

        readingEntry.delegate = nil
        readingEntry.close()

        playerContext.entriesLock.lock()
        playerContext.audioReadingEntry = nil
        playerContext.entriesLock.unlock()

        sourceQueue.async { [weak self] in
            guard let self = self else { return }
            self.processSource()
        }
    }

    public func metadataReceived(data: [String: String]) {
        asyncOnMain { [weak self] in
            guard let self = self else { return }
            self.delegate?.audioPlayerDidReadMetadata(player: self, metadata: data)
        }
    }
}
#endif
