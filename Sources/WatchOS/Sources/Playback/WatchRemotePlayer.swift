import Combine
import GoCoMusicKit
import Foundation

/// Remote playback engine controlling iPhone's `PlayerService` over `WatchCompanionClient`.
/// Interpolates `elapsed` locally at 0.5s intervals while iPhone is actively playing so
/// progress bars and lyrics stay smooth without flooding `WCSession`.
@MainActor
final class WatchRemotePlayer: ObservableObject, WatchPlaybackEngine {
    @Published private(set) var queue: [Track] = []
    @Published private(set) var currentIndex: Int?
    @Published private(set) var queueWindowOffset: Int = 0
    @Published private(set) var currentTrack: Track?
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var wantsPlayback = false
    @Published private(set) var isBuffering = false
    @Published private(set) var volume: Float = 0.7
    @Published private(set) var isFavorite = false
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published private(set) var isShuffleEnabled = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var isReachable = false
    @Published private(set) var lastStateUpdatedAt: Date?

    /// Authoritative remote snapshot last received from iPhone.
    @Published private(set) var latestState: WatchRemotePlaybackState?

    var canAdvance: Bool {
        guard !queue.isEmpty else { return false }
        if repeatMode == .all { return true }
        guard let currentIndex else { return false }
        return queue.indices.contains(currentIndex + 1)
    }

    var canGoBack: Bool {
        currentTrack != nil
    }

    /// Interpolated current playback position right now (for handoff / live lyrics).
    var interpolatedElapsed: TimeInterval {
        guard wantsPlayback, !isBuffering, let anchorDate else {
            return clampElapsed(elapsed)
        }
        let delta = max(0, Date().timeIntervalSince(anchorDate))
        return clampElapsed(anchorElapsed + delta)
    }

    private let companion: WatchCompanionClient
    private var cancellables: Set<AnyCancellable> = []
    private var interpolationTimer: Timer?
    private var anchorElapsed: TimeInterval = 0
    private var anchorDate: Date?
    private var commandTask: Task<Void, Never>?

    init(companion: WatchCompanionClient? = nil) {
        let companion = companion ?? .shared
        self.companion = companion
        self.isReachable = companion.isReachable

        if let initial = companion.remotePlaybackState {
            apply(state: initial)
        }

        companion.$isReachable
            .receive(on: RunLoop.main)
            .sink { [weak self] reachable in
                guard let self else { return }
                self.isReachable = reachable
                if reachable {
                    self.refreshState()
                }
            }
            .store(in: &cancellables)

        companion.remoteStatePublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                self?.apply(state: state)
            }
            .store(in: &cancellables)
    }

    deinit {
        interpolationTimer?.invalidate()
        commandTask?.cancel()
    }

    // MARK: - WatchPlaybackEngine

    func play(_ tracks: [Track], startingAt index: Int = 0) {
        guard tracks.indices.contains(index) else { return }
        let capped = WatchRemotePlaybackState.cappedWindow(queue: tracks, currentIndex: index)
        guard capped.tracks.indices.contains(capped.relativeIndex) else { return }

        // Optimistic update for responsive UI.
        queue = capped.tracks
        currentIndex = capped.relativeIndex
        queueWindowOffset = 0
        currentTrack = capped.tracks[capped.relativeIndex]
        elapsed = 0
        duration = capped.tracks[capped.relativeIndex].duration
        wantsPlayback = true
        isBuffering = true
        errorMessage = nil
        resetInterpolationAnchor(elapsed: 0)

        send(.playTracks(capped.tracks, startIndex: capped.relativeIndex))
    }

    func togglePlayback() {
        let position = interpolatedElapsed
        elapsed = position
        wantsPlayback.toggle()
        resetInterpolationAnchor(elapsed: position)
        updateInterpolationTimer()
        send(.togglePlayPause)
    }

    func resume() {
        wantsPlayback = true
        resetInterpolationAnchor(elapsed: elapsed)
        updateInterpolationTimer()
        send(.play)
    }

    func pause() {
        elapsed = interpolatedElapsed
        wantsPlayback = false
        resetInterpolationAnchor(elapsed: elapsed)
        updateInterpolationTimer()
        send(.pause)
    }

    func stop() {
        pause()
    }

    func next() {
        isBuffering = true
        send(.next)
    }

    func previous() {
        isBuffering = true
        send(.previous)
    }

    func jump(to index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        currentTrack = queue[index]
        elapsed = 0
        duration = queue[index].duration
        wantsPlayback = true
        isBuffering = true
        resetInterpolationAnchor(elapsed: 0)
        send(.jumpToQueueIndex(queueWindowOffset + index))
    }

    func seek(to seconds: TimeInterval) {
        guard seconds.isFinite else { return }
        let clamped = clampElapsed(seconds)
        elapsed = clamped
        resetInterpolationAnchor(elapsed: clamped)
        send(.seek(clamped))
    }

    // MARK: - Extended Remote Controls

    func setVolume(_ newVolume: Float) {
        let clamped = min(max(newVolume, 0), 1)
        volume = clamped
        send(.setVolume(clamped))
    }

    func setFavorite(_ desired: Bool) {
        guard let track = currentTrack else { return }
        isFavorite = desired
        send(.setFavorite(track: track, desired: desired))
    }

    func setRepeatMode(_ mode: RepeatMode) {
        repeatMode = mode
        send(.setRepeatMode(mode))
    }

    func cycleRepeatMode() {
        setRepeatMode(repeatMode.next)
    }

    func setShuffle(_ enabled: Bool) {
        isShuffleEnabled = enabled
        send(.setShuffle(enabled))
    }

    func toggleShuffle() {
        setShuffle(!isShuffleEnabled)
    }

    /// Requests a fresh state snapshot from iPhone.
    func refreshState() {
        Task { [weak self] in
            await self?.fetchFreshState()
        }
    }

    @discardableResult
    func fetchFreshState() async -> WatchRemotePlaybackState? {
        do {
            if let state = try await companion.requestRemoteStateSnapshot() {
                apply(state: state)
                return state
            }
        } catch {
            // Keep last known snapshot; surface error only if user explicitly commands.
        }
        return latestState
    }

    /// Sends a command and awaits the authoritative state returned by iPhone.
    @discardableResult
    func sendAndAwait(_ command: WatchRemoteCommand) async throws -> WatchRemotePlaybackState? {
        let state = try await companion.sendRemoteCommand(command)
        if let state { apply(state: state) }
        return state
    }

    // MARK: - State Application & Local Interpolation

    func apply(state: WatchRemotePlaybackState) {
        state.queue.forEach { PlatformMusicAPI.shared.restore($0) }
        if let track = state.currentTrack { PlatformMusicAPI.shared.restore(track) }

        latestState = state
        queue = state.queue
        queueWindowOffset = state.queueWindowOffset
        currentIndex = state.queue.indices.contains(state.currentIndex) ? state.currentIndex : nil
        currentTrack = state.currentTrack
        wantsPlayback = state.isPlaying
        isBuffering = state.isBuffering
        duration = max(0, state.duration.isFinite ? state.duration : (state.currentTrack?.duration ?? 0))
        volume = min(max(state.volume, 0), 1)
        isFavorite = state.isFavorite
        repeatMode = state.repeatMode
        isShuffleEnabled = state.isShuffled
        lastStateUpdatedAt = state.updatedAt
        errorMessage = nil

        // Compensate for transport latency since `state.updatedAt` if iPhone is playing.
        let latency = state.isPlaying && !state.isBuffering
            ? max(0, min(Date().timeIntervalSince(state.updatedAt), 3.0))
            : 0
        let initialElapsed = clampElapsed(state.elapsed + latency)
        elapsed = initialElapsed
        resetInterpolationAnchor(elapsed: initialElapsed)
        updateInterpolationTimer()
    }

    private func send(_ command: WatchRemoteCommand) {
        commandTask?.cancel()
        commandTask = Task { [weak self] in
            guard let self else { return }
            do {
                if let updated = try await self.companion.sendRemoteCommand(command) {
                    guard !Task.isCancelled else { return }
                    self.apply(state: updated)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.isBuffering = false
                self.errorMessage = error.localizedDescription
                self.trackRemoteError(error, for: command)
            }
        }
    }

    private func trackRemoteError(_ error: Error, for command: WatchRemoteCommand) {
        let errorCategory: String
        if let companionError = error as? WatchCompanionClient.CompanionError {
            switch companionError {
            case .unsupported, .notActivated, .activationTimedOut, .unreachable, .companionAppNotInstalled:
                errorCategory = "remote_unreachable"
            case .invalidReply, .emptyIPhoneAccounts, .transport:
                errorCategory = TelemetryErrorClassifier.classifyPlayback(error)
            }
        } else {
            let classified = TelemetryErrorClassifier.classifyPlayback(error)
            errorCategory = (classified == "other" && !companion.isReachable)
                ? "remote_unreachable"
                : classified
        }

        let targetTrack: Track?
        switch command {
        case .playTracks(let tracks, let startIndex) where tracks.indices.contains(startIndex):
            targetTrack = tracks[startIndex]
        case .setFavorite(let track, _):
            targetTrack = track
        default:
            targetTrack = currentTrack
        }

        var properties: [String: TelemetryValue] = [
            "delivery_mode": .string("remote_iphone"),
            "plugin_origin": .string("none"),
            "error_category": .string(errorCategory),
            "is_terminal": .bool(true),
            "retry_count": .int(0),
            "watch_route": .string("remote_iphone"),
        ]
        if let targetTrack {
            properties["source_platform"] = .string(
                targetTrack.isGoCoLocal ? "local" : targetTrack.provider.rawValue
            )
        }
        TelemetryManager.shared.track(.playbackError, properties: properties)
    }

    private func resetInterpolationAnchor(elapsed value: TimeInterval) {
        anchorElapsed = clampElapsed(value)
        anchorDate = Date()
    }

    private func updateInterpolationTimer() {
        let shouldRun = wantsPlayback && !isBuffering && currentTrack != nil
        if shouldRun {
            guard interpolationTimer == nil else { return }
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.tickInterpolation()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            interpolationTimer = timer
        } else {
            interpolationTimer?.invalidate()
            interpolationTimer = nil
        }
    }

    private func tickInterpolation() {
        guard wantsPlayback, !isBuffering else {
            updateInterpolationTimer()
            return
        }
        let nextElapsed = interpolatedElapsed
        if abs(nextElapsed - elapsed) >= 0.05 {
            elapsed = nextElapsed
        }
    }

    private func clampElapsed(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite else { return 0 }
        let nonNegative = max(0, value)
        return duration > 0 ? min(nonNegative, duration) : nonNegative
    }
}
