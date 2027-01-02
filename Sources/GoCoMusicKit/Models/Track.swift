import Foundation

 public struct ArtistRef: Codable, Hashable, Identifiable {
     public let id: Int
     public let name: String

     public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? SafeNumericConversion.decodeCompatibleID(from: c, forKey: .id) {
            PlatformMusicAPI.watchIdentifier(key: "artist:\($0)")
        }) ?? 0
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
    }
}

 public struct AlbumRef: Codable, Hashable, Identifiable {
     public let id: Int
     public let name: String
     public let picUrl: String?

     public init(id: Int, name: String, picUrl: String?) {
        self.id = id
        self.name = name
        self.picUrl = picUrl
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? SafeNumericConversion.decodeCompatibleID(from: c, forKey: .id) {
            PlatformMusicAPI.watchIdentifier(key: "album:\($0)")
        }) ?? 0
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        picUrl = try? c.decode(String.self, forKey: .picUrl)
    }
}

/// A unified track model that decodes both the "v3" song shape (`ar`/`al`/`dt`)
/// and the legacy shape (`artists`/`album`/`duration`).
 public struct Track: Codable, Hashable, Identifiable {
     public let id: Int
     public let name: String
     public let platformSong: ProviderSong?
    /// Platform-native identifier or full local content hash across devices.
     public let watchIdentityKey: String?
     public let artists: [ArtistRef]
     public let album: AlbumRef
     public let durationMS: Int
     public let alias: [String]
     public let transNames: [String]
     public let fee: Int
     public let mvID: Int
     public let trackNo: Int
     public let disc: String?
     public let noCopyright: Bool
    /// Cloud-disk song marker (`pc` field present).
     public let isCloud: Bool
    /// Some endpoints (cloudsearch, FM) embed the privilege in the track itself.
     public let embeddedPrivilege: TrackPrivilege?

    /// The platform this song comes from.
     public var provider: MusicProvider { platformSong.flatMap { MusicProvider(rawValue: $0.source.rawValue) } ?? .netease }
     public var artistNames: String { artists.map(\.name).joined(separator: " / ") }
     public var duration: TimeInterval { TimeInterval(durationMS) / 1000 }
     public var subtitle: String? { transNames.first ?? alias.first }

    private enum CodingKeys: String, CodingKey {
        case id, name, platformSong, watchIdentityKey
        case ar, artists
        case al, album
        case dt, duration
        case alia, alias
        case tns, fee, mv, no, cd, noCopyrightRcmd, pc, privilege
    }

     public init(id: Int, song: ProviderSong, artists: [ArtistRef], album: AlbumRef) {
        self.id = id
        name = song.name
        platformSong = song
        watchIdentityKey = nil
        self.artists = artists
        self.album = album
        durationMS = SafeNumericConversion.milliseconds(fromSeconds: song.duration)
        alias = []
        transNames = []
        fee = song.fee == 0 ? 0 : 1
        mvID = 0
        trackNo = 0
        disc = nil
        noCopyright = false
        isCloud = song.kugouCloud != nil
        embeddedPrivilege = nil
    }

    /// A song that has no platform record: a file the user imported. The
    /// absent `platformSong` is what marks it as local everywhere; the
    /// provider falls back to `.netease` only for decoding legacy data.
    public init(id: Int, localTitle: String, artists: [ArtistRef], album: AlbumRef, duration: TimeInterval, watchIdentityKey: String? = nil) {
        self.id = id
        name = localTitle
        platformSong = nil
        self.watchIdentityKey = watchIdentityKey
        self.artists = artists
        self.album = album
        durationMS = SafeNumericConversion.milliseconds(fromSeconds: duration)
        alias = []
        transNames = []
        fee = 0
        mvID = 0
        trackNo = 0
        disc = nil
        noCopyright = false
        isCloud = false
        embeddedPrivilege = nil
    }

     public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try c.decode(Int64.self, forKey: .id)
        let decodedPlatformSong = try c.decodeIfPresent(ProviderSong.self, forKey: .platformSong)
        let decodedWatchIdentityKey = try c.decodeIfPresent(String.self, forKey: .watchIdentityKey)
        platformSong = decodedPlatformSong
        if let exact = Int(exactly: rawID) {
            id = exact
            watchIdentityKey = decodedWatchIdentityKey
        } else if let decodedWatchIdentityKey {
            watchIdentityKey = decodedWatchIdentityKey
            id = PlatformMusicAPI.watchIdentifier(key: decodedWatchIdentityKey)
        } else if let decodedPlatformSong {
            watchIdentityKey = nil
            id = PlatformMusicAPI.watchIdentifier(key: PlatformMusicAPI.songIdentityKey(decodedPlatformSong))
        } else if rawID > 0 {
            let key = "netease:song:\(rawID)"
            watchIdentityKey = key
            id = PlatformMusicAPI.watchIdentifier(key: key)
        } else {
            watchIdentityKey = nil
            id = PlatformMusicAPI.watchIdentifier(key: "track:\(rawID)")
        }
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        let kugouRefs = platformSong.flatMap { $0.source == .kugou ? PlatformMusicAPI.kugouReferences($0) : nil }
        artists = kugouRefs?.0 ?? (try? c.decode([ArtistRef].self, forKey: .ar))
            ?? (try? c.decode([ArtistRef].self, forKey: .artists)) ?? []
        album = kugouRefs?.1 ?? (try? c.decode(AlbumRef.self, forKey: .al))
            ?? (try? c.decode(AlbumRef.self, forKey: .album))
            ?? AlbumRef(id: 0, name: "", picUrl: nil)
        durationMS = (try? c.decode(Int.self, forKey: .dt))
            ?? (try? c.decode(Int.self, forKey: .duration)) ?? 0
        alias = (try? c.decode([String].self, forKey: .alia))
            ?? (try? c.decode([String].self, forKey: .alias)) ?? []
        transNames = (try? c.decode([String].self, forKey: .tns)) ?? []
        fee = (try? c.decode(Int.self, forKey: .fee)) ?? 0
        mvID = (try? c.decode(Int.self, forKey: .mv)) ?? 0
        trackNo = (try? c.decode(Int.self, forKey: .no)) ?? 0
        disc = try? c.decode(String.self, forKey: .cd)
        noCopyright = c.contains(.noCopyrightRcmd)
            && (try? c.decodeNil(forKey: .noCopyrightRcmd)) == false
        isCloud = c.contains(.pc) && (try? c.decodeNil(forKey: .pc)) == false
        embeddedPrivilege = try? c.decode(TrackPrivilege.self, forKey: .privilege)
    }

     public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(platformSong, forKey: .platformSong)
        try c.encodeIfPresent(watchIdentityKey, forKey: .watchIdentityKey)
        try c.encode(artists, forKey: .ar)
        try c.encode(album, forKey: .al)
        try c.encode(durationMS, forKey: .dt)
        try c.encode(alias, forKey: .alia)
        try c.encode(transNames, forKey: .tns)
        try c.encode(fee, forKey: .fee)
        try c.encode(mvID, forKey: .mv)
        try c.encode(trackNo, forKey: .no)
        try c.encodeIfPresent(disc, forKey: .cd)
        if isCloud { try c.encode([String: String](), forKey: .pc) }
        if noCopyright { try c.encode([String: String](), forKey: .noCopyrightRcmd) }
        try c.encodeIfPresent(embeddedPrivilege, forKey: .privilege)
    }

    public var isGoCoLocal: Bool {
        if let watchIdentityKey { return watchIdentityKey.hasPrefix("local:") }
        return platformSong == nil && id < 0
    }

    public var platformIdentityKey: String? {
        if let watchIdentityKey { return isGoCoLocal ? nil : watchIdentityKey }
        if let platformSong { return PlatformMusicAPI.songIdentityKey(platformSong) }
        return id > 0 ? "netease:song:\(id)" : nil
    }

    public func projectedForWatch(localContentHash: String? = nil) -> Track {
        if let localContentHash {
            return Track(copying: self, id: id, key: "local:\(localContentHash)", watch: true)
        }
        guard let key = platformIdentityKey else { return self }
        let watchID = PlatformMusicAPI.watchIdentifier(key: key)
        return Track(copying: self, id: watchID, key: key, watch: true)
    }

    public func resolvedForCurrentDevice() -> Track {
        guard !isGoCoLocal, let key = platformIdentityKey else { return self }
        return Track(copying: self, id: PlatformMusicAPI.deviceIdentifier(key: key), key: key, watch: false)
    }

    private init(copying track: Track, id: Int, key: String, watch: Bool) {
        self.id = id
        name = track.name
        if watch, let song = track.platformSong {
            let fields = song.pluginData?.filter { $0.key == "_id" || $0.key == "_kind" }
            platformSong = ProviderSong(
                id: id,
                name: song.name,
                artists: song.artists,
                album: song.album,
                coverURL: song.coverURL,
                duration: song.duration,
                source: song.source,
                qqMid: song.qqMid,
                qqMediaMid: song.qqMediaMid,
                qqAlbumMID: song.qqAlbumMID,
                qqArtistReferences: song.qqArtistReferences,
                kugouHash: song.kugouHash,
                kugouAlbumAudioId: song.kugouAlbumAudioId,
                kugouMixSongID: song.kugouMixSongID,
                kugouAlbumId: song.kugouAlbumId,
                kugouQualityHashes: song.kugouQualityHashes,
                kugouCloud: song.kugouCloud,
                qishui: song.qishui,
                bodian: song.bodian,
                bilibili: song.bilibili,
                fee: song.fee,
                pluginData: fields
            )
        } else {
            platformSong = track.platformSong
        }
        watchIdentityKey = key
        artists = track.artists.map {
            ArtistRef(id: watch ? Int(Int32(exactly: $0.id) ?? 0) : $0.id, name: $0.name)
        }
        album = AlbumRef(
            id: watch ? Int(Int32(exactly: track.album.id) ?? 0) : track.album.id,
            name: track.album.name, picUrl: track.album.picUrl
        )
        durationMS = track.durationMS
        alias = track.alias
        transNames = track.transNames
        fee = track.fee
        mvID = watch ? Int(Int32(exactly: track.mvID) ?? 0) : track.mvID
        trackNo = track.trackNo
        disc = track.disc
        noCopyright = track.noCopyright
        isCloud = track.isCloud
        embeddedPrivilege = track.embeddedPrivilege.flatMap {
            !watch || Int32(exactly: $0.id) != nil ? $0 : nil
        }
    }
}

/// Playability flags per track, returned in parallel `privileges` arrays.
 public struct TrackPrivilege: Codable, Hashable {
     public let id: Int
     public let fee: Int?
     public let pl: Int?
     public let st: Int?
     public let cs: Bool?
     public let maxbr: Int?
}

 public enum TrackPlayability: Hashable {
    case playable
    case vipOnly
    case paidAlbum
    case noCopyright
    case delisted

     public var reason: String? {
        switch self {
        case .playable: return nil
        case .vipOnly: return String(localized: "VIP 专属")
        case .paidAlbum: return String(localized: "付费专辑")
        case .noCopyright: return String(localized: "无版权")
        case .delisted: return String(localized: "已下架")
        }
    }
}

extension Track {
    /// Mirrors YesPlayMusic's `isTrackPlayable` decision chain,
    /// with the VIP check widened to cover 黑胶 SVIP (vipType 110 etc).
     public func playability(privilege: TrackPrivilege?, isLoggedIn: Bool, vipType: Int) -> TrackPlayability {
        // Other platforms enforce membership and availability when resolving their URL.
        if platformSong != nil { return .playable }
        let privilege = privilege ?? embeddedPrivilege
        if let pl = privilege?.pl, pl > 0 { return .playable }
        if isLoggedIn, privilege?.cs == true { return .playable }
        let effectiveFee = privilege?.fee ?? fee
        if effectiveFee == 1 {
            return vipType > 0 ? .playable : .vipOnly
        }
        if effectiveFee == 4 { return .paidAlbum }
        if noCopyright { return .noCopyright }
        if let st = privilege?.st, st < 0, isLoggedIn { return .delisted }
        return .playable
    }
}

extension Array where Element == Track {
    @discardableResult
     public mutating func replaceRecommendation(_ rejected: Track, with replacement: Track) -> Bool {
        guard let index = firstIndex(where: { $0.id == rejected.id }),
              replacement.id != rejected.id,
              !contains(where: { $0.id == replacement.id }) else { return false }
        self[index] = replacement
        return true
    }
}


extension Track {
     public var musicShareURL: URL? {
        guard let song = platformSong else { return URL(string: "https://music.163.com/#/song?id=\(id)") }
        if song.source == .qishui, let id = song.qishui?.trackID { return URL(string: "https://music.douyin.com/qishui/share/track?track_id=\(id)") }
        if song.source == .qq, let mid = song.qqMid { return URL(string: "https://y.qq.com/n/ryqq/songDetail/\(mid)") }
        if song.source == .kugou, let hash = song.kugouHash { return URL(string: "https://www.kugou.com/song/#hash=\(hash)") }
        // Bodian serves Kuwo's catalog under the same music ids.
        if song.source == .bodian, let id = song.bodian?.musicID { return URL(string: "https://www.kuwo.cn/play_detail/\(id)") }
        if song.source == .bilibili, let bvid = song.bilibili?.bvid { return URL(string: "https://www.bilibili.com/video/\(bvid)") }
        return nil
    }
}

extension Track {
     public func playbackURL(_ address: String) -> URL? {
#if canImport(JavaScriptCore)
        if platformSong?.source.isBuiltIn == false, let url = URL(string: address), let local = QMCAudio.localURL(url) {
            return local
        }
#endif
        if let source = platformSong?.source, source == .qishui || !source.isBuiltIn,
           let url = URL(string: address), let local = QishuiAudio.localURL(url) {
            return local
        }
        if platformSong?.source == .bilibili,
           let url = URL(string: address), let local = BilibiliAudio.localURL(url) {
            return local
        }
        return remotePlaybackURL(address)
    }

    /// Only NetEase serves every audio host over both schemes. The other platforms
    /// hand out (and probe) an exact address; upgrading its scheme can select a
    /// different TLS endpoint with an invalid certificate.
     public func remotePlaybackURL(_ address: String) -> URL? {
        let value = (platformSong?.source ?? .netease) != .netease ? address : address.replacingOccurrences(of: "http://", with: "https://")
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return url
    }
}
