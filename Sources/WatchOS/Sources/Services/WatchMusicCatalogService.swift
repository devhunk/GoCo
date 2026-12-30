import Combine
import GoCoMusicKit
import Foundation

/// A playlist paired with the platform it originated from.
struct WatchProviderPlaylist: Identifiable, Hashable {
    let provider: MusicProvider
    let summary: PlaylistSummary

    var id: Int { summary.id }
    var name: String { summary.name }
    var coverURL: String? { summary.coverURL }
    var trackCount: Int { summary.trackCount }
    var isLikedSongsList: Bool { summary.isLikedSongsList }
    var isSubscribed: Bool { summary.subscribed }
}

/// Structured library playlists aggregated across all signed-in platforms.
struct WatchLibraryPlaylists: Equatable {
    let pinnedPlaylists: [WatchProviderPlaylist]
    let likedPlaylists: [WatchProviderPlaylist]
    let createdPlaylists: [WatchProviderPlaylist]
    let subscribedPlaylists: [WatchProviderPlaylist]

    var allPlaylists: [WatchProviderPlaylist] {
        var seen = Set<Int>()
        return (pinnedPlaylists + likedPlaylists + createdPlaylists + subscribedPlaylists)
            .filter { seen.insert($0.id).inserted }
    }

    var isEmpty: Bool {
        pinnedPlaylists.isEmpty && likedPlaylists.isEmpty
            && createdPlaylists.isEmpty && subscribedPlaylists.isEmpty
    }

    static let empty = WatchLibraryPlaylists(
        pinnedPlaylists: [],
        likedPlaylists: [],
        createdPlaylists: [],
        subscribedPlaylists: []
    )
}

enum WatchCatalogError: LocalizedError {
    case signInRequired
    case unavailable
    case invalidPlaylist

    var errorDescription: String? {
        switch self {
        case .signInRequired: return "请先在 iPhone 上登录音乐账户并同步至 Apple Watch"
        case .unavailable: return "无可用音乐内容"
        case .invalidPlaylist: return "播放列表信息无效，请刷新后重试"
        }
    }
}

/// Pure deduplication & interleaving helper for multi-platform recommendation feeds.
enum WatchCatalogDeduplicator {
    /// Interleaves per-platform track lists in `platformOrder` and deduplicates
    /// both by exact track ID and cross-platform `SearchIdentity.song(_:)`.
    /// When duplicates collide across platforms, prefers playable tracks.
    @MainActor
    static func mergeRecommendations(
        _ listsByProvider: [MusicProvider: [Track]],
        platformOrder: [MusicProvider],
        canPlay: @MainActor (Track) -> Bool = AggregateSearch.isPlayable
    ) -> [Track] {
        let orderedProviders = platformOrder.filter { listsByProvider[$0]?.isEmpty == false }
            + listsByProvider.keys.filter { !platformOrder.contains($0) && listsByProvider[$0]?.isEmpty == false }
        let orderedLists = orderedProviders.compactMap { listsByProvider[$0] }
        guard !orderedLists.isEmpty else { return [] }

        let maxCount = orderedLists.map(\.count).max() ?? 0
        var result: [Track] = []
        var seenIDs = Set<Int>()
        var identities: [SearchIdentity?] = []
        var buckets: [String: [Int]] = [:]

        for row in 0..<maxCount {
            for list in orderedLists where list.indices.contains(row) {
                let candidate = list[row]
                guard seenIDs.insert(candidate.id).inserted else { continue }

                let identity = SearchIdentity.song(candidate)
                if let identity, let existingIndex = matchingIndex(
                    for: identity,
                    identities: identities,
                    buckets: buckets
                ) {
                    // Upgrade unplayable entry if the duplicate on another platform is playable.
                    if !canPlay(result[existingIndex]), canPlay(candidate) {
                        result[existingIndex] = candidate
                    }
                    continue
                }

                let index = result.count
                result.append(candidate)
                identities.append(identity)
                for key in identity?.buckets ?? [] {
                    buckets[key, default: []].append(index)
                }
            }
        }
        return result
    }

    private static func matchingIndex(
        for identity: SearchIdentity,
        identities: [SearchIdentity?],
        buckets: [String: [Int]]
    ) -> Int? {
        let indices = Set(identity.buckets.flatMap { buckets[$0] ?? [] }).sorted()
        return indices.first { identities[$0]?.matches(identity) == true }
    }
}

/// Unified 5-platform catalog facade over `GoCoMusicKit` for watchOS.
/// Returns canonical `Track`, `PlaylistSummary`, and `LyricResponse` models
/// without per-platform switching.
@MainActor
final class WatchMusicCatalogService: ObservableObject {
    static let shared = WatchMusicCatalogService()

    @Published private(set) var searchHistory: [String] = []
    @Published private(set) var pinnedPlaylistIDs: [Int] = []
    @Published private(set) var lastWarning: String?
    @Published private(set) var searchFailedProviders: Set<MusicProvider> = []

    /// Lightweight per-provider liked track ID cache (45s TTL).
    private struct LikedCacheEntry {
        var ids: Set<Int>
        let expiresAt: Date
    }

    private let defaults: UserDefaults
    private let searchHistoryKey = "watch.catalog.searchHistory.v1"
    private let pinnedPlaylistsKey = "watch.catalog.pinnedPlaylistIDs.v1"
    private let maxSearchHistoryCount = 15
    private let likedCacheTTL: TimeInterval = 45
    private let maxWatchPlaylistTracks = 500

    private var likedCache: [MusicProvider: LikedCacheEntry] = [:]
    private var likedRevision: [MusicProvider: Int] = [:]
    private var cachedNeteaseUserID: Int?
    private var aggregateSearch: AggregateSearch?
    private var qishuiFMState: QishuiFeedState?
    private var pluginPlaylistRawIDs: [Int: (provider: MusicProvider, rawID: Int64)] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.searchHistory = defaults.stringArray(forKey: searchHistoryKey) ?? []
        self.pinnedPlaylistIDs = (defaults.array(forKey: pinnedPlaylistsKey) as? [Int]) ?? []
    }

    // MARK: - Active Providers

    /// Signed-in platforms ordered by user preference (`GoCoMusicKitHooks.platformOrderProvider`).
    var signedInProviders: [MusicProvider] {
        let ordered = GoCoMusicKitHooks.platformOrderProvider()
        let synced = Set(WatchAccountStore.shared.accounts.map(\.provider))
        return ordered.filter { provider in
            if MusicProvider.hasLiveSession(provider) { return true }
            return synced.contains(provider)
                && PluginSourceDirectory.shared.descriptor(for: provider) != nil
                && WatchCompanionClient.shared.isReachable
        }
    }

    /// Signed-in platforms are preferred without dropping guest-capable providers.
    var searchableProviders: [MusicProvider] {
        let pluginProviders = Set(PluginSourceDirectory.shared.providers)
        let enabledPlugins = pluginProviders.filter { provider in
            WatchCompanionClient.shared.pluginCatalog.allowsSearch(sourceID: provider.rawValue)
        }
        let signedIn = signedInProviders.filter { !pluginProviders.contains($0) }
        return signedIn + pluginProviders.filter {
            enabledPlugins.contains($0)
        }.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        } + GoCoMusicKitHooks.platformOrderProvider().filter {
            !signedIn.contains($0)
                && !pluginProviders.contains($0)
                && !enabledPlugins.contains($0)
        }
    }

    /// Call whenever accounts change so cached NetEase UID, FM cursors, and favorite caches refresh.
    func handleAccountsChanged() {
        cachedNeteaseUserID = nil
        likedCache.removeAll()
        likedRevision.removeAll()
        qishuiFMState = nil
        aggregateSearch?.reset()
        aggregateSearch = nil
    }

    // MARK: - Personal FM / Radio

    /// Fetches a batch of Personal FM tracks using NetEase or Qishui (or other signed-in FM providers).
    func fetchPersonalFM() async throws -> [Track] {
        let providers = signedInProviders
        guard !providers.isEmpty else { throw WatchCatalogError.signInRequired }

        // Prefer NetEase and Qishui first when signed in, then remaining FM-capable platforms in order.
        let prioritized = prioritizeFMProviders(providers)
        var lastError: Error?

        for provider in prioritized {
            do {
                let tracks = try await fetchFMTracks(from: provider)
                if !tracks.isEmpty {
                    tracks.forEach { PlatformMusicAPI.shared.restore($0) }
                    return tracks
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        if let lastError { throw lastError }
        throw WatchCatalogError.unavailable
    }

    private func prioritizeFMProviders(_ signedIn: [MusicProvider]) -> [MusicProvider] {
        var result: [MusicProvider] = []
        for preferred: MusicProvider in [.netease, .qishui] where signedIn.contains(preferred) {
            result.append(preferred)
        }
        for provider in signedIn where !result.contains(provider) && provider.supports(.personalFM) {
            result.append(provider)
        }
        return result
    }

    private func fetchFMTracks(from provider: MusicProvider) async throws -> [Track] {
        if MusicProvider.hasLiveSession(provider) {
            do {
                let tracks = try await fetchNativeFMTracks(from: provider)
                if !tracks.isEmpty { return tracks }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard PluginSourceDirectory.shared.descriptor(for: provider) != nil,
                      WatchCompanionClient.shared.isReachable else { throw error }
            }
        }
        if PluginSourceDirectory.shared.descriptor(for: provider) != nil,
           WatchCompanionClient.shared.isReachable {
            let response = try await WatchCompanionClient.shared.requestPluginCatalog(
                sourceID: provider.rawValue,
                action: .personalFM
            )
            return response.tracks ?? []
        }
        return []
    }

    private func fetchNativeFMTracks(from provider: MusicProvider) async throws -> [Track] {
        switch provider {
        case .netease:
            return try await MusicProviderContext.scope(.netease) {
                try await NeteaseAPI.personalFM()
            }
        case .qishui:
            let api = QishuiMusicAPI.shared
            let state = qishuiFMState ?? api.feedState(.scene(.defaultRecommendation))
            let page = try await api.feedPage(state)
            qishuiFMState = page.state
            return try PlatformMusicAPI.shared.tracks(page.songs)
        case .qq, .kugou, .bodian:
            guard provider.supports(.personalFM) else { return [] }
            return try await MusicProviderContext.scope(provider) {
                try await PlatformMusicAPI.shared.recommendations(fm: true)
            }
        default:
            return []
        }
    }

    // MARK: - Aggregated Daily Recommendations

    /// Fetches, merges, and deduplicates daily recommendations across ALL signed-in platforms.
    func fetchAggregatedDailyRecommendations(afresh: Bool = false) async throws -> [Track] {
        let providers = signedInProviders
        guard !providers.isEmpty else { throw WatchCatalogError.signInRequired }
        lastWarning = nil

        let outcomes = await withTaskGroup(of: (MusicProvider, Result<[Track], Error>).self) { group in
            for provider in providers {
                group.addTask { @MainActor [weak self] in
                    guard let self else { return (provider, .failure(CancellationError())) }
                    do {
                        let tracks = try await self.fetchDailyRecommendations(for: provider, afresh: afresh)
                        return (provider, .success(tracks))
                    } catch {
                        return (provider, .failure(error))
                    }
                }
            }
            var map: [MusicProvider: Result<[Track], Error>] = [:]
            for await (provider, result) in group {
                map[provider] = result
            }
            return map
        }

        try Task.checkCancellation()

        var listsByProvider: [MusicProvider: [Track]] = [:]
        var failed: [MusicProvider] = []
        var firstError: Error?

        for provider in providers {
            switch outcomes[provider] {
            case .success(let tracks)?:
                if !tracks.isEmpty { listsByProvider[provider] = tracks }
            case .failure(let error)?:
                if error is CancellationError { throw CancellationError() }
                failed.append(provider)
                firstError = firstError ?? error
            case nil:
                break
            }
        }

        if listsByProvider.isEmpty, let firstError {
            throw firstError
        }

        if !failed.isEmpty {
            let names = failed.map(\.name).joined(separator: "、")
            lastWarning = "部分平台的推荐内容无法载入（\(names)）"
        }

        let merged = WatchCatalogDeduplicator.mergeRecommendations(
            listsByProvider,
            platformOrder: providers
        )
        merged.forEach { PlatformMusicAPI.shared.restore($0) }
        return merged
    }

    private func fetchDailyRecommendations(for provider: MusicProvider, afresh: Bool) async throws -> [Track] {
        if MusicProvider.hasLiveSession(provider) {
            do {
                let tracks = try await fetchNativeDailyRecommendations(for: provider, afresh: afresh)
                if !tracks.isEmpty { return tracks }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard PluginSourceDirectory.shared.descriptor(for: provider) != nil,
                      WatchCompanionClient.shared.isReachable else { throw error }
            }
        }
        if PluginSourceDirectory.shared.descriptor(for: provider) != nil,
           WatchCompanionClient.shared.isReachable {
            let response = try await WatchCompanionClient.shared.requestPluginCatalog(
                sourceID: provider.rawValue,
                action: .dailySongs
            )
            return response.tracks ?? []
        }
        return []
    }

    private func fetchNativeDailyRecommendations(for provider: MusicProvider, afresh: Bool) async throws -> [Track] {
        switch provider {
        case .netease:
            return try await MusicProviderContext.scope(.netease) {
                try await NeteaseAPI.dailyRecommendSongs(afresh: afresh)
            }
        case .qq:
            return try await MusicProviderContext.scope(.qq) {
                if let daily = try? await PlatformMusicAPI.shared.qqDailySongs(), !daily.isEmpty {
                    return daily
                }
                return try await PlatformMusicAPI.shared.recommendations(fm: false)
            }
        case .kugou, .bodian:
            return try await MusicProviderContext.scope(provider) {
                try await PlatformMusicAPI.shared.recommendations(fm: false)
            }
        case .qishui:
            let api = QishuiMusicAPI.shared
            let state = api.feedState(.scene(.defaultRecommendation))
            let page = try await api.feedPage(state)
            return try PlatformMusicAPI.shared.tracks(page.songs)
        default:
            return []
        }
    }

    // MARK: - Recent History

    /// Merges local device playback history with remote recent plays across signed-in platforms.
    func fetchRecentHistory(limit: Int = 50) async -> [RecentSongPlayRecord] {
        await LocalPlaybackHistory.shared.load()
        var combined = LocalPlaybackHistory.shared.records

        let remoteProviders = signedInProviders.filter { $0.supports(.recentPlays) }
        if !remoteProviders.isEmpty {
            let remoteRecords = await withTaskGroup(of: [RecentSongPlayRecord].self) { group in
                for provider in remoteProviders {
                    group.addTask { @MainActor in
                        (try? await MusicProviderContext.scope(provider) {
                            try await NeteaseAPI.recentSongs(limit: min(limit, 50))
                        }) ?? []
                    }
                }
                var all: [RecentSongPlayRecord] = []
                for await batch in group { all.append(contentsOf: batch) }
                return all
            }
            combined.append(contentsOf: remoteRecords)
        }

        // Keep the newest timestamp per track ID.
        var latestByID: [Int: RecentSongPlayRecord] = [:]
        for record in combined {
            if let existing = latestByID[record.song.id], existing.playedAt >= record.playedAt {
                continue
            }
            latestByID[record.song.id] = record
        }

        let sorted = latestByID.values
            .sorted { $0.playedAt > $1.playedAt }
            .prefix(max(limit, 1))
        sorted.forEach { PlatformMusicAPI.shared.restore($0.song) }
        return Array(sorted)
    }

    // MARK: - Playlists

    /// Fetches user library playlists (liked, created, subscribed, and pinned) across all signed-in platforms.
    func fetchPinnedAndLibraryPlaylists() async throws -> WatchLibraryPlaylists {
        let providers = signedInProviders
        guard !providers.isEmpty else { throw WatchCatalogError.signInRequired }
        lastWarning = nil

        let outcomes = await withTaskGroup(of: (MusicProvider, Result<[PlaylistSummary], Error>).self) { group in
            for provider in providers {
                group.addTask { @MainActor [weak self] in
                    guard let self else { return (provider, .failure(CancellationError())) }
                    do {
                        let playlists = try await self.fetchPlaylists(for: provider)
                        return (provider, .success(playlists))
                    } catch {
                        return (provider, .failure(error))
                    }
                }
            }
            var map: [MusicProvider: Result<[PlaylistSummary], Error>] = [:]
            for await (provider, result) in group {
                map[provider] = result
            }
            return map
        }

        try Task.checkCancellation()

        var liked: [WatchProviderPlaylist] = []
        var created: [WatchProviderPlaylist] = []
        var subscribed: [WatchProviderPlaylist] = []
        var byID: [Int: WatchProviderPlaylist] = [:]
        var failed: [MusicProvider] = []
        var firstError: Error?

        for provider in providers {
            switch outcomes[provider] {
            case .success(let lists)?:
                for summary in lists {
                    let wrapped = WatchProviderPlaylist(provider: provider, summary: summary)
                    guard byID[wrapped.id] == nil else { continue }
                    byID[wrapped.id] = wrapped
                    if summary.isLikedSongsList {
                        liked.append(wrapped)
                    } else if summary.subscribed {
                        subscribed.append(wrapped)
                    } else {
                        created.append(wrapped)
                    }
                }
            case .failure(let error)?:
                if error is CancellationError { throw CancellationError() }
                failed.append(provider)
                firstError = firstError ?? error
            case nil:
                break
            }
        }

        if byID.isEmpty, let firstError {
            throw firstError
        }

        if !failed.isEmpty {
            let names = failed.map(\.name).joined(separator: "、")
            lastWarning = "部分平台的播放列表无法载入（\(names)）"
        }

        let pinned = pinnedPlaylistIDs.compactMap { byID[$0] }
        let pinnedSet = Set(pinned.map(\.id))

        return WatchLibraryPlaylists(
            pinnedPlaylists: pinned,
            likedPlaylists: liked.filter { !pinnedSet.contains($0.id) },
            createdPlaylists: created.filter { !pinnedSet.contains($0.id) },
            subscribedPlaylists: subscribed.filter { !pinnedSet.contains($0.id) }
        )
    }

    func fetchLibraryPlaylists() async throws -> [PlaylistSummary] {
        try await fetchPinnedAndLibraryPlaylists().allPlaylists.map(\.summary)
    }

    func isPinned(playlistID: Int) -> Bool {
        pinnedPlaylistIDs.contains(playlistID)
    }

    func togglePinned(playlistID: Int) {
        if let index = pinnedPlaylistIDs.firstIndex(of: playlistID) {
            pinnedPlaylistIDs.remove(at: index)
        } else {
            pinnedPlaylistIDs.insert(playlistID, at: 0)
        }
        defaults.set(pinnedPlaylistIDs, forKey: pinnedPlaylistsKey)
    }

    private func fetchPlaylists(for provider: MusicProvider) async throws -> [PlaylistSummary] {
        if MusicProvider.hasLiveSession(provider) {
            do {
                let lists = try await fetchNativePlaylists(for: provider)
                if !lists.isEmpty || PluginSourceDirectory.shared.descriptor(for: provider) == nil {
                    return lists
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard PluginSourceDirectory.shared.descriptor(for: provider) != nil,
                      WatchCompanionClient.shared.isReachable else { throw error }
            }
        }
        if PluginSourceDirectory.shared.descriptor(for: provider) != nil,
           WatchCompanionClient.shared.isReachable {
            let response = try await WatchCompanionClient.shared.requestPluginCatalog(
                sourceID: provider.rawValue,
                action: .userPlaylists
            )
            let summaries = response.playlists ?? []
            var mapped: [PlaylistSummary] = []
            for item in summaries {
                pluginPlaylistRawIDs[item.watchID] = (provider, item.rawID)
                var object: [String: Any] = [
                    "id": item.watchID,
                    "name": item.name,
                    "trackCount": item.trackCount,
                    "playCount": 0,
                    "subscribed": item.subscribed,
                    "specialType": item.isLikedSongsList ? 5 : 0
                ]
                if let cover = item.coverURL {
                    object["coverImgUrl"] = cover
                }
                if let data = try? JSONSerialization.data(withJSONObject: object),
                   let summary = try? JSONDecoder().decode(PlaylistSummary.self, from: data) {
                    mapped.append(summary)
                }
            }
            return mapped
        }
        throw WatchCatalogError.signInRequired
    }

    private func fetchNativePlaylists(for provider: MusicProvider) async throws -> [PlaylistSummary] {
        if provider == .netease {
            guard let uid = try await resolveNeteaseUserID() else {
                throw WatchCatalogError.signInRequired
            }
            return try await MusicProviderContext.scope(.netease) {
                try await NeteaseAPI.userPlaylists(uid: uid, limit: 200, offset: 0)
            }
        }
        return try await MusicProviderContext.scope(provider) {
            try await PlatformMusicAPI.shared.userPlaylists()
        }
    }

    /// Loads tracks for a playlist from its owning platform, hydrating NetEase track IDs when needed.
    func fetchPlaylistTracks(_ playlist: PlaylistSummary) async throws -> [Track] {
        try await fetchPlaylistTracks(playlistID: playlist.id, provider: nil)
    }

    func fetchPlaylistTracks(_ playlist: WatchProviderPlaylist) async throws -> [Track] {
        try await fetchPlaylistTracks(playlistID: playlist.id, provider: playlist.provider)
    }

    func fetchPlaylistTracks(playlistID: Int, provider: MusicProvider? = nil) async throws -> [Track] {
        if let mapped = pluginPlaylistRawIDs[playlistID],
           WatchCompanionClient.shared.isReachable {
            let response = try await WatchCompanionClient.shared.requestPluginCatalog(
                sourceID: mapped.provider.rawValue,
                action: .playlistTracks(rawPlaylistID: mapped.rawID)
            )
            let tracks = response.tracks ?? []
            tracks.forEach { PlatformMusicAPI.shared.restore($0) }
            return tracks
        }
        let owner = provider ?? PlatformMusicAPI.shared.provider(ofID: playlistID) ?? (playlistID > 0 ? .netease : nil)
        guard let owner else { throw WatchCatalogError.invalidPlaylist }
        if !MusicProvider.hasLiveSession(owner),
           PluginSourceDirectory.shared.descriptor(for: owner) != nil,
           WatchCompanionClient.shared.isReachable {
            let rawID = pluginPlaylistRawIDs[playlistID]?.rawID ?? Int64(playlistID)
            let response = try await WatchCompanionClient.shared.requestPluginCatalog(
                sourceID: owner.rawValue,
                action: .playlistTracks(rawPlaylistID: rawID)
            )
            let tracks = response.tracks ?? []
            tracks.forEach { PlatformMusicAPI.shared.restore($0) }
            return tracks
        }

        let response = try await MusicProviderContext.scope(owner) {
            try await NeteaseAPI.playlistDetail(id: playlistID)
        }

        let detail = response.playlist
        guard owner == .netease, !detail.trackIds.isEmpty else {
            detail.tracks.forEach { PlatformMusicAPI.shared.restore($0) }
            return detail.tracks
        }

        let orderedIDs = Array(detail.trackIds.prefix(maxWatchPlaylistTracks).map(\.id))
        var tracksByID = Dictionary(detail.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let missing = orderedIDs.filter { tracksByID[$0] == nil }

        if !missing.isEmpty {
            for start in stride(from: 0, to: missing.count, by: 100) {
                try Task.checkCancellation()
                let batch = Array(missing[start..<min(start + 100, missing.count)])
                let hydrated = try await MusicProviderContext.scope(.netease) {
                    try await NeteaseAPI.songDetails(ids: batch)
                }
                for song in hydrated.songs {
                    tracksByID[song.id] = song
                }
            }
        }

        return orderedIDs.compactMap { tracksByID[$0] }
    }

    // MARK: - Aggregated Search, History & Hot Keywords

    /// Searches tracks across all active platforms via `AggregateSearch` and records query history.
    func search(query: String, provider: MusicProvider? = nil, limit: Int = 30, offset: Int = 0) async throws -> [Track] {
        if let provider, PluginSourceDirectory.shared.descriptor(for: provider) != nil {
            if WatchCompanionClient.shared.isReachable,
               WatchCompanionClient.shared.pluginCatalog.allowsSearch(sourceID: provider.rawValue) {
                let tracks = try await WatchCompanionClient.shared.searchPlugin(
                    sourceID: provider.rawValue,
                    keyword: query,
                    limit: limit,
                    offset: offset
                )
                tracks.forEach { PlatformMusicAPI.shared.restore($0) }
                if offset == 0 { recordSearchHistory(query) }
                return tracks
            }
            if !provider.usesNativeClient {
                throw WatchCatalogError.unavailable
            }
        }
        let result: NeteaseAPI.SearchResult
        if let provider {
            if offset == 0 { recordSearchHistory(query) }
            result = try await AggregateSearch.request(provider, query, .songs, limit, offset)
        } else {
            result = try await searchResult(query: query, type: .songs, limit: limit, offset: offset)
        }
        let songs = result.songs ?? []
        songs.forEach { PlatformMusicAPI.shared.restore($0) }
        return songs
    }

    func searchResult(
        query: String,
        type: NeteaseAPI.SearchType = .songs,
        limit: Int = 30,
        offset: Int = 0
    ) async throws -> NeteaseAPI.SearchResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return NeteaseAPI.SearchResult(
                songs: [], albums: [], artists: [], playlists: [],
                songCount: 0, albumCount: 0, artistCount: 0, playlistCount: 0
            )
        }
        if offset == 0 { recordSearchHistory(trimmed) }

        let engine = currentAggregateSearch()
        let result = try await engine.search(trimmed, type, limit, offset)
        searchFailedProviders = engine.failedProviders
        if !searchFailedProviders.isEmpty {
            let names = searchFailedProviders.map(\.name).joined(separator: "、")
            lastWarning = "部分平台无法搜索（\(names)）"
        } else {
            lastWarning = nil
        }
        return result
    }

    func resetSearch() {
        aggregateSearch?.reset()
        searchFailedProviders = []
    }

    func recordSearchHistory(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = searchHistory.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        updated.insert(trimmed, at: 0)
        if updated.count > maxSearchHistoryCount {
            updated = Array(updated.prefix(maxSearchHistoryCount))
        }
        searchHistory = updated
        defaults.set(updated, forKey: searchHistoryKey)
    }

    func removeSearchHistory(_ query: String) {
        searchHistory.removeAll { $0 == query }
        defaults.set(searchHistory, forKey: searchHistoryKey)
    }

    func clearSearchHistory() {
        searchHistory = []
        defaults.removeObject(forKey: searchHistoryKey)
    }

    /// Fetches hot keywords across active platforms, deduplicated and capped to `limit`.
    func fetchHotKeywords(limit: Int = 10) async -> [String] {
        await loadKeywords(keyword: "", limit: limit)
    }

    /// Fetches live search suggestions for a typed prefix.
    func fetchSearchSuggestions(for keyword: String, limit: Int = 8) async -> [String] {
        await loadKeywords(keyword: keyword, limit: limit)
    }

    private func loadKeywords(keyword: String, limit: Int) async -> [String] {
        let providers = searchableProviders.filter { $0.supports(.searchSuggestions) }
        guard !providers.isEmpty else { return [] }

        let collected = await withTaskGroup(of: (Int, [String]).self) { group in
            for (index, provider) in providers.enumerated() {
                group.addTask {
                    let words = (try? await MusicProviderContext.scope(provider) {
                        try await SearchKeywords.load(provider: provider, keyword: keyword, limit: limit)
                    }) ?? []
                    return (index, words)
                }
            }
            var ordered: [Int: [String]] = [:]
            for await (index, words) in group { ordered[index] = words }
            return providers.indices.flatMap { ordered[$0] ?? [] }
        }

        return SearchKeywords.unique(collected, excluding: keyword.trimmingCharacters(in: .whitespacesAndNewlines), limit: limit)
    }

    private func currentAggregateSearch() -> AggregateSearch {
        if let aggregateSearch { return aggregateSearch }
        let search = AggregateSearch(providers: { [weak self] in
            self?.searchableProviders ?? GoCoMusicKitHooks.platformOrderProvider()
        }, fetch: { provider, keyword, type, limit, offset in
            if PluginSourceDirectory.shared.descriptor(for: provider) != nil {
                if WatchCompanionClient.shared.isReachable,
                   WatchCompanionClient.shared.pluginCatalog.allowsSearch(sourceID: provider.rawValue) {
                    let tracks = try await WatchCompanionClient.shared.searchPlugin(
                        sourceID: provider.rawValue,
                        keyword: keyword,
                        limit: limit,
                        offset: offset
                    )
                    return NeteaseAPI.SearchResult(
                        songs: tracks, albums: nil, artists: nil, playlists: nil,
                        songCount: tracks.count, albumCount: nil, artistCount: nil, playlistCount: nil
                    )
                }
                if !provider.usesNativeClient {
                    throw WatchCatalogError.unavailable
                }
            }
            return try await AggregateSearch.request(provider, keyword, type, limit, offset)
        })
        aggregateSearch = search
        return search
    }

    // MARK: - Lyrics

    /// Fetches canonical `LyricResponse` for any of the 5 platforms.
    func fetchLyrics(for track: Track) async throws -> LyricResponse {
        let provider = track.provider
        if provider != .netease {
            PlatformMusicAPI.shared.restore(track)
        }
        if PluginSourceDirectory.shared.descriptor(for: provider) != nil {
            if WatchCompanionClient.shared.isReachable {
                if let lyric = try? await WatchCompanionClient.shared.fetchPluginLyrics(for: track) {
                    return lyric
                }
            }
            if !provider.usesNativeClient {
                return try await WatchCompanionClient.shared.fetchPluginLyrics(for: track)
            }
        }
        do {
            if provider == .netease {
                return try await MusicProviderContext.scope(.netease) {
                    try await NeteaseAPI.lyric(id: track.id)
                }
            }
            return try await MusicProviderContext.scope(provider) {
                try await PlatformMusicAPI.shared.lyric(id: track.id)
            }
        } catch QishuiError.noLyrics {
            return Self.emptyLyricResponse
        }
    }

    private static let emptyLyricResponse: LyricResponse = {
        let data = Data(#"{"nolyric":true}"#.utf8)
        return (try? JSONDecoder().decode(LyricResponse.self, from: data))
            ?? ProviderLyricText.instrumentalResponse()
    }()

    // MARK: - Favorites (45s per-provider TTL cache)

    /// Synchronous peek at cached favorite status; returns `nil` if cache is cold or expired.
    func cachedIsFavorite(_ track: Track) -> Bool? {
        guard let entry = likedCache[track.provider], entry.expiresAt > Date() else { return nil }
        return entry.ids.contains(track.id)
    }

    /// Checks whether `track` is liked on its origin platform using a 45-second per-provider TTL cache.
    func isFavorite(_ track: Track) async throws -> Bool {
        let provider = track.provider
        let isPluginReachable = PluginSourceDirectory.shared.descriptor(for: provider) != nil
            && WatchCompanionClient.shared.isReachable
        guard (MusicProvider.hasLiveSession(provider) || isPluginReachable),
              provider.supports(.likedSongs) else { return false }

        if let entry = likedCache[provider], entry.expiresAt > Date() {
            return entry.ids.contains(track.id)
        }

        let revision = likedRevision[provider, default: 0]
        let ids: [Int]
        if MusicProvider.hasLiveSession(provider) {
            if provider == .netease {
                guard let uid = try await resolveNeteaseUserID() else { return false }
                ids = try await MusicProviderContext.scope(.netease) {
                    try await NeteaseAPI.likedTrackIDs(uid: uid)
                }
            } else {
                ids = try await MusicProviderContext.scope(provider) {
                    try await PlatformMusicAPI.shared.favorites().map(\.id)
                }
            }
        } else {
            let response = try await WatchCompanionClient.shared.requestPluginCatalog(
                sourceID: provider.rawValue,
                action: .likedTrackIDs
            )
            ids = response.likedTrackIDs ?? []
        }

        let set = Set(ids)
        if likedRevision[provider, default: 0] == revision {
            likedCache[provider] = LikedCacheEntry(
                ids: set,
                expiresAt: Date().addingTimeInterval(likedCacheTTL)
            )
        }
        return set.contains(track.id)
    }

    /// Updates favorite state on the track's origin platform and updates the local TTL cache immediately.
    func setFavorite(_ track: Track, desired: Bool) async throws {
        let provider = track.provider
        let isPluginReachable = PluginSourceDirectory.shared.descriptor(for: provider) != nil
            && WatchCompanionClient.shared.isReachable
        guard MusicProvider.hasLiveSession(provider) || isPluginReachable else { throw WatchCatalogError.signInRequired }
        guard provider.supportsFavoriteChanges else { throw MusicProviderError.unsupported }

        if provider != .netease {
            PlatformMusicAPI.shared.restore(track)
        }

        if MusicProvider.hasLiveSession(provider) {
            try await MusicProviderContext.scope(provider) {
                try await NeteaseAPI.likeTrack(id: track.id, like: desired)
            }
        } else {
            _ = try await WatchCompanionClient.shared.requestPluginCatalog(
                sourceID: provider.rawValue,
                action: .setFavorite(track: track, desired: desired)
            )
        }

        likedRevision[provider, default: 0] += 1
        if var entry = likedCache[provider] {
            if desired { entry.ids.insert(track.id) }
            else { entry.ids.remove(track.id) }
            likedCache[provider] = LikedCacheEntry(
                ids: entry.ids,
                expiresAt: Date().addingTimeInterval(likedCacheTTL)
            )
        }
    }

    func invalidateFavoriteCache(for provider: MusicProvider? = nil) {
        if let provider {
            likedCache.removeValue(forKey: provider)
            likedRevision[provider, default: 0] += 1
        } else {
            likedCache.removeAll()
            for provider in MusicProvider.allCases {
                likedRevision[provider, default: 0] += 1
            }
        }
    }

    // MARK: - Helpers

    private func resolveNeteaseUserID() async throws -> Int? {
        if let cachedNeteaseUserID, cachedNeteaseUserID > 0 { return cachedNeteaseUserID }
        if let watchAccount = WatchAccountStore.shared.accounts.first(where: { $0.provider == .netease }),
           let id = Int(watchAccount.userID), id > 0 {
            cachedNeteaseUserID = id
            return id
        }
        if let live = MusicAccountManager.shared.liveUserID(of: .netease), let id = Int(live), id > 0 {
            cachedNeteaseUserID = id
            return id
        }
        if let saved = MusicAccountManager.shared.accounts.last(where: { $0.provider == .netease }),
           let id = Int(saved.userID), id > 0 {
            cachedNeteaseUserID = id
            return id
        }
        guard NeteaseClient.shared.isLoggedIn else { return nil }
        let profile = try await MusicProviderContext.scope(.netease) {
            try await NeteaseAPI.userAccount()
        }
        if let id = profile?.userId, id > 0 {
            cachedNeteaseUserID = id
            return id
        }
        return nil
    }
}
