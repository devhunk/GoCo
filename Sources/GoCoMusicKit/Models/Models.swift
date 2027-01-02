import Foundation

private func clampedPlayCount(_ raw: Double) -> Int {
    guard raw.isFinite, raw > 0 else { return 0 }
    return raw >= Double(Int.max) ? Int.max : Int(raw)
}

// MARK: - User

 public struct UserProfile: Codable, Hashable {
     public let userId: Int
     public let nickname: String
     public let avatarUrl: String?
     public let backgroundUrl: String?
     public let signature: String?
     public let vipType: Int

    private enum CodingKeys: String, CodingKey {
        case userId, nickname, avatarUrl, backgroundUrl, signature, vipType
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userId = try SafeNumericConversion.decodeCompatibleID(from: c, forKey: .userId) {
            PlatformMusicAPI.watchIdentifier(key: "user:\($0)")
        }
        nickname = (try? c.decode(String.self, forKey: .nickname)) ?? ""
        avatarUrl = try? c.decode(String.self, forKey: .avatarUrl)
        backgroundUrl = try? c.decode(String.self, forKey: .backgroundUrl)
        signature = try? c.decode(String.self, forKey: .signature)
        vipType = (try? c.decode(Int.self, forKey: .vipType)) ?? 0
    }
}

// MARK: - Playlist

 public struct PlaylistCreator: Codable, Hashable {
     public let userId: Int
     public let nickname: String
     public let avatarUrl: String?

    private enum CodingKeys: String, CodingKey {
        case userId, nickname, avatarUrl
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userId = (try? c.decode(Int.self, forKey: .userId)) ?? 0
        nickname = (try? c.decode(String.self, forKey: .nickname)) ?? ""
        avatarUrl = try? c.decode(String.self, forKey: .avatarUrl)
    }
}

/// A playlist as it appears in grids and sidebars. Tolerates the several cover
/// field names and numeric types NetEase uses across endpoints.
 public struct PlaylistSummary: Codable, Hashable, Identifiable {
     public let id: Int
     public var name: String
     public var coverURL: String?
     public let playCount: Int
     public let trackCount: Int
     public let updateTime: Int?
     public let copywriter: String?
     public let creator: PlaylistCreator?
     public let specialType: Int
     public let privacy: Int
     public let subscribed: Bool

    private enum CodingKeys: String, CodingKey {
        case id, name, picUrl, coverImgUrl, playCount, playcount, trackCount
        case copywriter, creator, specialType, privacy, subscribed, updateTime, tracks
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try SafeNumericConversion.decodeCompatibleID(from: c, forKey: .id) {
            PlatformMusicAPI.watchPlaylistIdentifier($0)
        }
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        coverURL = PlaylistCoverSource.firstValid([
            try? c.decode(String.self, forKey: .coverImgUrl),
            try? c.decode(String.self, forKey: .picUrl),
            (try? c.decode([Track].self, forKey: .tracks))?.first?.album.picUrl
        ])
        let count = (try? c.decode(Double.self, forKey: .playCount))
            ?? (try? c.decode(Double.self, forKey: .playcount)) ?? 0
        playCount = clampedPlayCount(count)
        trackCount = (try? c.decode(Int.self, forKey: .trackCount)) ?? 0
        updateTime = try? c.decode(Int.self, forKey: .updateTime)
        copywriter = try? c.decode(String.self, forKey: .copywriter)
        creator = try? c.decode(PlaylistCreator.self, forKey: .creator)
        specialType = (try? c.decode(Int.self, forKey: .specialType)) ?? 0
        privacy = (try? c.decode(Int.self, forKey: .privacy)) ?? 0
        subscribed = (try? c.decode(Bool.self, forKey: .subscribed)) ?? false
    }

    /// The auto-created "我喜欢的音乐" playlist.
     public var isLikedSongsList: Bool { specialType == 5 }

     public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(coverURL, forKey: .coverImgUrl)
        try c.encode(playCount, forKey: .playCount)
        try c.encode(trackCount, forKey: .trackCount)
        try c.encodeIfPresent(updateTime, forKey: .updateTime)
        try c.encodeIfPresent(copywriter, forKey: .copywriter)
        try c.encodeIfPresent(creator, forKey: .creator)
        try c.encode(specialType, forKey: .specialType)
        try c.encode(privacy, forKey: .privacy)
        try c.encode(subscribed, forKey: .subscribed)
    }
}

 public struct TrackIDRef: Codable, Hashable {
     public let id: Int
     public var lr: Int? = nil
     public var ratio: Double? = nil

     public init(id: Int, lr: Int? = nil, ratio: Double? = nil) {
        self.id = id
        self.lr = lr
        self.ratio = ratio
    }

    private enum CodingKeys: String, CodingKey {
        case id, lr, ratio
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try SafeNumericConversion.decodeCompatibleID(from: c, forKey: .id) {
            PlatformMusicAPI.watchIdentifier(key: "netease:song:\($0)")
        }
        lr = try c.decodeIfPresent(Int.self, forKey: .lr)
        ratio = try c.decodeIfPresent(Double.self, forKey: .ratio)
    }
}

 public struct PlaylistDetail: Codable, Hashable {
     public let id: Int
     public var name: String
     public let coverImgUrl: String?
     public let creator: PlaylistCreator?
     public var description: String?
     public var trackCount: Int
     public var playCount: Int
     public let subscribedCount: Int
     public var subscribed: Bool
     public var trackIds: [TrackIDRef]
     public var tracks: [Track]
     public let specialType: Int
     public let updateTime: Int
     public var qishuiFeed: QishuiFeedState?

    private enum CodingKeys: String, CodingKey {
        case id, name, coverImgUrl, creator, description, trackCount, playCount
        case subscribedCount, subscribed, trackIds, tracks, specialType, updateTime, qishuiFeed
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try SafeNumericConversion.decodeCompatibleID(from: c, forKey: .id) {
            PlatformMusicAPI.watchPlaylistIdentifier($0)
        }
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        coverImgUrl = try? c.decode(String.self, forKey: .coverImgUrl)
        creator = try? c.decode(PlaylistCreator.self, forKey: .creator)
        description = try? c.decode(String.self, forKey: .description)
        trackCount = (try? c.decode(Int.self, forKey: .trackCount)) ?? 0
        playCount = clampedPlayCount((try? c.decode(Double.self, forKey: .playCount)) ?? 0)
        subscribedCount = (try? c.decode(Int.self, forKey: .subscribedCount)) ?? 0
        subscribed = (try? c.decode(Bool.self, forKey: .subscribed)) ?? false
        trackIds = (try? c.decode([TrackIDRef].self, forKey: .trackIds)) ?? []
        tracks = (try? c.decode([Track].self, forKey: .tracks)) ?? []
        specialType = (try? c.decode(Int.self, forKey: .specialType)) ?? 0
        updateTime = (try? c.decode(Int.self, forKey: .updateTime)) ?? 0
        qishuiFeed = try c.decodeIfPresent(QishuiFeedState.self, forKey: .qishuiFeed)
    }

     public var playSource: PlaySource {
        if let qishuiFeed { return .qishuiFeed(qishuiFeed, playlistID: id) }
        return .playlist(id)
    }

    /// Preserve playlist order even when hydrated song details arrive out of order.
     public var firstTrack: Track? {
        if let firstID = trackIds.first?.id { return tracks.first { $0.id == firstID } }
        return tracks.first
    }

     public var coverURL: String? {
        PlaylistCoverSource.firstValid([coverImgUrl, firstTrack?.album.picUrl])
    }

     public init(summary: PlaylistSummary) {
        id = summary.id
        name = summary.name
        coverImgUrl = summary.coverURL
        creator = summary.creator
        description = summary.copywriter
        trackCount = summary.trackCount
        playCount = summary.playCount
        subscribedCount = 0
        subscribed = summary.subscribed
        trackIds = []
        tracks = []
        specialType = summary.specialType
        updateTime = 0
    }
}

// MARK: - Album / Artist

 public struct AlbumSummary: Decodable, Hashable, Identifiable {
     public let id: Int
     public let name: String
     public let picUrl: String?
     public let artistName: String
     public let publishTime: Int
     public let size: Int
     public let subType: String?
     public let alias: [String]

    private enum CodingKeys: String, CodingKey {
        case id, name, picUrl, cover, artist, artists, publishTime, size, subType, alia, alias
    }

    private struct ArtistName: Codable {
        let name: String?
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try SafeNumericConversion.decodeCompatibleID(from: c, forKey: .id) {
            PlatformMusicAPI.watchIdentifier(key: "album:\($0)")
        }
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        picUrl = (try? c.decode(String.self, forKey: .picUrl))
            ?? (try? c.decode(String.self, forKey: .cover))
        if let artist = try? c.decode(ArtistName.self, forKey: .artist), let n = artist.name {
            artistName = n
        } else if let list = try? c.decode([ArtistName].self, forKey: .artists) {
            artistName = list.compactMap(\.name).joined(separator: " / ")
        } else {
            artistName = ""
        }
        publishTime = (try? c.decode(Int.self, forKey: .publishTime)) ?? 0
        size = (try? c.decode(Int.self, forKey: .size)) ?? 0
        subType = try? c.decode(String.self, forKey: .subType)
        alias = (try? c.decode([String].self, forKey: .alia))
            ?? (try? c.decode([String].self, forKey: .alias)) ?? []
    }

     public var publishYear: String {
        guard publishTime > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(publishTime) / 1000)
        return String(Calendar.current.component(.year, from: date))
    }
}

 public struct AlbumDetailResponse: Decodable {
     public let album: AlbumDetail
     public let songs: [Track]

     public init(album: AlbumDetail, songs: [Track]) {
        self.album = album
        self.songs = songs
     }
}

 public struct AlbumDetail: Decodable, Hashable {
     public let id: Int
     public let name: String
     public let picUrl: String?
     public let artist: ArtistSummary?
     public let publishTime: Int
     public let description: String?
     public let company: String?
     public let size: Int
     public let subType: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, picUrl, artist, publishTime, description, company, size, subType
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try SafeNumericConversion.decodeCompatibleID(from: c, forKey: .id) {
            PlatformMusicAPI.watchIdentifier(key: "album:\($0)")
        }
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        picUrl = try? c.decode(String.self, forKey: .picUrl)
        artist = try? c.decode(ArtistSummary.self, forKey: .artist)
        publishTime = (try? c.decode(Int.self, forKey: .publishTime)) ?? 0
        description = try? c.decode(String.self, forKey: .description)
        company = try? c.decode(String.self, forKey: .company)
        size = (try? c.decode(Int.self, forKey: .size)) ?? 0
        subType = try? c.decode(String.self, forKey: .subType)
    }
}

 public struct ArtistSummary: Decodable, Hashable, Identifiable {
     public let id: Int
     public let name: String
     public let picUrl: String?
     public let albumSize: Int
     public let musicSize: Int
     public let briefDesc: String?
     public let alias: [String]
     public let followed: Bool

    private enum CodingKeys: String, CodingKey {
        case id, name, picUrl, img1v1Url, cover, avatar, albumSize, musicSize, briefDesc, alias, followed
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try SafeNumericConversion.decodeCompatibleID(from: c, forKey: .id) {
            PlatformMusicAPI.watchIdentifier(key: "artist:\($0)")
        }
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        picUrl = (try? c.decode(String.self, forKey: .picUrl))
            ?? (try? c.decode(String.self, forKey: .cover))
            ?? (try? c.decode(String.self, forKey: .avatar))
            ?? (try? c.decode(String.self, forKey: .img1v1Url))
        albumSize = (try? c.decode(Int.self, forKey: .albumSize)) ?? 0
        musicSize = (try? c.decode(Int.self, forKey: .musicSize)) ?? 0
        briefDesc = try? c.decode(String.self, forKey: .briefDesc)
        alias = (try? c.decode([String].self, forKey: .alias)) ?? []
        followed = (try? c.decode(Bool.self, forKey: .followed)) ?? false
    }
}

// MARK: - Toplist

 public struct ToplistItem: Decodable, Hashable, Identifiable {
     public let id: Int
     public let name: String
     public let coverImgUrl: String?
     public let updateFrequency: String?
     public let tracks: [ToplistTrackPreview]
     public let playCount: Int

    private enum CodingKeys: String, CodingKey {
        case id, name, coverImgUrl, updateFrequency, tracks, playCount
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try SafeNumericConversion.decodeCompatibleID(from: c, forKey: .id) {
            PlatformMusicAPI.watchPlaylistIdentifier($0)
        }
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        coverImgUrl = try? c.decode(String.self, forKey: .coverImgUrl)
        updateFrequency = try? c.decode(String.self, forKey: .updateFrequency)
        tracks = (try? c.decode([ToplistTrackPreview].self, forKey: .tracks)) ?? []
        playCount = clampedPlayCount((try? c.decode(Double.self, forKey: .playCount)) ?? 0)
    }
}

 public struct ToplistTrackPreview: Codable, Hashable {
     public let first: String
     public let second: String
}

// MARK: - Lyrics

 public struct SongURLData: Decodable, Hashable {
     public let id: Int
     public let url: String?
     public let br: Int
     public let size: Int
     public let type: String?
     public private(set) var level: String?
     public let fee: Int
     public let freeTrialInfo: FreeTrialInfo?
     public let time: Int
     public let code: Int?
     public let md5: String?

    /// Some URL responses omit `level`; use the returned encoding/bitrate,
    /// never the requested preference, to label the stream in that case.
     public var resolvedAudioQuality: AudioQuality? {
        if let level, let quality = AudioQuality(rawValue: level) { return quality }
        if let level, !level.isEmpty { return nil }
        if ["flac", "alac", "wav", "ape"].contains(type?.lowercased() ?? "") { return .lossless }
        guard br > 0 else { return nil }
        if br <= 128_000 { return .standard }
        if br <= 192_000 { return .higher }
        if br <= 320_000 { return .exhigh }
        return nil
    }

     public func withQuality(_ quality: AudioQuality?) -> Self {
        var result = self
        result.level = quality?.rawValue
        return result
    }

     public var qishuiQualityOption: AudioQualityOption? {
        guard let quality = resolvedAudioQuality else { return nil }
        return .qishui(quality: quality, bitrate: br, byteCount: size, durationMS: time)
    }

    private enum CodingKeys: String, CodingKey {
        case id, url, br, size, type, level, fee, freeTrialInfo, time, code, md5
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try SafeNumericConversion.decodeCompatibleID(from: c, forKey: .id) {
            PlatformMusicAPI.watchIdentifier(key: "netease:song:\($0)")
        }
        url = try? c.decode(String.self, forKey: .url)
        br = (try? c.decode(Int.self, forKey: .br)) ?? 0
        size = (try? c.decode(Int.self, forKey: .size)) ?? 0
        type = try? c.decode(String.self, forKey: .type)
        level = try? c.decode(String.self, forKey: .level)
        fee = (try? c.decode(Int.self, forKey: .fee)) ?? 0
        freeTrialInfo = try? c.decode(FreeTrialInfo.self, forKey: .freeTrialInfo)
        time = (try? c.decode(Int.self, forKey: .time)) ?? 0
        code = try? c.decode(Int.self, forKey: .code)
        md5 = try? c.decode(String.self, forKey: .md5)
    }
}

 public struct CloudSongItem: Decodable, Hashable, Identifiable {
     public let songId: Int
     public let songName: String?
     public let artist: String?
     public let fileSize: Int
     public let simpleSong: Track?

     public var id: Int { songId }

     public init(track: Track, fileSize: Int) {
        songId = track.id; songName = track.name; artist = track.artistNames
        self.fileSize = fileSize; simpleSong = track
    }

    private enum CodingKeys: String, CodingKey {
        case songId, songName, artist, fileSize, simpleSong, privateCloud
    }

    private struct PrivateCloud: Decodable {
        let songId: Int64?
        let song: String?
        let artist: String?
        let fileSize: Int?
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let nested = try? c.decode(PrivateCloud.self, forKey: .privateCloud)
        simpleSong = try? c.decode(Track.self, forKey: .simpleSong)
        let decodedSongID = try? SafeNumericConversion.decodeCompatibleID(from: c, forKey: .songId) {
            PlatformMusicAPI.watchIdentifier(key: "netease:song:\($0)")
        }
        let decodedNestedSongID = nested?.songId.map { raw in
            SafeNumericConversion.mapInt64ID(raw) { PlatformMusicAPI.watchIdentifier(key: "netease:song:\($0)") }
        }
        songId = decodedSongID ?? decodedNestedSongID ?? simpleSong?.id ?? 0
        songName = (try? c.decode(String.self, forKey: .songName))
            ?? nested?.song ?? simpleSong?.name
        artist = (try? c.decode(String.self, forKey: .artist)) ?? nested?.artist
        fileSize = (try? c.decode(Int.self, forKey: .fileSize)) ?? nested?.fileSize ?? 0
    }
}

// MARK: - Play record

 public struct PlayRecordItem: Decodable, Hashable {
     public let playCount: Int
     public let score: Int
     public let song: Track

     public init(song: Track, playCount: Int) {
        self.song = song; self.playCount = playCount; score = 0
    }

    private enum CodingKeys: String, CodingKey {
        case playCount, score, song
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        playCount = (try? c.decode(Int.self, forKey: .playCount)) ?? 0
        score = (try? c.decode(Int.self, forKey: .score)) ?? 0
        song = try c.decode(Track.self, forKey: .song)
    }
}

/// A song in the user's chronological recently-played history.
 public struct RecentSongPlayRecord: Decodable, Hashable, Identifiable {
     public let song: Track
     public let playedAt: Date

     public init(song: Track, playedAt: Date) { self.song = song; self.playedAt = playedAt }

     public var id: String { "\(song.id)-\(SafeNumericConversion.int64Milliseconds(from: playedAt))" }

    private enum CodingKeys: String, CodingKey {
        case data, playTime, resourceType
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        song = try c.decode(Track.self, forKey: .data)

        let numericTime = try? c.decode(Double.self, forKey: .playTime)
        let stringTime = (try? c.decode(String.self, forKey: .playTime)).flatMap(Double.init)
        let rawTime = [numericTime, stringTime]
            .compactMap { $0 }
            .first { $0.isFinite } ?? 0
        // The API returns milliseconds, while tolerating seconds for older responses.
        playedAt = Date(timeIntervalSince1970: rawTime > 10_000_000_000 ? rawTime / 1_000 : rawTime)
    }
}

// MARK: - Formatting helpers

 public enum Formatters {
    private static var usesChineseUnits: Bool {
        Locale.current.language.languageCode?.identifier == "zh"
    }

     public static func playCount(_ count: Int) -> String {
        if usesChineseUnits {
            switch count {
            case 100_000_000...:
                return String(format: "%.1f亿", Double(count) / 100_000_000)
            case 10_000...:
                return String(format: "%.1f万", Double(count) / 10_000)
            default:
                return String(count)
            }
        }
        switch count {
        case 1_000_000_000...:
            return String(format: "%.1fB", Double(count) / 1_000_000_000)
        case 1_000_000...:
            return String(format: "%.1fM", Double(count) / 1_000_000)
        case 10_000...:
            return String(format: "%.1fK", Double(count) / 1_000)
        default:
            return String(count)
        }
    }

     public static func duration(_ seconds: TimeInterval) -> String {
        let total = SafeNumericConversion.roundedInt(seconds)
        // The player's time labels redraw 30 times a second; avoid `String(format:)`.
        guard total >= 0 else { return String(format: "%d:%02d", total / 60, total % 60) }
        let secs = total % 60
        return "\(total / 60):\(secs < 10 ? "0" : "")\(secs)"
    }

     public static func longDuration(_ seconds: TimeInterval) -> String {
        let total = SafeNumericConversion.clampedInt(seconds)
        if total >= 3600 {
            return String(localized: "\(total / 3600) 小时 \((total % 3600) / 60) 分钟")
        }
        return String(localized: "\(total / 60) 分钟")
    }

     public static func date(fromMS ms: Int) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }
}

extension String {
    /// Resize the source CDN resource as well as bounding its local decode.
    /// Qishui covers and account avatars come from signed ByteDance CDNs;
    /// changing their query (NetEase's `param=`) invalidates the signature.
     public static func isByteDanceImageHost(_ host: String) -> Bool {
        ["douyinpic.com", "byteimg.com", "byteacctimg.com", "douyincdn.com", "bytecdn.cn", "pstatp.com"]
            .contains { host == $0 || host.hasSuffix("." + $0) }
    }
     public func resizedImageURL(_ size: Int) -> URL? {
        // A liked-playlist cover keeps its local marker across CDN resizing.
        if let marked = URL(string: self), marked.isLikedPlaylistCover {
            return marked.removingLikedPlaylistCoverMarker.absoluteString.resizedImageURL(size)?.markedAsLikedPlaylistCover
        }
        guard size > 0, var components = URLComponents(string: self) else { return nil }
        if components.scheme == "http" { components.scheme = "https" }
        let host = components.host?.lowercased() ?? ""
        if host == "kugou.com" || host.hasSuffix(".kugou.com") {
            var segments = components.path.components(separatedBy: "/")
            if segments.count > 3, ["stdmusic", "softhead", "custom"].contains(segments[1]), Int(segments[2]) != nil {
                segments[2] = String(size)
                components.path = segments.joined(separator: "/")
            }
            components.path = components.path.replacingOccurrences(of: "{size}", with: String(size))
        } else if host == "y.gtimg.cn" || host.hasSuffix(".qpic.cn") {
            // QQ CDN supports the original T00xM000 resource; bound the local
            // decode rather than asking for unsupported arbitrary R sizes.
            components.path = components.path.replacingOccurrences(
                of: #"(T00[12])R\d+x\d+(M000)"#, with: "$1$2", options: .regularExpression)
        }
        if Self.isByteDanceImageHost(host) {
            // Keep the CDN path and query intact; ImageCache uses the local
            // fragment to distinguish decoded sizes of the same response.
            components.fragment = "goco-image-pixels=\(size)"
            return components.url
        }
        // NetEase's imageView pipeline embeds '=' inside query values.
        // Rebuilding queryItems escapes those separators and some covers
        // then return HTTP 400. Preserve the CDN pipeline byte for byte.
        var items = components.percentEncodedQuery?.components(separatedBy: "&").filter {
            $0.components(separatedBy: "=").first?.removingPercentEncoding != "param"
        } ?? []
        items.append("param=\(size)y\(size)")
        components.percentEncodedQuery = items.joined(separator: "&")
        return components.url
    }
}

extension URL {
    private static let likedPlaylistCoverToken = "comusic-liked-cover"

    private var localFragmentTokens: [String] {
        fragment?.split(separator: ",").map(String.init) ?? []
    }

    /// Local marker (never sent to the CDN): `ImageCache` draws the NetEase-style
    /// heart over this cover, so every playlist surface shows the same artwork.
     public var isLikedPlaylistCover: Bool { localFragmentTokens.contains(Self.likedPlaylistCoverToken) }

     public var markedAsLikedPlaylistCover: URL {
        guard !isLikedPlaylistCover, var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        components.fragment = (localFragmentTokens + [Self.likedPlaylistCoverToken]).joined(separator: ",")
        return components.url ?? self
    }

     public var removingLikedPlaylistCoverMarker: URL {
        guard isLikedPlaylistCover, var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        let rest = localFragmentTokens.filter { $0 != Self.likedPlaylistCoverToken }
        components.fragment = rest.isEmpty ? nil : rest.joined(separator: ",")
        return components.url ?? self
    }

     public var localImagePixelLimit: Int? {
        let prefix = "goco-image-pixels="
        guard String.isByteDanceImageHost(host?.lowercased() ?? ""),
              let token = localFragmentTokens.first(where: { $0.hasPrefix(prefix) }),
              let limit = Int(token.dropFirst(prefix.count)), limit > 0 else { return nil }
        return limit
    }

     public var imageSourceURL: URL {
        if isLikedPlaylistCover { return removingLikedPlaylistCoverMarker.imageSourceURL }
        guard localImagePixelLimit != nil,
              var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        components.fragment = nil
        return components.url ?? self
    }
}


extension AlbumSummary {
     public var isEPOrSingle: Bool {
        let type = subType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if type.contains("ep") || type.contains("single") || type.contains("单曲") { return true }
        if type.contains("专辑") || type.contains("album") { return false }
        return size == 1
    }
}
