import Foundation

/// Basic tiers every platform understands; the NetEase-only effects map to Hi-Res.
private func basicQuality(_ quality: AudioQuality) -> AudioQuality {
    switch quality {
    case .standard, .higher, .exhigh, .lossless, .hires: return quality
    case .jyeffect, .sky, .jymaster: return .hires
    }
}

private func providerQuality(_ quality: AudioQuality) -> ProviderAudioQuality {
    ProviderAudioQuality(rawValue: basicQuality(quality).rawValue) ?? .hires
}

private func candidates(_ songs: [ProviderSong]) -> [UnblockCandidate<ProviderSong>] {
    songs.map {
        UnblockCandidate(title: $0.name, artist: $0.artists, album: $0.album,
                         durationMS: SafeNumericConversion.milliseconds(fromSeconds: $0.duration), payload: $0)
    }
}

/// Asks a source for each tier and keeps the distinct tiers it actually serves.
private func probeTiers(_ source: any UnblockSource, _ query: UnblockQuery,
                        _ tiers: [AudioQuality]) async -> [AudioQualityOption] {
    var options: [AudioQualityOption] = []
    for tier in tiers {
        guard let stream = try? await source.resolve(query, quality: tier), let served = stream.quality,
              !options.contains(where: { $0.quality == served }) else { continue }
        options.append(.init(quality: served, title: stream.title ?? AudioQualityOption.unifiedTitle(quality: served)))
    }
    return options
}

/// The matched song per source, so playback, tier switches and the quality
/// menu search each platform once.
 public actor UnblockMatchCache {
     public static let shared = UnblockMatchCache()
    private static let lifetime: TimeInterval = 10 * 60

    private struct Key: Hashable {
        let source: AudioSourceID
        let query: UnblockQuery
        let revision: UUID?
    }

    private var entries: [Key: (expiry: Date, song: ProviderSong?)] = [:]

     public func song(_ source: AudioSourceID, _ query: UnblockQuery, revision: UUID? = nil,
              search: @Sendable () async throws -> [ProviderSong]) async throws -> ProviderSong? {
        let key = Key(source: source, query: query, revision: revision)
        let now = Date()
        if let entry = entries[key], entry.expiry > now { return entry.song }
        let song = AudioSourceTrackMatcher.best(query, in: candidates(try await search()))
        if entries.count > 300 { entries = entries.filter { $0.value.expiry > now } }
        entries[key] = (now.addingTimeInterval(Self.lifetime), song)
        return song
    }

    public func removeAll() {
        entries.removeAll()
    }
}

// MARK: - NetEase song lookup

/// Finds the NetEase song ID of a track from another platform. Shared by the
/// custom and NetEase sources so one gray track searches NetEase only once.
 public actor NeteaseSongLookup {
     public static let shared = NeteaseSongLookup()
    private static let lifetime: TimeInterval = 10 * 60

    private var entries: [UnblockQuery: (expiry: Date, task: Task<Int?, Error>)] = [:]

     public func songID(for query: UnblockQuery) async throws -> Int? {
        if let id = query.neteaseID { return id }
        let now = Date()
        entries = entries.filter { $0.value.expiry > now }
        let task: Task<Int?, Error>
        if let entry = entries[query] {
            task = entry.task
        } else {
            task = Task { try await Self.search(query) }
            entries[query] = (now.addingTimeInterval(Self.lifetime), task)
        }
        do {
            return try await task.value
        } catch {
            // Errors are transient; only a definite answer is remembered.
            entries[query] = nil
            throw error
        }
    }

    private static func search(_ query: UnblockQuery) async throws -> Int? {
        let client = await UnblockSessionPool.shared.neteaseClient()
        let data = try await client.eapi("/cloudsearch/pc", [
            "s": query.keyword, "type": NeteaseAPI.SearchType.songs.rawValue,
            "limit": 10, "offset": 0, "total": true,
        ])
        let songs = try client.decoded(NeteaseAPI.SearchResponse.self, from: data).result?.songs ?? []
        return AudioSourceTrackMatcher.best(query, in: songs.map {
            UnblockCandidate(title: $0.name, artist: $0.artistNames, album: $0.album.name,
                             durationMS: $0.durationMS, payload: $0.id)
        })
    }
}

// MARK: - NetEase

 public struct NeteaseUnblockSource: UnblockSource {
     public let id = AudioSourceID.netease

     public func qualityOptions(_ query: UnblockQuery) async throws -> [AudioQualityOption] {
        await probeTiers(self, query, [.standard, .higher, .exhigh, .lossless, .hires])
    }

     public func isAvailable() async -> Bool { true }
     public func isSignedIn() async -> Bool { await UnblockSessionPool.shared.hasAccount(.netease) }

     public func resolve(_ query: UnblockQuery, quality: AudioQuality) async throws -> UnblockStream? {
        guard let songID = try await NeteaseSongLookup.shared.songID(for: query) else { return nil }
        let client = await UnblockSessionPool.shared.neteaseClient()
        let data = try await client.eapi("/song/enhance/player/url/v1", [
            "ids": "[\(songID)]", "level": basicQuality(quality).rawValue, "encodeType": "flac",
        ])
        let streams = try client.decoded(NeteaseAPI.SongURLResponse.self, from: data).data
        guard let stream = streams.first(where: { $0.id == songID }),
              stream.code == nil || stream.code == 200,
              let address = stream.url, !address.isEmpty
        else {
            let refused = streams.first { $0.id == songID }
            throw UnblockMiss.noStream(NeteaseRefusal.describe(code: refused?.code, fee: refused?.fee ?? 0))
        }
        guard stream.freeTrialInfo == nil else { throw UnblockMiss.noStream(String(localized: "仅提供试听片段")) }
        let secureAddress = address.replacingOccurrences(of: "http://", with: "https://")
        guard let url = URL(string: secureAddress) else { return nil }
        var served = stream.resolvedAudioQuality
        // NetEase sometimes labels CD-class FLAC as Hi-Res; the header decides.
        if let reported = served, [.lossless, .hires].contains(reported) {
            served = await client.playbackMediaTier(
                url: secureAddress, bitrate: AudioQualityCheck.bitrateBPS(Double(stream.br))) ?? reported
        }
        let title = served.map {
            AudioQualityOption.unifiedTitle(quality: $0, reportedBitrate: Double(stream.br),
                                            byteCount: Double(stream.size), durationSeconds: Double(stream.time) / 1000)
        }
        return UnblockStream(url: url, quality: served, bitrate: stream.br > 0 ? stream.br : nil, title: title)
    }
}

// MARK: - QQ Music

 public struct QQUnblockSource: UnblockSource {
     public let id = AudioSourceID.qq

     public func isAvailable() async -> Bool { true }
     public func isSignedIn() async -> Bool { await UnblockSessionPool.shared.hasAccount(.qq) }

     public func resolve(_ query: UnblockQuery, quality: AudioQuality) async throws -> UnblockStream? {
        let api = await UnblockSessionPool.shared.qqAPI()
        guard let song = try await Self.match(query, api: api),
              let mid = song.qqMid
        else { return nil }
        let answer = try await api.playback(songmid: mid, mediaMid: song.qqMediaMid, quality: providerQuality(quality))
        // The address was probed as it is; another scheme may not serve it.
        guard let result = answer.result, let url = URL(string: result.url) else {
            let refusal = answer.refusal ?? .invalidResponse
            guard refusal.isDefinite else { throw refusal }
            throw UnblockMiss.noStream(PlaybackFailure.describe(refusal))
        }
        // QQ reports file sizes, not bitrates; estimate like its own quality menu.
        let rates = (try? await api.averageBitrates(songmid: mid)) ?? [:]
        let title = result.quality.map {
            AudioQualityOption.unifiedTitle(quality: $0, bitrate: rates[result.br], estimated: true)
        }
        return UnblockStream(url: url, quality: result.quality, title: title)
    }

    /// The same tiers and estimates as QQ's own quality menu.
     public func qualityOptions(_ query: UnblockQuery) async throws -> [AudioQualityOption] {
        let api = await UnblockSessionPool.shared.qqAPI()
        guard let song = try await Self.match(query, api: api), let mid = song.qqMid else { return [] }
        let rates = (try? await api.averageBitrates(songmid: mid)) ?? [:]
        var options: [AudioQualityOption] = []
        for candidate: ProviderAudioQuality in [.standard, .exhigh, .lossless, .hires] {
            guard let result = try await api.songURLResult(songmid: mid, mediaMid: song.qqMediaMid, quality: candidate),
                  let served = result.quality, !options.contains(where: { $0.quality == served }) else { continue }
            options.append(.init(quality: served, title: AudioQualityOption.unifiedTitle(
                quality: served, bitrate: rates[result.br], estimated: true)))
        }
        return options
    }

    private static func match(_ query: UnblockQuery, api: QQMusicAPI) async throws -> ProviderSong? {
        try await UnblockMatchCache.shared.song(.qq, query) {
            try await api.searchSongs(keyword: query.keyword, limit: 10)
        }
    }
}

// MARK: - KuGou

 public struct KugouUnblockSource: UnblockSource {
     public let id = AudioSourceID.kugou

     public func isAvailable() async -> Bool { true }
     public func isSignedIn() async -> Bool { await UnblockSessionPool.shared.hasAccount(.kugou) }

     public func resolve(_ query: UnblockQuery, quality: AudioQuality) async throws -> UnblockStream? {
        let api = await UnblockSessionPool.shared.kugouAPI()
        guard let song = try await Self.match(query, api: api) else { return nil }
        let answer = try await api.playback(song: song, quality: providerQuality(quality))
        guard let result = answer.result else {
            if let refusal = answer.refusal, !(refusal is KugouPlaybackError) { throw refusal }
            throw UnblockMiss.noStream(PlaybackFailure.describe(answer.refusal ?? KugouPlaybackError.refused(0)))
        }
        // KuGou signs some CDN URLs over HTTP; keep the scheme it gave.
        guard let url = URL(string: result.url) else { return nil }
        let served = result.quality.flatMap { AudioQuality(rawValue: $0.rawValue) }
        return UnblockStream(url: url, quality: served,
                             title: result.title ?? served.map { AudioQualityOption.unifiedTitle(quality: $0) })
    }

    /// KuGou's own quality menu, unchanged.
     public func qualityOptions(_ query: UnblockQuery) async throws -> [AudioQualityOption] {
        let api = await UnblockSessionPool.shared.kugouAPI()
        guard let song = try await Self.match(query, api: api) else { return [] }
        return try await api.qualityOptions(song: song)
    }

    private static func match(_ query: UnblockQuery, api: KugouMusicAPI) async throws -> ProviderSong? {
        try await UnblockMatchCache.shared.song(.kugou, query) {
            try await api.searchSongs(keyword: query.keyword, limit: 10)
        }
    }
}

// MARK: - Qishui

/// Qishui downloads and decrypts the whole file before it can play, so it is
/// the slowest source and always tried last.
 public struct QishuiUnblockSource: UnblockSource {
     public let id = AudioSourceID.qishui

     public func isAvailable() async -> Bool { await UnblockSessionPool.shared.hasAccount(.qishui) }
     public func isSignedIn() async -> Bool { await isAvailable() }

     public func resolve(_ query: UnblockQuery, quality: AudioQuality) async throws -> UnblockStream? {
        try await Self.resolve(query, quality: quality)
    }

    @MainActor
    private static func resolve(_ query: UnblockQuery, quality: AudioQuality) async throws -> UnblockStream? {
        guard let api = UnblockSessionPool.shared.qishuiAPI(),
              let trackID = try await match(query, api: api)?.qishui?.trackID
        else { return nil }
        let resource: QishuiMusicAPI.PlaybackResource
        do {
            resource = try await api.playback(trackID: trackID, quality: basicQuality(quality))
        } catch let error as QishuiError where error.invitesUnblock {
            throw UnblockMiss.noStream(PlaybackFailure.describe(error))
        }
        guard let url = URL(string: resource.url) else { return nil }
        let title = AudioQualityOption.unifiedTitle(
            quality: resource.level, reportedBitrate: resource.bitrate.map(Double.init),
            byteCount: Double(resource.size), durationSeconds: Double(resource.durationMS) / 1000)
        return UnblockStream(url: url, quality: resource.level, bitrate: resource.bitrate, title: title)
    }

    /// Qishui's stream list, titled like the other platforms.
     public func qualityOptions(_ query: UnblockQuery) async throws -> [AudioQualityOption] {
        try await Self.qualityOptions(query)
    }

    @MainActor
    private static func qualityOptions(_ query: UnblockQuery) async throws -> [AudioQualityOption] {
        guard let api = UnblockSessionPool.shared.qishuiAPI(),
              let trackID = try await match(query, api: api)?.qishui?.trackID
        else { return [] }
        return try await api.playbackQualityOptions(trackID: trackID, unifiedNames: true)
    }

    @MainActor
    private static func match(_ query: UnblockQuery, api: QishuiMusicAPI) async throws -> ProviderSong? {
        try await UnblockMatchCache.shared.song(.qishui, query) {
            try await api.search(keyword: query.keyword, type: .songs, limit: 10, offset: 0).songs
        }
    }
}
