#if os(iOS)
import Combine
import ComusicMusicKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if canImport(ActivityKit)
import ActivityKit
#endif

/// Manages the iOS Playback & Watch-Offline-Transfer Live Activity (ActivityKit).
///
/// On iOS 18+ / watchOS 11+, the Live Activity automatically mirrors into the Apple Watch
/// Smart Stack via `.supplementalActivityFamilies([.small])` in `ComusicIOSWidgets`,
/// providing live timer progress and pause / next / favorite controls.
///
/// Updates are strictly transition-driven (track change, play/pause, favorite, buffering,
/// artwork ready, seek discontinuities > 2.5s, or offline-transfer 5% steps) so we never
/// burn ActivityKit's update budget on normal playback progress ticks.
@MainActor
public final class PlaybackLiveActivityController: ObservableObject {
    public static let shared = PlaybackLiveActivityController()

    private var isActivated = false
    private var subscriptions: Set<AnyCancellable> = []
    private var artworkTask: Task<Void, Never>?
    private var idleEndTask: Task<Void, Never>?

    private var loadedArtworkTrackID: Int?
    private var currentArtworkFilename: String?
    private var currentArtworkRGB: [Double]?
    private var lastPushedState: ComusicPlaybackActivityState?

    private init() {}

    // MARK: - Lifecycle

    public func activate() {
        guard !isActivated else { return }
        isActivated = true

        #if canImport(ActivityKit)
        guard #available(iOS 16.1, *) else { return }
        subscribeToSources()
        syncNow(force: true)
        #endif
    }

    // MARK: - Intent Command Entry Points (invoked in-process by IOSPlaybackLiveActivityIntents)

    public func togglePlayPause() {
        PlayerService.shared.togglePlayPause()
        syncNow(force: true)
    }

    public func nextTrack() {
        PlayerService.shared.next()
        syncNow(force: true)
    }

    public func previousTrack() {
        PlayerService.shared.previous()
        syncNow(force: true)
    }

    public func toggleFavorite() async {
        guard let track = PlayerService.shared.currentTrack else { return }
        await AccountStore.shared.toggleLike(trackID: track.id)
        syncNow(force: true)
    }

    public func syncNow(force: Bool = false) {
        #if canImport(ActivityKit)
        guard #available(iOS 16.1, *) else { return }
        let state = buildCurrentState()
        reconcileActivity(with: state, force: force)
        #endif
    }

    // MARK: - Combine Subscriptions

    #if canImport(ActivityKit)
    @available(iOS 16.1, *)
    private func subscribeToSources() {
        let player = PlayerService.shared
        let bridge = WatchCompanionBridge.shared

        player.$currentTrack
            .removeDuplicates { $0?.id == $1?.id }
            .sink { [weak self] track in
                self?.loadArtworkIfNeeded(for: track)
                self?.syncNow(force: true)
            }
            .store(in: &subscriptions)

        Publishers.MergeMany([
            player.$isPlaying.map { _ in () }.eraseToAnyPublisher(),
            player.$isBuffering.map { _ in () }.eraseToAnyPublisher(),
            player.$duration.map { _ in () }.eraseToAnyPublisher(),
            AccountStore.shared.$likedTrackIDs.map { _ in () }.eraseToAnyPublisher(),
            bridge.$transfers.map { _ in () }.eraseToAnyPublisher(),
            bridge.$isPushingOfflineTracks.map { _ in () }.eraseToAnyPublisher(),
        ])
        .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
        .sink { [weak self] _ in
            self?.syncNow(force: false)
        }
        .store(in: &subscriptions)

        // Only detect large seek jumps (>2.5s) to re-anchor ProgressView(timerInterval:).
        player.clock.$progress
            .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] currentElapsed in
                guard let self, let last = self.lastPushedState else { return }
                if ComusicPlaybackActivityState.needsSeekSync(lastState: last, currentElapsed: currentElapsed) {
                    self.syncNow(force: true)
                }
            }
            .store(in: &subscriptions)
    }

    @available(iOS 16.1, *)
    private func buildCurrentState() -> ComusicPlaybackActivityState {
        let player = PlayerService.shared
        let bridge = WatchCompanionBridge.shared
        let track = player.currentTrack

        let transfers = bridge.transfers
        let activeTransfers = transfers.filter { !$0.isFinished && $0.errorMessage == nil }
        // Only a receipt from the watch makes a transfer complete; one merely
        // handed to the system is still pending.
        let completedTransfers = transfers.filter { $0.isStored && $0.errorMessage == nil }
        let totalCount = activeTransfers.count + completedTransfers.count
        let hasActiveTransfer = !activeTransfers.isEmpty || bridge.isPushingOfflineTracks

        let aggregateTransferProgress: Double
        if totalCount > 0 {
            let activeSum = activeTransfers.reduce(0.0) { $0 + min(max($1.progress, 0), 1) }
            aggregateTransferProgress = (Double(completedTransfers.count) + activeSum) / Double(totalCount)
        } else {
            aggregateTransferProgress = 0
        }

        let mode: ComusicLiveActivityMode = (hasActiveTransfer && !(track != nil && player.isPlaying))
            ? .offlineTransfer
            : .playback

        let artworkFile = (track?.id == loadedArtworkTrackID) ? currentArtworkFilename : nil
        let artworkRGB = (track?.id == loadedArtworkTrackID) ? currentArtworkRGB : nil

        return ComusicPlaybackActivityState(
            mode: mode,
            trackID: track?.id ?? 0,
            title: track?.name ?? "",
            artist: track?.artistNames ?? "",
            album: track?.album.name ?? "",
            providerName: track?.provider.name ?? "",
            isPlaying: player.isPlaying,
            isFavorite: track.map { AccountStore.shared.isLiked($0.id) } ?? false,
            isBuffering: player.isBuffering,
            elapsed: player.progress,
            duration: player.duration,
            updatedAt: Date(),
            artworkFilename: artworkFile,
            artworkRGB: artworkRGB,
            transferActiveCount: activeTransfers.count,
            transferTotalCount: totalCount,
            transferCompletedCount: completedTransfers.count,
            transferProgress: aggregateTransferProgress,
            transferTrackTitle: activeTransfers.first?.trackTitle
        )
    }

    @available(iOS 16.1, *)
    private func reconcileActivity(with state: ComusicPlaybackActivityState, force: Bool) {
        let existingActivities = Activity<ComusicPlaybackActivityAttributes>.activities

        // Nothing playing and no active transfer:
        if !state.hasTrack && !state.hasActiveTransfer {
            idleEndTask?.cancel()
            lastPushedState = nil
            if !existingActivities.isEmpty {
                Task { await endAllActivities(finalState: state, immediate: true) }
            }
            return
        }

        // Track is paused with no active transfer: update state immediately so UI shows paused,
        // then end automatically after 30s of inactivity so the Lock Screen / Smart Stack stays tidy.
        if !state.shouldKeepAlive {
            if !existingActivities.isEmpty {
                if force || lastPushedState.map({ !$0.matchesStructurally(state) }) ?? true {
                    lastPushedState = state
                    Task { await updateActivities(existingActivities, state: state) }
                }
                scheduleIdleDismissal(for: state)
            }
            return
        }

        idleEndTask?.cancel()

        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        if existingActivities.isEmpty {
            lastPushedState = state
            startActivity(with: state)
        } else {
            // Keep only the newest activity if duplicates survived across launches.
            if existingActivities.count > 1 {
                let stale = Array(existingActivities.dropLast())
                Task { await endActivities(stale, finalState: state, immediate: true) }
            }
            guard force || lastPushedState.map({ !$0.matchesStructurally(state) }) ?? true else { return }
            lastPushedState = state
            if let current = existingActivities.last {
                Task { await updateActivities([current], state: state) }
            }
        }
    }

    @available(iOS 16.1, *)
    private func startActivity(with state: ComusicPlaybackActivityState) {
        let attributes = ComusicPlaybackActivityAttributes(sessionID: "comusic.playback")
        do {
            if #available(iOS 16.2, *) {
                let staleDate = state.timerInterval()?.upperBound.addingTimeInterval(60)
                let content = ActivityContent(state: state, staleDate: staleDate)
                _ = try Activity<ComusicPlaybackActivityAttributes>.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil
                )
            } else {
                _ = try Activity<ComusicPlaybackActivityAttributes>.request(
                    attributes: attributes,
                    contentState: state,
                    pushType: nil
                )
            }
        } catch {
            // Live Activities may fail if app is backgrounded when starting; ignore silently.
        }
    }

    @available(iOS 16.1, *)
    private func updateActivities(
        _ activities: [Activity<ComusicPlaybackActivityAttributes>],
        state: ComusicPlaybackActivityState
    ) async {
        for activity in activities {
            if #available(iOS 16.2, *) {
                let staleDate = state.timerInterval()?.upperBound.addingTimeInterval(60)
                let content = ActivityContent(state: state, staleDate: staleDate)
                await activity.update(content)
            } else {
                await activity.update(using: state)
            }
        }
    }

    @available(iOS 16.1, *)
    private func endAllActivities(finalState: ComusicPlaybackActivityState, immediate: Bool) async {
        let all = Activity<ComusicPlaybackActivityAttributes>.activities
        await endActivities(all, finalState: finalState, immediate: immediate)
    }

    @available(iOS 16.1, *)
    private func endActivities(
        _ activities: [Activity<ComusicPlaybackActivityAttributes>],
        finalState: ComusicPlaybackActivityState,
        immediate: Bool
    ) async {
        for activity in activities {
            if #available(iOS 16.2, *) {
                let content = ActivityContent(state: finalState, staleDate: nil)
                await activity.end(content, dismissalPolicy: immediate ? .immediate : .default)
            } else {
                await activity.end(using: finalState, dismissalPolicy: immediate ? .immediate : .default)
            }
        }
    }

    @available(iOS 16.1, *)
    private func scheduleIdleDismissal(for pausedState: ComusicPlaybackActivityState) {
        idleEndTask?.cancel()
        idleEndTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !Task.isCancelled else { return }
            let latest = self.buildCurrentState()
            guard !latest.shouldKeepAlive else { return }
            self.lastPushedState = nil
            await self.endAllActivities(finalState: latest, immediate: true)
        }
    }

    // MARK: - Artwork Downsampling (<=160px JPEG in App Group)

    @available(iOS 16.1, *)
    private func loadArtworkIfNeeded(for track: Track?) {
        artworkTask?.cancel()
        guard let track else {
            loadedArtworkTrackID = nil
            currentArtworkFilename = nil
            currentArtworkRGB = nil
            ComusicAppGroup.writeLiveActivityArtworkThumbnail(nil)
            return
        }
        if loadedArtworkTrackID == track.id, currentArtworkFilename != nil {
            return
        }

        loadedArtworkTrackID = nil
        currentArtworkFilename = nil
        currentArtworkRGB = nil

        guard let rawPic = track.album.picUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPic.isEmpty,
              let url = rawPic.resizedImageURL(240) ?? URL(string: rawPic) else {
            ComusicAppGroup.writeLiveActivityArtworkThumbnail(nil)
            return
        }

        let targetTrackID = track.id
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
            let processed = await Task.detached(priority: .utility) {
                Self.downsampleArtwork(data, maxPixelSize: 160, jpegQuality: 0.78)
            }.value
            guard let self, !Task.isCancelled, PlayerService.shared.currentTrack?.id == targetTrackID else { return }
            guard let jpeg = processed.jpegData else { return }

            if ComusicAppGroup.writeLiveActivityArtworkThumbnail(jpeg) {
                self.loadedArtworkTrackID = targetTrackID
                self.currentArtworkFilename = ComusicAppGroup.liveActivityArtworkFilename
                self.currentArtworkRGB = processed.rgb
                self.syncNow(force: true)
            }
        }
    }

    nonisolated private static func downsampleArtwork(
        _ data: Data,
        maxPixelSize: Int,
        jpegQuality: CGFloat
    ) -> (jpegData: Data?, rgb: [Double]?) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
              ] as CFDictionary) else {
            return (nil, nil)
        }

        let rgb = averageRGB(of: thumb)
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return (nil, rgb)
        }
        CGImageDestinationAddImage(dest, thumb, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return (nil, rgb)
        }
        return (output as Data, rgb)
    }

    nonisolated private static func averageRGB(of image: CGImage) -> [Double]? {
        var pixel = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return [Double(pixel[0]) / 255.0, Double(pixel[1]) / 255.0, Double(pixel[2]) / 255.0]
    }
    #endif
}
#endif
