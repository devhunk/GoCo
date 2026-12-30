import Combine
import Foundation

/// The same song on every aggregated platform, so playback can move between them.
@MainActor
final class PlaybackPlatforms: ObservableObject {
    static let shared = PlaybackPlatforms()

    enum Failure: Error { case notFound }
    private struct Key: Hashable { let provider: MusicProvider, trackID: Int }

    /// Songs known not to be listed on a platform.
    @Published private var missing: Set<Key> = []
    @Published private(set) var switchingTo: MusicProvider?
    private var matches: [Key: Track] = [:]
    private var lookups: [Key: Task<Track, Error>] = [:]
    private let fetch: AggregateSearch.Fetch
    private let canPlay: @MainActor (Track) -> Bool

    init(canPlay: @escaping @MainActor (Track) -> Bool = AggregateSearch.isPlayable,
         fetch: @escaping AggregateSearch.Fetch = AggregateSearch.request) {
        self.canPlay = canPlay
        self.fetch = fetch
    }

    /// Platforms the song may be switched to, its own included. Finding the song
    /// is a search, which needs no account, so these are the search platforms.
    func providers(for track: Track) -> [MusicProvider] {
        AggregateMode.shared.searchProviders.filter { $0 == track.provider || $0.supports(.searchSongs) }
    }

    /// Platforms playback may prefer on its own: only those the user browses,
    /// so starting a song does not search every platform.
    private func preferredProviders(for track: Track) -> [MusicProvider] {
        AggregateMode.shared.browsingProviders.filter { $0 == track.provider || $0.supports(.searchSongs) }
    }

    /// How long playback waits for the ranked platforms before using the song's own.
    static let preferenceTimeout: TimeInterval = 2.5

    /// The song on the highest-ranked platform that lists it and lets it play,
    /// when that platform ranks above the song's own; nil keeps the song as it is.
    /// When the song's own platform cannot play it either, the highest-ranked
    /// platform that lists it wins, so a paid song follows the order too.
    /// Every ranked platform is asked at once and the answer follows the order.
    func preferredVersion(of track: Track) async -> Track? {
        guard !track.isCloud, !track.isGoCoLocal else { return nil }
        let candidates = Self.ranked(above: track.provider, in: preferredProviders(for: track))
        guard !candidates.isEmpty else { return nil }
        let ownPlays = canPlay(track)
        let lookups = candidates.map { provider in
            (provider, Task { try? await self.version(of: track, on: provider) })
        }
        let found = try? await UnblockResolver.withTimeout(Self.preferenceTimeout) { @MainActor in
            var listed: Track?
            for (_, lookup) in lookups {
                guard let version = await lookup.value else { continue }
                if self.canPlay(version) { return version }
                if listed == nil, !ownPlays { listed = version }
            }
            return listed
        }
        return found ?? nil
    }

    /// The platforms that outrank `provider`; all of them when it is not ranked.
    nonisolated static func ranked(above provider: MusicProvider, in order: [MusicProvider]) -> [MusicProvider] {
        guard let index = order.firstIndex(of: provider) else { return order }
        return Array(order[..<index])
    }

    func isMissing(_ track: Track, on provider: MusicProvider) -> Bool {
        missing.contains(Key(provider: provider, trackID: track.id))
    }

    /// Looks the song up ahead of time, so the menu can tell which platforms have it.
    func prepare(_ track: Track) async {
        await withTaskGroup(of: Void.self) { group in
            for provider in providers(for: track) {
                group.addTask { _ = try? await self.version(of: track, on: provider) }
            }
        }
    }

    /// Throws `notFound` when the platform answered without this song.
    func version(of track: Track, on provider: MusicProvider) async throws -> Track {
        if provider == track.provider { return track }
        let key = Key(provider: provider, trackID: track.id)
        if let match = matches[key] { return match }
        if missing.contains(key) { throw Failure.notFound }
        if let lookup = lookups[key] { return try await lookup.value }
        let lookup = Task { try await search(track, on: provider) }
        lookups[key] = lookup
        defer { lookups[key] = nil }
        do {
            let match = try await lookup.value
            matches[key] = match
            // Coming back returns to the very song that was left.
            matches[Key(provider: track.provider, trackID: match.id)] = track
            return match
        } catch Failure.notFound {
            missing.insert(key)
            throw Failure.notFound
        }
    }

    /// Matched exactly as search results are merged: another recording is worse than none.
    private func search(_ track: Track, on provider: MusicProvider) async throws -> Track {
        guard let identity = SearchIdentity.song(track) else { throw Failure.notFound }
        let keyword = [track.name, track.artists.first?.name ?? ""].joined(separator: " ")
        let found = try await fetch(provider, keyword, .songs, 30, 0).songs ?? []
        let same = found.filter { SearchIdentity.song($0).map(identity.matches) == true }
        guard let match = same.first(where: canPlay) ?? same.first else { throw Failure.notFound }
        return match
    }

    #if os(iOS)
    /// Continues the current song from another platform.
    func switchCurrent(_ track: Track, to provider: MusicProvider, player: PlayerService) async {
        guard provider != track.provider, switchingTo == nil else { return }
        switchingTo = provider
        defer { switchingTo = nil }
        do {
            let version = try await version(of: track, on: provider)
            guard player.currentTrack?.id == track.id else { return }
            player.continueCurrent(as: version)
        } catch is CancellationError {
        } catch Failure.notFound {
            ToastCenter.shared.show(String(localized: "\(provider.name) 中未找到这首歌"))
        } catch {
            ToastCenter.shared.show(error.localizedDescription)
        }
    }
    #endif
}
