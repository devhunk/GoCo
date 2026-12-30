#if os(iOS)
import AVFoundation
import AVKit
import GoCoMusicKit
import SwiftUI

struct BilibiliVideoPresentation: Identifiable {
    let id = UUID()
    let reference: BilibiliTrackReference
    let title: String
}

/// Full-screen video playback for a Bilibili track. It runs on its own
/// AVPlayer instead of the music deck, so entering it pauses the audio
/// pipeline and leaving it does not disturb the queue.
@MainActor
final class BilibiliVideoPlayerModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    @Published private(set) var phase: Phase = .loading
    let player = AVPlayer()

    private var loaders: [BilibiliVideoResourceLoader] = []
    private var statusObservation: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
    }

    func load(reference: BilibiliTrackReference) {
        loadTask?.cancel()
        teardownPlayer()
        phase = .loading
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let playback = try await BilibiliMusicAPI.shared.videoPlayback(reference)
                try Task.checkCancellation()
                try await self.install(playback)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    func teardown() {
        loadTask?.cancel()
        loadTask = nil
        teardownPlayer()
    }

    private func teardownPlayer() {
        statusObservation?.invalidate()
        statusObservation = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        loaders.forEach { $0.cancel() }
        loaders.removeAll()
    }

    private func install(_ playback: BilibiliMusicAPI.VideoPlayback) async throws {
        loaders.forEach { $0.cancel() }
        loaders.removeAll()

        guard let videoURL = playback.videoURLs.first else { throw BilibiliError.notPlayable }
        let videoLoader = BilibiliVideoResourceLoader(remoteURL: videoURL, headers: playback.headers)
        guard let videoAsset = videoLoader.makeAsset() else {
            videoLoader.cancel()
            throw BilibiliError.invalidResponse
        }
        var newLoaders = [videoLoader]

        let audioAsset: AVURLAsset?
        if let audioURL = playback.audioURLs.first {
            let audioLoader = BilibiliVideoResourceLoader(remoteURL: audioURL, headers: playback.headers)
            newLoaders.append(audioLoader)
            guard let made = audioLoader.makeAsset() else {
                newLoaders.forEach { $0.cancel() }
                throw BilibiliError.invalidResponse
            }
            audioAsset = made
        } else {
            audioAsset = nil
        }

        // Retain loaders before awaiting composition so teardown can cancel them.
        loaders = newLoaders
        let item: AVPlayerItem
        do {
            if let audioAsset {
                item = try await Self.compose(video: videoAsset, audio: audioAsset)
            } else {
                item = AVPlayerItem(asset: videoAsset)
            }
            try Task.checkCancellation()
        } catch {
            newLoaders.forEach { $0.cancel() }
            if loaders.elementsEqual(newLoaders, by: ===) {
                loaders.removeAll()
            }
            throw error
        }

        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            let message = item.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                switch status {
                case .readyToPlay:
                    self.phase = .ready
                    self.player.play()
                case .failed:
                    self.phase = .failed(message ?? String(localized: "视频加载失败"))
                default:
                    break
                }
            }
        }
        player.replaceCurrentItem(with: item)
    }

    private static func compose(video: AVURLAsset, audio: AVURLAsset) async throws -> AVPlayerItem {
        let videoTracks = try await video.loadTracks(withMediaType: .video)
        let audioTracks = try await audio.loadTracks(withMediaType: .audio)
        guard let sourceVideo = videoTracks.first else { throw BilibiliError.notPlayable }

        let composition = AVMutableComposition()
        var duration = try await video.load(.duration)

        if let sourceAudio = audioTracks.first {
            let audioDuration = try await audio.load(.duration)
            if CMTimeCompare(audioDuration, duration) < 0 { duration = audioDuration }
            if let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: sourceAudio, at: .zero)
            }
        }
        if let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: sourceVideo, at: .zero)
            track.preferredTransform = try await sourceVideo.load(.preferredTransform)
        }
        return AVPlayerItem(asset: composition)
    }
}

struct BilibiliVideoPlayerView: View {
    let reference: BilibiliTrackReference
    let title: String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = BilibiliVideoPlayerModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch model.phase {
            case .loading:
                VStack(spacing: 14) {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                    Text("正在准备视频…")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                    Text(title)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                        .padding(.horizontal, 32)
                }
                .transition(.opacity)
            case .ready:
                BilibiliPlayerController(player: model.player)
                    .ignoresSafeArea()
                    .transition(.opacity)
            case .failed(let message):
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Button("重试") { model.load(reference: reference) }
                        .buttonStyle(.borderedProminent)
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.smooth, value: model.phase)
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.black.opacity(0.5), in: Circle())
            }
            .padding(.leading, 12)
            .padding(.top, 8)
            .accessibilityLabel("关闭视频")
        }
        .task(id: reference) {
            model.load(reference: reference)
        }
        .onDisappear {
            model.teardown()
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .accessibilityIdentifier("bilibiliVideoPlayer")
    }
}

private struct BilibiliPlayerController: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = true
        controller.updatesNowPlayingInfoCenter = false
        controller.videoGravity = .resizeAspect
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player {
            controller.player = player
        }
    }
}
#endif
