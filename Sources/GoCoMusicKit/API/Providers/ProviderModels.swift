// Adapted from XIaodou0416/Beans-Music (MIT); see ThirdPartyNotices/Beans-Music.md.
import Foundation

/// 音质等级。
 public enum ProviderAudioQuality: String, CaseIterable, Identifiable {
    case standard
    case higher
    case exhigh
    case lossless
    case hires

     public var id: String { rawValue }

     public var displayName: String {
        switch self {
        case .standard: return providerLocalized("标准", "Standard")
        case .higher: return providerLocalized("较高", "Higher")
        case .exhigh: return providerLocalized("极高", "Very High")
        case .lossless: return providerLocalized("无损", "Lossless")
        case .hires: return "Hi-Res"
        }
    }

    /// 网易云 songURL 的 level 参数
     public var level: String { rawValue }

    /// 当前官方播放音质（默认 Hi-Res；不可用时由各平台接口自行降级）。
     public static var current: ProviderAudioQuality {
        let raw = Self.exhigh.rawValue
        return ProviderAudioQuality(rawValue: raw) ?? .hires
    }
}

/// 歌曲来源：内置平台或已安装插件提供的平台。
public struct ProviderSongSource: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init?(rawValue: String) {
        guard MusicProvider.isValid(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    private init(known rawValue: String) { self.rawValue = rawValue }

    public static let netease = ProviderSongSource(known: "netease")
    public static let qq = ProviderSongSource(known: "qq")
    public static let kugou = ProviderSongSource(known: "kugou")
    public static let qishui = ProviderSongSource(known: "qishui")
    public static let bilibili = ProviderSongSource(known: "bilibili")
    public static let bodian = ProviderSongSource(known: "bodian")

    public static var builtIn: [ProviderSongSource] { MusicProvider.builtIn.map(ProviderSongSource.init(provider:)) }
    public var isBuiltIn: Bool { musicProvider.isBuiltIn }
    public var description: String { rawValue }

    public init(provider: MusicProvider) {
        self = ProviderSongSource(rawValue: provider.rawValue) ?? .netease
    }

    public var musicProvider: MusicProvider {
        MusicProvider(rawValue: rawValue) ?? .netease
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let value = ProviderSongSource(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid song source \(raw)"))
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

 public struct KugouCloudReference: Hashable, Codable, Sendable {
     public let ownerID: String
     public let fileID: String
     public let audioID: String
     public let name: String
     public let byteCount: Int64
}

 public struct ProviderSong: Identifiable, Hashable, Codable, Sendable {
     public let id: Int
     public let name: String
     public let artists: String
     public let album: String
     public let coverURL: URL?
     public let duration: TimeInterval
    /// 歌曲来源（网易云 / QQ音乐）
     public let source: ProviderSongSource
    /// QQ 音乐 songmid（source == .qq 时用于获取播放地址与歌词）
     public let qqMid: String?
    /// QQ 音乐音频文件 media_mid；部分歌曲与 songmid 不同，取 vkey 时必须优先使用
     public let qqMediaMid: String?
     public let qqAlbumMID: String?
     public let qqArtistReferences: [ProviderArtist]?
    /// 酷狗音乐文件 hash 与专辑音频 id（source == .kugou 时用于获取播放地址与歌词）
     public let kugouHash: String?
     public let kugouAlbumAudioId: String?
    /// Account history/CSCC identifier. Search can return AlbumAudioID and
    /// MixSongID together; playback resource handles are not reporting IDs.
     public let kugouMixSongID: String?
     public let kugouAlbumId: String?
     public let kugouQualityHashes: [String: String]?
     public let qishui: QishuiTrackReference?
     public var bodian: BodianTrackReference? = nil
     public var bilibili: BilibiliTrackReference? = nil
     public let kugouCloud: KugouCloudReference?
    /// Plugin-owned handles and fields, returned to the plugin unchanged.
     public var pluginData: PluginData? = nil
    /// 付费/VIP 标记（网易云：0 免费、1 VIP、4 付费单曲；QQ：0 免费、非 0 付费）
     public let fee: Int

    /// 跨平台唯一标识（避免网易云与 QQ 音乐歌曲 id 撞车）
     public var identityKey: String {
        if source == .qq { return "qq-\(qqMid ?? String(id))" }
        if source == .qishui { return "qishui-\(qishui?.trackID ?? String(id))" }
        if source == .bilibili { return "bilibili-\(bilibili?.stableID ?? String(id))" }
        if source == .bodian { return "bodian-\(bodian?.musicID ?? String(id))" }
        if source == .kugou { return "kugou-\(id)" }
        if source == .netease { return "netease-\(id)" }
        return "\(source.rawValue)-\(pluginData?["_id"]?.string ?? String(id))"
    }

     public init(id: Int, name: String, artists: String, album: String, coverURL: URL?, duration: TimeInterval, source: ProviderSongSource = .netease, qqMid: String? = nil, qqMediaMid: String? = nil, qqAlbumMID: String? = nil, qqArtistReferences: [ProviderArtist]? = nil, kugouHash: String? = nil, kugouAlbumAudioId: String? = nil, kugouMixSongID: String? = nil, kugouAlbumId: String? = nil, kugouQualityHashes: [String: String]? = nil, kugouCloud: KugouCloudReference? = nil, qishui: QishuiTrackReference? = nil, bodian: BodianTrackReference? = nil, bilibili: BilibiliTrackReference? = nil, fee: Int = 0, pluginData: PluginData? = nil) {
        self.id = id
        self.name = name
        self.artists = artists
        self.album = album
        self.coverURL = coverURL
        self.duration = duration
        self.source = source
        self.qqMid = qqMid
        self.qqMediaMid = qqMediaMid
        self.qqAlbumMID = qqAlbumMID
        self.qqArtistReferences = qqArtistReferences
        self.kugouHash = kugouHash
        self.kugouAlbumAudioId = kugouAlbumAudioId
        self.kugouMixSongID = kugouMixSongID
        self.kugouAlbumId = kugouAlbumId
        self.kugouQualityHashes = kugouQualityHashes
        self.qishui = qishui
        self.bodian = bodian
        self.bilibili = bilibili
        self.kugouCloud = kugouCloud
        self.fee = fee
        self.pluginData = pluginData
    }

     public init?(json: [String: Any]) {
        qishui = nil
        kugouCloud = nil
        guard let id = json["id"] as? Int else { return nil }
        self.id = id
        name = json["name"] as? String ?? ""
        let artistsArray = json["artists"] as? [[String: Any]] ?? (json["ar"] as? [[String: Any]]) ?? []
        artists = artistsArray.compactMap { $0["name"] as? String }.joined(separator: " / ")
        if let albumDict = json["album"] as? [String: Any] {
            album = albumDict["name"] as? String ?? ""
            let pic = albumDict["picUrl"] as? String ?? (albumDict["blurPicUrl"] as? String ?? "")
            coverURL = pic.isEmpty ? nil : URL(string: pic)
        } else if let al = json["al"] as? [String: Any] {
            album = al["name"] as? String ?? ""
            let pic = al["picUrl"] as? String ?? ""
            coverURL = pic.isEmpty ? nil : URL(string: pic)
        } else {
            album = ""
            coverURL = nil
        }
        let ms = json["duration"] as? Int ?? (json["dt"] as? Int) ?? 0
        duration = Double(ms) / 1000.0
        source = .netease
        qqMid = nil
        qqMediaMid = nil
        qqAlbumMID = nil
        qqArtistReferences = nil
        kugouHash = nil
        kugouAlbumAudioId = nil
        kugouMixSongID = nil
        kugouAlbumId = nil
        kugouQualityHashes = nil
        pluginData = nil
        fee = json["fee"] as? Int ?? 0
    }

    private enum CodingKeys: String, CodingKey { case id, name, artists, album, coverURL, duration, source, qqMid, qqMediaMid, qqAlbumMID, qqArtistReferences, kugouHash, kugouAlbumAudioId, kugouMixSongID, kugouAlbumId, kugouQualityHashes, kugouCloud, qishui, bodian, bilibili, fee, pluginData }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Wide numeric provider IDs may travel alongside a native string handle.
        // The containing Track carries the stable cross-device identity.
        let rawID = try c.decode(Int64.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        artists = try c.decodeIfPresent(String.self, forKey: .artists) ?? ""
        album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        coverURL = try c.decodeIfPresent(URL.self, forKey: .coverURL)
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        source = try c.decodeIfPresent(ProviderSongSource.self, forKey: .source) ?? .netease
        qqMid = try c.decodeIfPresent(String.self, forKey: .qqMid)
        qqMediaMid = try c.decodeIfPresent(String.self, forKey: .qqMediaMid)
        qqAlbumMID = try c.decodeIfPresent(String.self, forKey: .qqAlbumMID)
        qqArtistReferences = try c.decodeIfPresent([ProviderArtist].self, forKey: .qqArtistReferences)
        kugouHash = try c.decodeIfPresent(String.self, forKey: .kugouHash)
        kugouAlbumAudioId = try c.decodeIfPresent(String.self, forKey: .kugouAlbumAudioId)
        kugouMixSongID = try c.decodeIfPresent(String.self, forKey: .kugouMixSongID)
        kugouAlbumId = try c.decodeIfPresent(String.self, forKey: .kugouAlbumId)
        kugouQualityHashes = try c.decodeIfPresent([String: String].self, forKey: .kugouQualityHashes)
        qishui = try c.decodeIfPresent(QishuiTrackReference.self, forKey: .qishui)
        bodian = try c.decodeIfPresent(BodianTrackReference.self, forKey: .bodian)
        bilibili = try c.decodeIfPresent(BilibiliTrackReference.self, forKey: .bilibili)
        kugouCloud = try c.decodeIfPresent(KugouCloudReference.self, forKey: .kugouCloud)
        pluginData = try c.decodeIfPresent(PluginData.self, forKey: .pluginData)
        fee = try c.decodeIfPresent(Int.self, forKey: .fee) ?? 0
        if let exact = Int(exactly: rawID) {
            id = exact
        } else {
            let resolvedSource = source
            let handles = resolvedSource == .qq ? [qqMid] : [kugouHash?.lowercased(), kugouAlbumAudioId]
            let handle = bilibili?.stableID ?? bodian?.musicID ?? qishui?.trackID
                ?? handles.compactMap { $0 }.first(where: { !$0.isEmpty }) ?? String(rawID)
            let key = kugouCloud.map { "\(resolvedSource.rawValue):cloud:\($0.ownerID):\($0.fileID):\(handle)" }
                ?? "\(resolvedSource.rawValue):song:\(handle)"
            id = PlatformMusicAPI.watchIdentifier(key: key)
        }
    }

     public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(artists, forKey: .artists)
        try c.encode(album, forKey: .album)
        try c.encodeIfPresent(coverURL, forKey: .coverURL)
        try c.encode(duration, forKey: .duration)
        try c.encode(source, forKey: .source)
        try c.encodeIfPresent(qqMid, forKey: .qqMid)
        try c.encodeIfPresent(qqMediaMid, forKey: .qqMediaMid)
        try c.encodeIfPresent(qqAlbumMID, forKey: .qqAlbumMID)
        try c.encodeIfPresent(qqArtistReferences, forKey: .qqArtistReferences)
        try c.encodeIfPresent(kugouHash, forKey: .kugouHash)
        try c.encodeIfPresent(kugouAlbumAudioId, forKey: .kugouAlbumAudioId)
        try c.encodeIfPresent(kugouMixSongID, forKey: .kugouMixSongID)
        try c.encodeIfPresent(kugouAlbumId, forKey: .kugouAlbumId)
        try c.encodeIfPresent(kugouQualityHashes, forKey: .kugouQualityHashes)
        try c.encodeIfPresent(qishui, forKey: .qishui)
        try c.encodeIfPresent(bodian, forKey: .bodian)
        try c.encodeIfPresent(bilibili, forKey: .bilibili)
        try c.encodeIfPresent(kugouCloud, forKey: .kugouCloud)
        try c.encodeIfPresent(pluginData, forKey: .pluginData)
        try c.encode(fee, forKey: .fee)
    }
}

/// 歌手搜索结果（网易云 / QQ音乐通用）
 public struct ProviderArtist: Identifiable, Hashable, Codable, Sendable {
     public let id: String
     public let name: String
     public let coverURL: URL?
     public let source: ProviderSongSource
     public var description: String? = nil
     public var aliases: [String]? = nil
     public var songCount: Int? = nil
     public var albumCount: Int? = nil
     public var pluginData: PluginData? = nil
}

/// 专辑搜索结果（网易云 / QQ音乐通用）
 public struct ProviderAlbum: Identifiable, Hashable, Codable, Sendable {
     public let id: String
     public let name: String
     public let artistName: String
     public var artistID: String? = nil
     public let coverURL: URL?
     public let source: ProviderSongSource
     public var trackCount: Int?
     public var releaseType: String? = nil
     public var releaseDateMS: Int? = nil
     public var description: String? = nil
     public var company: String? = nil
     public var pluginData: PluginData? = nil
}

 public struct ProviderPlaylist: Identifiable, Hashable, Codable, Sendable {
     public var qqDirectoryID: Int? = nil
     public var isQQRadio: Bool? = nil
     public var qishui: QishuiPlaylistReference? = nil
     public var bodian: BodianPlaylistReference? = nil
     public var bilibili: BilibiliPlaylistReference? = nil
    // Cloud-list IDs belong to an account; public collection IDs identify the source.
     public var kugouGlobalCollectionID: String? = nil
     public var kugouCreateUserID: String? = nil
     public var kugouCreateListID: String? = nil
     public var kugouCreateGID: String? = nil
    /// Sent back unchanged by modify_list, which rewrites every listed field.
     public var kugouIntro: String? = nil
     public var kugouTags: String? = nil
     public var kugouSort: Int? = nil
     public var ownerID: String? = nil
     public var isOwned: Bool? = nil
     public var isSubscribed: Bool? = nil
     public var description: String? = nil
     public var copywriter: String? = nil
     public var playCount: Int? = nil
     public var creatorAvatarURL: URL? = nil
     public let id: Int
    // Some provider IDs outgrow Int on arm64_32. The desktop representation
    // and the decoding of existing stored playlists keep their original IDs.
     public var wideID: Int64? = nil
     public var nativeID: Int64 { wideID ?? Int64(id) }
     public var name: String
     public var coverURL: URL?
     public let trackCount: Int
     public var creatorName: String
     public let specialType: Int
     public var pluginData: PluginData? = nil
    /// 歌单来源（网易云 / QQ音乐），非网易云歌单用对应接口加载
     public let source: ProviderSongSource

     public init(id: Int, name: String, coverURL: URL?, trackCount: Int = 0, source: ProviderSongSource = .netease) {
        self.id = id
        self.name = name
        self.coverURL = coverURL
        self.trackCount = trackCount
        self.creatorName = ""
        self.specialType = 0
        self.source = source
    }

     public init(nativeID: Int64, name: String, coverURL: URL?, trackCount: Int = 0, source: ProviderSongSource) {
        let id = Int(exactly: nativeID)
        self.init(id: id ?? 0, name: name, coverURL: coverURL, trackCount: trackCount, source: source)
        if id == nil { wideID = nativeID }
    }

     public init?(json: [String: Any]) {
        guard let id = json["id"] as? Int else { return nil }
        self.id = id
        name = json["name"] as? String ?? ""
        trackCount = json["trackCount"] as? Int ?? 0
        let pic = json["coverImgUrl"] as? String ?? json["picUrl"] as? String ?? ""
        coverURL = pic.isEmpty ? nil : URL(string: pic)
        creatorName = (json["creator"] as? [String: Any])?["nickname"] as? String ?? ""
        specialType = json["specialType"] as? Int ?? 0
        source = .netease
    }

     public init?(personalizedJSON json: [String: Any]) {
        guard let id = json["id"] as? Int else { return nil }
        self.id = id
        name = json["name"] as? String ?? ""
        trackCount = 0
        let pic = json["picUrl"] as? String ?? ""
        coverURL = pic.isEmpty ? nil : URL(string: pic)
        creatorName = ""
        specialType = json["specialType"] as? Int ?? 0
        source = .netease
    }

}

/// QQ 峰尖榜总览项
 public struct QQTopInfo: Identifiable, Hashable {
     public let id: Int
     public let name: String
     public let subTitle: String
     public let topSongNames: [String]
     public let coverURL: URL?
}

/// 酷狗官方排行榜总览项
 public struct KugouTopInfo: Identifiable, Hashable {
     public let id: Int
     public let name: String
     public let updateFrequency: String
     public let coverURL: URL?
}

// MARK: - 歌曲评论

 public struct ProviderSongComment: Identifiable, Hashable {
     public let id: Int
     public let content: String
     public let nickname: String
     public let avatarURL: URL?
     public let time: Date
     public let likedCount: Int
     public let isHot: Bool

     public init(id: Int, content: String, nickname: String, avatarURL: URL?, time: Date, likedCount: Int, isHot: Bool = false) {
        self.id = id
        self.content = content
        self.nickname = nickname
        self.avatarURL = avatarURL
        self.time = time
        self.likedCount = likedCount
        self.isHot = isHot
    }

     public init?(json: [String: Any], isHot: Bool = false) {
        guard let id = json["commentId"] as? Int else { return nil }
        self.id = id
        content = json["content"] as? String ?? ""
        let user = json["user"] as? [String: Any]
        nickname = user?["nickname"] as? String ?? ""
        let avatar = user?["avatarUrl"] as? String ?? ""
        avatarURL = avatar.isEmpty ? nil : URL(string: avatar)
        let ms = json["time"] as? Int ?? 0
        time = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        likedCount = json["likedCount"] as? Int ?? 0
        self.isHot = isHot
    }
}

 public struct QQMusicCatalogOption: Identifiable, Hashable {
     public let id: Int
     public let name: String
}

 public struct QQMusicRecommendationMode: Identifiable, Hashable {
     public let id: String
     public let name: String
     public let poolID: String?

    /// QQ's own "guess you like" radio, played when no scene pool is chosen.
     public static let guessYouLike = Self(id: "guess-you-like", name: String(localized: "猜你喜欢"), poolID: nil)
}
