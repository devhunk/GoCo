import Combine
import Foundation

/// With 音源自动优选 on, each song that starts on its platform's own stream is
/// compared with the custom sources once; a source serving a strictly higher
/// tier takes over at the current position.
@MainActor
final class AutoSourcePreference {
    static let shared = AutoSourcePreference()

    private var observation: AnyCancellable?
    private var evaluatedTrackID: Int?
    private var task: Task<Void, Never>?

    private init() {}

    #if os(iOS)
    func attach(to player: PlayerService) {
        observation = Publishers.CombineLatest4(
            player.$servedQuality,
            player.$currentTrack.map { $0?.id },
            player.$isPlaying,
            player.$isBuffering
        )
        .combineLatest(player.$hasLoadedPlaybackItem)
        .receive(on: DispatchQueue.main)
        .sink { [weak self, weak player] state, hasLoadedItem in
            guard let self, let player else { return }
            let (served, id, isPlaying, isBuffering) = state
            self.consider(
                player: player,
                trackID: id,
                served: served,
                isPlaying: isPlaying,
                isBuffering: isBuffering,
                hasLoadedItem: hasLoadedItem
            )
        }
    }

    private func consider(
        player: PlayerService,
        trackID: Int?,
        served: String?,
        isPlaying: Bool,
        isBuffering: Bool,
        hasLoadedItem: Bool
    ) {
        if trackID != evaluatedTrackID {
            task?.cancel()
            task = nil
        }
        guard SettingsManager.shared.autoPreferSource, let trackID, trackID != evaluatedTrackID,
              served != nil, isPlaying, !isBuffering, hasLoadedItem,
              let track = player.currentTrack, track.id == trackID,
              player.currentUnblockSourceID == nil, !player.playsDownloadedCopy,
              DownloadManager.shared.network.connected, CustomSourceStore.shared.hasEnabledSources else { return }
        let official = Self.officialRank(served: served, trial: player.isTrial)
        // Custom sources top out at high-resolution lossless.
        guard official < DownloadSourceSearch.rank(.hires) else { return }
        evaluatedTrackID = trackID
        task = Task { [weak player] in
            let search = DownloadSourceSearch(track: track, firstFoundOnly: true)
            await search.run()
            guard !Task.isCancelled, let player, player.currentTrack?.id == trackID,
                  player.currentUnblockSourceID == nil, !player.playsDownloadedCopy,
                  player.isPlaying, !player.isBuffering, player.hasLoadedPlaybackItem,
                  let best = search.best,
                  DownloadSourceSearch.rank(best.found.quality) > Self.officialRank(served: player.servedQuality,
                                                                                     trial: player.isTrial)
            else { return }
            await player.switchSource(to: .custom(best.pin))
        }
    }
    #endif

    /// A preview counts as nothing to keep.
    static func officialRank(served: String?, trial: Bool) -> Int {
        guard !trial, let quality = served.flatMap(AudioQuality.init(rawValue:)) else { return -1 }
        return DownloadSourceSearch.rank(quality)
    }
}
