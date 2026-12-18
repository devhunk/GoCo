#if os(iOS)
import GoCoMusicKit
import Foundation

public enum GoCoPickerFilter: String, CaseIterable, Equatable, Sendable {
    case all
    case favorites
    case playlists
    case local
}

public struct GoCoPickerTrack: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let track: Track
    public let sourceName: String
    public let localArtworkFileName: String?
    public let localByteCount: Int64?

    public var artworkURL: URL? {
        if let localArtworkFileName {
            return LocalTrackLibrary.shared.directory
                .appendingPathComponent("artwork", isDirectory: true)
                .appendingPathComponent(localArtworkFileName)
        }
        return track.album.picUrl.flatMap(URL.init(string:))
    }

    public init(
        id: String,
        track: Track,
        sourceName: String,
        localArtworkFileName: String? = nil,
        localByteCount: Int64? = nil
    ) {
        self.id = id
        self.track = track
        self.sourceName = sourceName
        self.localArtworkFileName = localArtworkFileName
        self.localByteCount = localByteCount
    }

    public init(record: LocalTrackRecord) {
        let key = "local:\(record.contentHash)"
        self.init(
            id: key,
            track: record.track,
            sourceName: String(localized: "本地"),
            localArtworkFileName: record.artworkFileName,
            localByteCount: record.byteCount
        )
    }

    public init(track: Track) {
        let canonical = track.resolvedForCurrentDevice()
        let key = canonical.isGoCoLocal
            ? (canonical.watchIdentityKey ?? "local:\(canonical.id)")
            : (canonical.platformIdentityKey ?? "\(canonical.provider.rawValue):\(canonical.id)")
        self.init(
            id: key,
            track: canonical,
            sourceName: canonical.isGoCoLocal ? String(localized: "本地") : canonical.provider.name
        )
    }

    public func toPlaylistMember(localByID: [Int: LocalTrackRecord]) -> GoCoPlaylistMember {
        if track.isGoCoLocal, let record = localByID[track.id] {
            return GoCoPlaylistMember(record: record)
        }
        return GoCoPlaylistMember(platformTrack: track)
    }
}

public struct GoCoPickerPlaylist: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case goco(GoCoPlaylist)
        case platform(provider: MusicProvider, summary: PlaylistSummary, accountID: String?)
    }

    public let id: String
    public let title: String
    public let subtitle: String
    public let artworkURL: URL?
    public let isEditable: Bool
    public let canFollow: Bool
    public let isFollowed: Bool
    public let kind: Kind

    public init(gocoPlaylist: GoCoPlaylist, watchCount: Int? = nil, coverURL: URL? = nil) {
        self.id = "goco:\(gocoPlaylist.id)"
        self.title = gocoPlaylist.name
        var parts = ["\(gocoPlaylist.members.count) 首"]
        if let source = gocoPlaylist.followedSource {
            parts.append("跟随 \(source.provider.name)")
        }
        if let watchCount {
            parts.append("手表 \(watchCount)/\(gocoPlaylist.members.count)")
        }
        self.subtitle = parts.joined(separator: " · ")
        self.artworkURL = coverURL
        self.isEditable = true
        self.canFollow = false
        self.isFollowed = gocoPlaylist.followedSource != nil
        self.kind = .goco(gocoPlaylist)
    }

    public init(provider: MusicProvider, summary: PlaylistSummary, accountID: String?, isFollowed: Bool) {
        self.id = "platform:\(provider.rawValue):\(summary.id)"
        self.title = summary.name
        var parts = [provider.name]
        if summary.trackCount > 0 {
            parts.append("\(summary.trackCount) 首")
        }
        if isFollowed {
            parts.append("已跟随")
        }
        self.subtitle = parts.joined(separator: " · ")
        self.artworkURL = summary.coverURL.flatMap(URL.init(string:))
        self.isEditable = false
        self.canFollow = true
        self.isFollowed = isFollowed
        self.kind = .platform(provider: provider, summary: summary, accountID: accountID)
    }
}

@MainActor
public final class GoCoPickerModel: ObservableObject {
    @Published public var query = ""
    @Published public var filter: GoCoPickerFilter = .all
    @Published public var provider: MusicProvider?
    @Published public private(set) var tracks: [GoCoPickerTrack] = []
    @Published public private(set) var playlists: [GoCoPickerPlaylist] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var hasMore = false
    @Published public private(set) var error: String?
    @Published public private(set) var importStatus: String?

    private let importer = LocalAudioImporter()
    private lazy var aggregateSearch = AggregateSearch(providers: { [weak self] in
        if let provider = self?.provider { return [provider] }
        return GoCoMusicKitHooks.platformOrderProvider()
    })
    private var hasBootstrapped = false
    private var searchSongOffset = 0
    private var activeQuery = ""
    private var activeProvider: MusicProvider?
    private var refreshGeneration = 0

    public init() {}

    public func bootstrapIfNeeded() async {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        await PluginManager.shared.bootstrap()
        await AccountStore.shared.bootstrap()
        await AggregateMode.shared.refresh()
    }

    public func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        isLoading = true
        error = nil
        defer {
            if generation == refreshGeneration {
                isLoading = false
            }
        }

        await bootstrapIfNeeded()
        guard generation == refreshGeneration else { return }

        if !trimmed.isEmpty {
            await performSearch(keyword: trimmed, generation: generation)
            return
        }

        activeQuery = ""
        searchSongOffset = 0
        hasMore = false

        switch filter {
        case .all:
            await loadHome(generation: generation)
        case .favorites:
            await loadFavorites(generation: generation)
        case .playlists:
            await loadPlaylists(generation: generation)
        case .local:
            await loadLocal(generation: generation)
        }
    }

    public func loadMore() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == activeQuery, hasMore, !isLoading else { return }
        let generation = refreshGeneration
        do {
            let result = try await aggregateSearch.search(trimmed, .songs, 24, searchSongOffset)
            guard generation == refreshGeneration else { return }
            let incoming = (result.songs ?? []).map(GoCoPickerTrack.init(track:))
            let existingIDs = Set(tracks.map(\.id))
            tracks.append(contentsOf: incoming.filter { !existingIDs.contains($0.id) })
            searchSongOffset += incoming.count
            if let total = result.songCount {
                hasMore = searchSongOffset < total && !incoming.isEmpty
            } else {
                hasMore = incoming.count >= 20
            }
        } catch {
            if generation == refreshGeneration {
                self.error = error.localizedDescription
            }
        }
    }

    // MARK: - Home / Filter Loading

    private func loadHome(generation: Int) async {
        let localRecords = await LocalTrackLibrary.shared.all()
        let gocoLists = await GoCoPlaylistStore.shared.all()
        let platformLists = collectPlatformPlaylists()
        let likedTracks = await fetchAggregatedFavorites(limitPerProvider: 16)
        guard generation == refreshGeneration else { return }

        var mergedTracks: [GoCoPickerTrack] = provider == nil ? localRecords.map(GoCoPickerTrack.init(record:)) : []
        var seen = Set(mergedTracks.map(\.id))
        for item in likedTracks where seen.insert(item.id).inserted {
            mergedTracks.append(item)
        }

        tracks = mergedTracks
        playlists = buildPickerPlaylists(
            gocoLists: provider == nil ? gocoLists : [],
            platformLists: platformLists,
            localRecords: localRecords
        )
    }

    private func loadFavorites(generation: Int) async {
        let liked = await fetchAggregatedFavorites(limitPerProvider: 60)
        guard generation == refreshGeneration else { return }
        tracks = liked
        playlists = []
    }

    private func loadPlaylists(generation: Int) async {
        let localRecords = await LocalTrackLibrary.shared.all()
        let gocoLists = await GoCoPlaylistStore.shared.all()
        await AggregateMode.shared.refresh()
        let platformLists = collectPlatformPlaylists()
        guard generation == refreshGeneration else { return }

        tracks = []
        playlists = buildPickerPlaylists(
            gocoLists: provider == nil ? gocoLists : [],
            platformLists: platformLists,
            localRecords: localRecords
        )
    }

    private func loadLocal(generation: Int) async {
        let localRecords = await LocalTrackLibrary.shared.all()
        guard generation == refreshGeneration else { return }
        tracks = localRecords.map(GoCoPickerTrack.init(record:))
        playlists = []
    }

    private func performSearch(keyword: String, generation: Int) async {
        if activeQuery != keyword || activeProvider != provider {
            aggregateSearch.reset()
            activeQuery = keyword
            activeProvider = provider
            searchSongOffset = 0
        }

        let localRecords = await LocalTrackLibrary.shared.all()
        let gocoLists = await GoCoPlaylistStore.shared.all()
        let includesLocalTracks = provider == nil || filter == .local
        let matchingLocal = localRecords.filter {
            includesLocalTracks && ($0.track.name.localizedStandardContains(keyword)
                || $0.track.artistNames.localizedStandardContains(keyword)
                || $0.track.album.name.localizedStandardContains(keyword))
        }.map(GoCoPickerTrack.init(record:))

        let matchingGoCo = gocoLists.filter {
            provider == nil && $0.name.localizedStandardContains(keyword)
        }

        if filter == .local {
            tracks = matchingLocal
            playlists = []
            hasMore = false
            return
        }

        let needsSongs = filter != .playlists
        let needsPlaylists = filter != .favorites

        async let songsTask: Result<NeteaseAPI.SearchResult, Error>? = needsSongs
            ? {
                do { return .success(try await aggregateSearch.search(keyword, .songs, 24, 0)) }
                catch { return .failure(error) }
            }()
            : nil

        async let playlistsTask: Result<NeteaseAPI.SearchResult, Error>? = needsPlaylists
            ? {
                do { return .success(try await aggregateSearch.search(keyword, .playlists, 12, 0)) }
                catch { return .failure(error) }
            }()
            : nil

        let (songsOutcome, playlistsOutcome) = await (songsTask, playlistsTask)
        guard generation == refreshGeneration else { return }

        var primaryError: Error?

        if let songsOutcome {
            switch songsOutcome {
            case .success(let songsRes):
                let remoteTracks = (songsRes.songs ?? []).map(GoCoPickerTrack.init(track:))
                var combinedTracks = matchingLocal
                var seenTrackIDs = Set(combinedTracks.map(\.id))
                for item in remoteTracks where seenTrackIDs.insert(item.id).inserted {
                    combinedTracks.append(item)
                }
                tracks = combinedTracks
                searchSongOffset = remoteTracks.count
                if let total = songsRes.songCount {
                    hasMore = searchSongOffset < total && !remoteTracks.isEmpty
                } else {
                    hasMore = remoteTracks.count >= 20
                }
            case .failure(let error):
                tracks = matchingLocal
                hasMore = false
                primaryError = error
            }
        } else {
            tracks = []
            hasMore = false
        }

        if let playlistsOutcome {
            switch playlistsOutcome {
            case .success(let playlistsRes):
                let remoteLists: [(MusicProvider, PlaylistSummary)] = (playlistsRes.playlists ?? []).map { summary in
                    let resolvedProvider = self.provider ?? PlatformMusicAPI.shared.provider(ofID: summary.id) ?? .netease
                    return (resolvedProvider, summary)
                }
                playlists = buildPickerPlaylists(
                    gocoLists: matchingGoCo,
                    platformLists: remoteLists,
                    localRecords: localRecords
                )
            case .failure(let error):
                playlists = buildPickerPlaylists(
                    gocoLists: matchingGoCo,
                    platformLists: [],
                    localRecords: localRecords
                )
                if !needsSongs {
                    primaryError = error
                }
            }
        } else {
            playlists = []
        }

        if let primaryError, !(primaryError is CancellationError) {
            self.error = primaryError.localizedDescription
        }
    }

    // MARK: - Local Import & Track Deletion

    public func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        var failures: [String] = []
        importStatus = "正在导入 \(urls.count) 个文件…"
        defer { importStatus = nil }

        for url in urls {
            guard let format = LocalAudioImporter.format(for: url) else {
                failures.append("\(url.lastPathComponent)：不支持的格式")
                continue
            }
            do {
                let imported = try await importer.importFile(at: url)
                await LocalTrackLibrary.shared.recordImport(imported, format: format)
                GoCoRunLog.info(
                    .importing,
                    "stored trackID=\(imported.track.id) format=\(format.rawValue)"
                )
            } catch {
                GoCoRunLog.error(
                    .importing,
                    "failed reason=\(GoCoRunLog.describe(error))"
                )
                failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        await refresh()
        if !failures.isEmpty {
            error = failures.joined(separator: "\n")
        }
    }

    public func deleteLocalTrack(_ item: GoCoPickerTrack) async throws {
        guard item.track.isGoCoLocal else { return }
        try await LocalTrackLibrary.shared.remove(trackID: item.track.id)
        WatchCompanionBridge.shared.cancelQueuedTransfers(trackIDs: [item.track.id])
        await refresh()
    }

    // MARK: - Selection Actions

    public func transfer(_ items: [GoCoPickerTrack]) async throws {
        guard !items.isEmpty else { return }
        await WatchCompanionBridge.shared.enqueueTracksForWatch(items.map(\.track))
    }

    public func save(_ items: [GoCoPickerTrack], name: String) async throws {
        let records = await LocalTrackLibrary.shared.all()
        let localByID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let members = items.map { $0.toPlaylistMember(localByID: localByID) }
        let created = await GoCoPlaylistStore.shared.create(name: name, members: members)
        let bridge = WatchCompanionBridge.shared
        if bridge.isPaired && bridge.isWatchAppInstalled {
            await bridge.pushPlaylistToWatch(created, includeAudio: true)
        } else {
            bridge.markPlaylistDirty(created.id)
        }
        await refresh()
    }

    // MARK: - Playlist Sheet Operations

    public func load(_ playlist: GoCoPickerPlaylist) async -> [GoCoPickerTrack] {
        error = nil
        switch playlist.kind {
        case .goco(let saved):
            let latest = await GoCoPlaylistStore.shared.playlist(id: saved.id) ?? saved
            let records = await LocalTrackLibrary.shared.all()
            let localByID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
            return latest.members.compactMap { member in
                if let record = localByID[member.trackID] {
                    return GoCoPickerTrack(record: record)
                }
                if let platformTrack = member.platformTrack {
                    return GoCoPickerTrack(track: platformTrack)
                }
                if member.provider == nil {
                    let placeholder = Track.local(
                        id: member.trackID,
                        title: member.title,
                        artist: member.artistNames,
                        duration: 0,
                        watchIdentityKey: member.stableKey
                    )
                    return GoCoPickerTrack(
                        id: member.stableKey ?? "local:\(member.trackID)",
                        track: placeholder,
                        sourceName: String(localized: "本地")
                    )
                }
                return nil
            }

        case .platform(let provider, let summary, _):
            do {
                let detail = try await fetchCompletePlatformPlaylist(provider: provider, playlistID: summary.id)
                return detail.tracks.map(GoCoPickerTrack.init(track:))
            } catch {
                self.error = error.localizedDescription
                return []
            }
        }
    }

    public func reorder(_ playlist: GoCoPickerPlaylist, tracks: [GoCoPickerTrack]) async throws {
        guard case .goco(let saved) = playlist.kind else { return }
        let records = await LocalTrackLibrary.shared.all()
        let localByID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let members = tracks.map { $0.toPlaylistMember(localByID: localByID) }
        guard let updated = await GoCoPlaylistStore.shared.setMembers(id: saved.id, members) else { return }
        WatchCompanionBridge.shared.markPlaylistDirty(updated.id)
        await WatchCompanionBridge.shared.pushPlaylistToWatch(updated, includeAudio: false)
        await refresh()
    }

    public func removeMember(_ item: GoCoPickerTrack, from playlist: GoCoPickerPlaylist) async throws {
        guard case .goco(let saved) = playlist.kind else { return }
        let watchID = item.track.projectedForWatch().id
        guard let updated = await GoCoPlaylistStore.shared.removeMembers(id: saved.id, trackIDs: [watchID]) else { return }
        WatchCompanionBridge.shared.noteMemberRemoved(trackID: watchID, from: updated.id)
        WatchCompanionBridge.shared.markPlaylistDirty(updated.id)
        await WatchCompanionBridge.shared.pushPlaylistToWatch(updated, includeAudio: false)
        await refresh()
    }

    public func rename(_ playlist: GoCoPickerPlaylist, to newName: String) async throws {
        guard case .goco(let saved) = playlist.kind else { return }
        guard let updated = await GoCoPlaylistStore.shared.rename(id: saved.id, to: newName) else { return }
        WatchCompanionBridge.shared.markPlaylistDirty(updated.id)
        await WatchCompanionBridge.shared.pushPlaylistToWatch(updated, includeAudio: false)
        await refresh()
    }

    public func sendPlaylistToWatch(_ playlist: GoCoPickerPlaylist) async throws {
        guard case .goco(let saved) = playlist.kind else { return }
        let latest = await GoCoPlaylistStore.shared.playlist(id: saved.id) ?? saved
        await WatchCompanionBridge.shared.pushPlaylistToWatch(latest, includeAudio: true)
    }

    public func remove(_ playlist: GoCoPickerPlaylist) async throws {
        guard case .goco(let saved) = playlist.kind else { return }
        await GoCoPlaylistStore.shared.delete(id: saved.id)
        WatchCompanionBridge.shared.cancelQueuedTransfers(playlistID: saved.id)
        await WatchCompanionBridge.shared.sendPlaylistDeletion(playlistID: saved.id)
        await refresh()
    }

    // MARK: - Follow Platform Playlist & Diff Sync

    public func follow(_ playlist: GoCoPickerPlaylist) async throws {
        guard case .platform(let provider, let summary, let accountID) = playlist.kind else { return }
        let existing = await GoCoPlaylistStore.shared.all().first {
            $0.followedSource?.provider == provider && $0.followedSource?.playlistID == summary.id
        }
        if let existing {
            _ = try await syncFollowedPlaylist(existing)
            await refresh()
            return
        }
        let detail = try await fetchCompletePlatformPlaylist(provider: provider, playlistID: summary.id)
        let members = detail.tracks.map(GoCoPlaylistMember.init(platformTrack:))
        let created = await GoCoPlaylistStore.shared.create(
            name: detail.name.isEmpty ? summary.name : detail.name,
            members: members,
            followedSource: GoCoFollowedPlaylist(provider: provider, playlistID: summary.id, accountID: accountID)
        )
        let bridge = WatchCompanionBridge.shared
        if bridge.isPaired && bridge.isWatchAppInstalled {
            await bridge.pushPlaylistToWatch(created, includeAudio: true)
        } else {
            bridge.markPlaylistDirty(created.id)
        }
        await refresh()
    }

    public func unfollow(_ playlist: GoCoPickerPlaylist) async throws {
        switch playlist.kind {
        case .goco(let saved):
            _ = await GoCoPlaylistStore.shared.unfollow(id: saved.id)
        case .platform(let provider, let summary, _):
            if let match = await GoCoPlaylistStore.shared.all().first(where: {
                $0.followedSource?.provider == provider && $0.followedSource?.playlistID == summary.id
            }) {
                _ = await GoCoPlaylistStore.shared.unfollow(id: match.id)
            }
        }
        await refresh()
    }

    @discardableResult
    public func syncFollowedPlaylist(_ playlist: GoCoPlaylist) async throws -> Bool {
        guard let source = playlist.followedSource else { return false }
        let detail = try await fetchCompletePlatformPlaylist(provider: source.provider, playlistID: source.playlistID)
        let nextTitle = detail.name.isEmpty ? playlist.name : detail.name
        let nextMembers = detail.tracks.map(GoCoPlaylistMember.init(platformTrack:))
        let diff = GoCoFollowedPlaylistDiff.compute(
            previousTitle: playlist.name,
            previousMembers: playlist.members,
            fetchedTitle: nextTitle,
            fetchedMembers: nextMembers
        )
        guard !diff.isIncompleteSnapshot else {
            // Keep the previous complete playlist intact on empty/partial response.
            return false
        }
        guard diff.hasChanges else { return false }
        guard let updated = await GoCoPlaylistStore.shared.refreshFollowed(
            id: playlist.id,
            title: nextTitle,
            members: nextMembers
        ) else {
            return false
        }

        let bridge = WatchCompanionBridge.shared
        for removed in diff.removed {
            bridge.noteMemberRemoved(trackID: removed.trackID, from: updated.id)
        }

        if diff.manifestOnly {
            bridge.markPlaylistDirty(updated.id)
            await bridge.pushPlaylistToWatch(updated, includeAudio: false)
        } else {
            let manifest = await bridge.manifestForWatch(updated)
            bridge.sendPlaylistManifest(manifest)
            if !diff.added.isEmpty && bridge.isPaired && bridge.isWatchAppInstalled {
                let addedTracks = diff.added.compactMap { $0.platformTrack?.resolvedForCurrentDevice() }
                if !addedTracks.isEmpty {
                    await bridge.enqueueTracksForWatch(
                        addedTracks,
                        playlistID: updated.id,
                        playlistName: updated.name,
                        priority: WatchPendingTransfer.Priority.userRequest
                    )
                }
            }
        }
        return true
    }

    public func syncAllFollowedPlaylists() async {
        let followed = await GoCoPlaylistStore.shared.all().filter { $0.followedSource != nil }
        guard !followed.isEmpty else { return }
        var anyChanged = false
        for playlist in followed {
            if (try? await syncFollowedPlaylist(playlist)) == true {
                anyChanged = true
            }
        }
        if anyChanged {
            await refresh()
        }
    }

    // MARK: - Helpers

    private func collectPlatformPlaylists() -> [(MusicProvider, PlaylistSummary)] {
        var result: [(MusicProvider, PlaylistSummary)] = []
        var seen: Set<String> = []
        let aggregate = AggregateMode.shared
        let account = AccountStore.shared
        for provider in aggregate.providers where self.provider == nil || self.provider == provider {
            let lists: [PlaylistSummary] = provider == account.provider
                ? account.userPlaylists
                : aggregate.playlists(of: provider)
            for list in lists where !list.isLikedSongsList {
                let key = "\(provider.rawValue):\(list.id)"
                if seen.insert(key).inserted {
                    result.append((provider, list))
                }
            }
        }
        return result
    }

    private func fetchAggregatedFavorites(limitPerProvider: Int) async -> [GoCoPickerTrack] {
        let aggregate = AggregateMode.shared
        let providers = aggregate.providers.filter { provider == nil || provider == $0 }
        let pairs = providers.compactMap { provider in
            aggregate.likedPlaylist(of: provider).map { (provider, $0) }
        }
        guard !pairs.isEmpty else { return [] }

        var lists: [[GoCoPickerTrack]] = []
        await withTaskGroup(of: [GoCoPickerTrack].self) { group in
            for (provider, summary) in pairs {
                group.addTask {
                    guard let detail = try? await self.fetchCompletePlatformPlaylist(
                        provider: provider,
                        playlistID: summary.id,
                        maxTracks: limitPerProvider
                    ) else { return [] }
                    return detail.tracks.prefix(limitPerProvider).map { GoCoPickerTrack(track: $0) }
                }
            }
            for await items in group where !items.isEmpty {
                lists.append(items)
            }
        }

        var merged: [GoCoPickerTrack] = []
        var seen: Set<String> = []
        let maxCount = lists.map(\.count).max() ?? 0
        for index in 0..<maxCount {
            for list in lists where index < list.count {
                let item = list[index]
                if seen.insert(item.id).inserted {
                    merged.append(item)
                }
            }
        }
        return merged
    }

    private func fetchCompletePlatformPlaylist(
        provider: MusicProvider,
        playlistID: Int,
        maxTracks: Int? = nil
    ) async throws -> PlaylistDetail {
        let response = try await MusicProviderContext.scope(provider) {
            try await NeteaseAPI.playlistDetail(id: playlistID)
        }
        var detail = response.playlist
        if detail.trackIds.isEmpty, !detail.tracks.isEmpty {
            detail.trackIds = detail.tracks.map { TrackIDRef(id: $0.id) }
        }
        // Hydrate remaining IDs on NetEase when playlistDetail omits tail tracks.
        let targetIDs = maxTracks.map { Array(detail.trackIds.prefix($0)) } ?? detail.trackIds
        if provider == .netease && detail.tracks.count < targetIDs.count {
            var byID = Dictionary(detail.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let missing = targetIDs.map(\.id).filter { byID[$0] == nil }
            for start in stride(from: 0, to: missing.count, by: 200) {
                let batch = Array(missing[start..<min(start + 200, missing.count)])
                if let extra = try? await MusicProviderContext.scope(.netease, {
                    try await NeteaseAPI.songDetails(ids: batch)
                }) {
                    for song in extra.songs {
                        byID[song.id] = song
                    }
                }
            }
            detail.tracks = targetIDs.compactMap { byID[$0.id] }
        }
        return detail
    }

    private func buildPickerPlaylists(
        gocoLists: [GoCoPlaylist],
        platformLists: [(MusicProvider, PlaylistSummary)],
        localRecords: [LocalTrackRecord]
    ) -> [GoCoPickerPlaylist] {
        let localByID = Dictionary(uniqueKeysWithValues: localRecords.map { ($0.id, $0) })
        let bridge = WatchCompanionBridge.shared
        let followedKeys = Set(gocoLists.compactMap { list in
            list.followedSource.map { "\($0.provider.rawValue):\($0.playlistID)" }
        })

        let gocoItems = gocoLists.map { list -> GoCoPickerPlaylist in
            let watchCount = bridge.playlistStatuses[list.id]?.readyCount
            let coverURL = list.members.lazy.compactMap { member -> URL? in
                if let record = localByID[member.trackID],
                   let fileName = record.artworkFileName {
                    return LocalTrackLibrary.shared.directory
                        .appendingPathComponent("artwork", isDirectory: true)
                        .appendingPathComponent(fileName)
                }
                return member.platformTrack?.album.picUrl.flatMap(URL.init(string:))
            }.first
            return GoCoPickerPlaylist(gocoPlaylist: list, watchCount: watchCount, coverURL: coverURL)
        }

        let platformItems = platformLists.map { provider, summary in
            let accountID = AggregateMode.shared.userID(of: provider)
            let isFollowed = followedKeys.contains("\(provider.rawValue):\(summary.id)")
            return GoCoPickerPlaylist(
                provider: provider,
                summary: summary,
                accountID: accountID,
                isFollowed: isFollowed
            )
        }

        return gocoItems + platformItems
    }
}
#endif
