#if canImport(JavaScriptCore)
import Foundation

/// Converts between the official plugin SDK JSON shapes and GoCo's provider
/// models. Plugin-private data is kept under `pluginData` and returned
/// unchanged on later calls.
enum PluginModels {
    static let handleKey = "_id"
    static let artistsKey = "_artists"
    static let albumKey = "_album"
    static let likedKey = "_liked"
    static let dailyKey = "_daily"
    static let kindKey = "_kind"
    static let fixedKey = "_fixed"
    private static let collisionsKey = "_gocoReserved"
    private static let reservedKeys: Set<String> = [handleKey, artistsKey, albumKey, likedKey, dailyKey, kindKey, fixedKey, collisionsKey]

    private static func storedData(_ value: JSONValue?) -> PluginData {
        var fields = value?.object ?? [:]
        let collisions = fields.filter { reservedKeys.contains($0.key) }
        if !collisions.isEmpty {
            for key in collisions.keys { fields.removeValue(forKey: key) }
            fields[collisionsKey] = .object(collisions)
        }
        return fields
    }

    private static func originalData(_ fields: PluginData) -> PluginData {
        var result = fields.filter { !reservedKeys.contains($0.key) }
        for (key, value) in fields[collisionsKey]?.object ?? [:] { result[key] = value }
        return result
    }

    static func durationMS(_ value: JSONValue?) -> Int? {
        guard let duration = value?.double, (0...Double(Int32.max)).contains(duration) else { return nil }
        return Int(duration.rounded())
    }

    // MARK: Plugin → GoCo

    private static func identifierString(_ value: JSONValue?) -> String? {
        if let text = value?.string, !text.isEmpty { return text }
        if let number = value?.int { return String(number) }
        return nil
    }

    static func song(_ value: JSONValue, provider: MusicProvider) -> ProviderSong? {
        guard let object = value.object, let id = identifierString(object["id"]) else { return nil }
        var data = storedData(object["data"])
        data[handleKey] = .string(id)
        let artists = credits(object["artists"] ?? object["artist"])
        if !artists.isEmpty {
            data[artistsKey] = .array(artists.map {
                ["id": $0.id.map(JSONValue.string) ?? .null, "name": .string($0.name)]
            })
        }
        var albumName = ""
        switch object["album"] {
        case .string(let name): albumName = name
        case .object(let album):
            albumName = album["name"]?.string ?? album["title"]?.string ?? ""
            if let albumID = identifierString(album["id"]) {
                data[albumKey] = ["id": .string(albumID), "name": .string(albumName)]
            }
        default: break
        }
        let fee = object["fee"]?.int ?? (object["vip"]?.bool == true ? 1 : 0)
        let kind = object["kind"]?.string == "cloud" ? "cloud" : "song"
        if kind == "cloud" { data[kindKey] = .string(kind) }
        let stableID = PlatformMusicAPI.identifier(provider: provider, kind: kind, value: id)
        return ProviderSong(
            id: stableID,
            name: object["title"]?.string ?? object["name"]?.string ?? "",
            artists: artists.map(\.name).joined(separator: " / "),
            album: albumName,
            coverURL: url(object["coverUrl"]),
            duration: Double(durationMS(object["durationMs"]) ?? 0) / 1000,
            source: ProviderSongSource(provider: provider),
            fee: fee,
            pluginData: data
        )
    }

    static func songs(_ value: JSONValue?, provider: MusicProvider) -> [ProviderSong] {
        items(value).compactMap { song($0, provider: provider) }
    }

    static func playlist(_ value: JSONValue, provider: MusicProvider) -> ProviderPlaylist? {
        guard let object = value.object, let id = identifierString(object["id"]) else { return nil }
        var data = storedData(object["data"])
        data[handleKey] = .string(id)
        let type = object["type"]?.string ?? "playlist"
        if type != "playlist" { data[kindKey] = .string(type) }
        if object["isLiked"]?.bool == true { data[likedKey] = true }
        if object["isDaily"]?.bool == true { data[dailyKey] = true }
        if object["subscribable"]?.bool == false { data[fixedKey] = true }
        let stableID = PlatformMusicAPI.identifier(provider: provider, kind: type == "radio" ? "radio" : "playlist", value: id)
        var playlist = ProviderPlaylist(
            id: stableID,
            name: object["title"]?.string ?? object["name"]?.string ?? "",
            coverURL: url(object["coverUrl"]),
            trackCount: object["trackCount"]?.int ?? 0,
            source: ProviderSongSource(provider: provider)
        )
        playlist.ownerID = object["ownerId"]?.string
        playlist.isOwned = object["isOwned"]?.bool
        playlist.isSubscribed = object["isSubscribed"]?.bool
        playlist.creatorName = object["creatorName"]?.string ?? ""
        playlist.creatorAvatarURL = url(object["creatorAvatarUrl"])
        playlist.description = object["description"]?.string
        playlist.copywriter = object["copywriter"]?.string
        playlist.playCount = object["playCount"]?.int
        playlist.pluginData = data
        return playlist
    }

    static func playlists(_ value: JSONValue?, provider: MusicProvider) -> [ProviderPlaylist] {
        items(value).compactMap { playlist($0, provider: provider) }
    }

    static func album(_ value: JSONValue, provider: MusicProvider) -> ProviderAlbum? {
        guard let object = value.object, let id = identifierString(object["id"]) else { return nil }
        let artist: String
        let artistID: String?
        switch object["artist"] ?? object["artists"] {
        case .string(let name):
            artist = name
            artistID = nil
        case let other?:
            let list = credits(other)
            artist = list.map(\.name).joined(separator: " / ")
            artistID = list.first?.id
        case nil:
            artist = ""
            artistID = nil
        }
        return ProviderAlbum(
            id: id,
            name: object["title"]?.string ?? object["name"]?.string ?? "",
            artistName: artist,
            artistID: artistID,
            coverURL: url(object["coverUrl"]),
            source: ProviderSongSource(provider: provider),
            trackCount: object["trackCount"]?.int,
            releaseType: object["releaseType"]?.string,
            releaseDateMS: object["releaseDate"]?.int,
            description: object["description"]?.string,
            company: object["company"]?.string,
            pluginData: object["data"]?.object
        )
    }

    static func albums(_ value: JSONValue?, provider: MusicProvider) -> [ProviderAlbum] {
        items(value).compactMap { album($0, provider: provider) }
    }

    static func artist(_ value: JSONValue, provider: MusicProvider) -> ProviderArtist? {
        guard let object = value.object, let id = identifierString(object["id"]) else { return nil }
        let aliases = object["aliases"]?.array?.compactMap(\.string).filter { !$0.isEmpty }
        return ProviderArtist(
            id: id,
            name: object["name"]?.string ?? "",
            coverURL: url(object["coverUrl"]),
            source: ProviderSongSource(provider: provider),
            description: object["description"]?.string,
            aliases: aliases?.isEmpty == true ? nil : aliases,
            songCount: object["songCount"]?.int,
            albumCount: object["albumCount"]?.int,
            pluginData: object["data"]?.object
        )
    }

    static func artists(_ value: JSONValue?, provider: MusicProvider) -> [ProviderArtist] {
        items(value).compactMap { artist($0, provider: provider) }
    }

    static func items(_ value: JSONValue?) -> [JSONValue] {
        value?.array ?? value?["items"]?.array ?? []
    }

    static func url(_ value: JSONValue?) -> URL? {
        guard var text = value?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if text.hasPrefix("//") { text = "https:" + text }
        guard let url = URL(string: text) ?? LXScriptRuntime.url(text),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func credits(_ value: JSONValue?) -> [(id: String?, name: String)] {
        switch value {
        case .string(let text):
            return text.isEmpty ? [] : [(nil, text)]
        case .array(let list):
            return list.compactMap { item in
                if case .string(let name) = item { return (nil, name) }
                guard let name = item["name"]?.string else { return nil }
                return (identifierString(item["id"]), name)
            }
        case .object:
            return value?["name"]?.string.map { [(identifierString(value?["id"]), $0)] } ?? []
        default:
            return []
        }
    }

    // MARK: GoCo → Plugin

    static func json(_ song: ProviderSong) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(platformHandle(song)),
            "title": .string(song.name),
            "album": song.pluginData?[albumKey] ?? .string(song.album),
            "durationMs": .number((song.duration * 1000).rounded()),
            "fee": .number(Double(song.fee)),
        ]
        object["artists"] = song.pluginData?[artistsKey] ?? .array(song.artists.components(separatedBy: " / ").filter { !$0.isEmpty }.map { ["name": .string($0)] })
        object["kind"] = song.pluginData?[kindKey]
        if let cover = song.coverURL { object["coverUrl"] = .string(cover.absoluteString) }
        object["data"] = .object(data(of: song))
        return .object(object)
    }

    static func platformHandle(_ song: ProviderSong) -> String {
        if let handle = song.pluginData?[handleKey]?.string, !handle.isEmpty { return handle }
        if song.source == .bilibili, let id = song.bilibili?.stableID, !id.isEmpty { return id }
        if song.source == .qq, let mid = song.qqMid, !mid.isEmpty { return mid }
        if song.source == .kugou, let hash = song.kugouHash, !hash.isEmpty { return hash.lowercased() }
        if song.source == .qishui, let id = song.qishui?.trackID, !id.isEmpty { return id }
        if song.source == .bodian, let id = song.bodian?.musicID, !id.isEmpty { return id }
        return String(song.id)
    }

    static func data(of song: ProviderSong) -> PluginData {
        if let data = song.pluginData { return originalData(data) }
        var fields = legacyFields(song) ?? [:]
        fields[handleKey] = .string(platformHandle(song))
        return fields
    }

    static func json(_ playlist: ProviderPlaylist) -> JSONValue {
        var object: [String: JSONValue] = [
            "title": .string(playlist.name),
            "trackCount": .number(Double(playlist.trackCount)),
            "id": .string(playlist.pluginData?[handleKey]?.string ?? playlist.bilibili?.mediaID ?? String(playlist.id)),
            "type": playlist.pluginData?[kindKey] ?? .string("playlist"),
        ]
        if let cover = playlist.coverURL { object["coverUrl"] = .string(cover.absoluteString) }
        if let owner = playlist.ownerID { object["ownerId"] = .string(owner) }
        if let owned = playlist.isOwned { object["isOwned"] = .bool(owned) }
        if let subscribed = playlist.isSubscribed { object["isSubscribed"] = .bool(subscribed) }
        if playlist.pluginData?[likedKey]?.bool == true { object["isLiked"] = true }
        if playlist.pluginData?[dailyKey]?.bool == true { object["isDaily"] = true }
        object["data"] = .object(playlist.pluginData.map(originalData) ?? legacyFields(playlist) ?? [:])
        return .object(object)
    }

    static func json(_ album: ProviderAlbum) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(album.id),
            "title": .string(album.name),
            "artists": .string(album.artistName),
        ]
        if let cover = album.coverURL { object["coverUrl"] = .string(cover.absoluteString) }
        if let trackCount = album.trackCount { object["trackCount"] = .number(Double(trackCount)) }
        if let data = album.pluginData { object["data"] = .object(data) }
        return .object(object)
    }

    static func json(_ artist: ProviderArtist) -> JSONValue {
        var object: [String: JSONValue] = ["id": .string(artist.id), "name": .string(artist.name)]
        if let cover = artist.coverURL { object["coverUrl"] = .string(cover.absoluteString) }
        if let data = artist.pluginData { object["data"] = .object(data) }
        return .object(object)
    }

    private static func legacyFields<T: Encodable>(_ value: T) -> PluginData? {
        guard let data = try? JSONEncoder().encode(value),
              var object = try? JSONDecoder().decode(PluginData.self, from: data) else { return nil }
        for key in ["id", "name", "artists", "album", "coverURL", "duration", "source", "fee",
                    "trackCount", "creatorName", "specialType", "pluginData"] {
            object[key] = nil
        }
        return object
    }

    // MARK: Lyrics

    static func lyrics(_ value: JSONValue) throws -> LyricResponse {
        if value["instrumental"]?.bool == true { return ProviderLyricText.instrumentalResponse() }
        var lrc = value["lrc"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        var yrc = value["yrc"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let translation = value["translation"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let romanization = value["romanization"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        if let main = value["main"], let text = main["text"]?.string, !text.isEmpty {
            let format = (main["format"]?.string ?? "lrc").lowercased()
            let encrypted = main["encrypted"]?.bool == true
            switch format {
            case "qrc":
                let plain = encrypted ? try ContentDecryption.lyrics(.qrc, text) : text
                let normalized = QRCLyricNormalizer.normalize(plain)
                if !normalized.isEmpty, LyricsParser.parseYRC(normalized).contains(where: { $0.words?.isEmpty == false }) {
                    yrc = normalized
                    lrc = lrc ?? lrcLines(fromYRC: normalized)
                } else {
                    lrc = lrc ?? plain
                }
            case "krc":
                let plain = encrypted ? try ContentDecryption.lyrics(.krc, text) : text
                var response = try AlternativeLyricsAPI.parseKRC(plain)
                if let translation, response.tlyric == nil { response.tlyric = .init(lyric: translation) }
                return response
            case "lrcx":
                var response = BodianMusicAPI.lyricResponse(text)
                if let translation, response.tlyric == nil { response.tlyric = .init(lyric: translation) }
                return response
            case "yrc":
                yrc = text
                lrc = lrc ?? lrcLines(fromYRC: text)
            default:
                lrc = text
            }
        }
        guard let lrc, !lrc.isEmpty else {
            return LyricResponse(lrc: nil, tlyric: nil, romalrc: nil, yrc: nil, ytlrc: nil, yromalrc: nil,
                                 lyricUser: nil, transUser: nil, nolyric: true, uncollected: nil)
        }
        return LyricResponse(
            lrc: .init(lyric: lrc),
            tlyric: translation.map { .init(lyric: $0) },
            romalrc: romanization.map { .init(lyric: $0) },
            yrc: yrc.map { .init(lyric: $0) },
            ytlrc: nil,
            yromalrc: nil,
            lyricUser: nil,
            transUser: nil,
            nolyric: nil,
            uncollected: nil
        )
    }

    static func lrcLines(fromYRC yrc: String) -> String {
        LyricsParser.parseYRC(yrc).compactMap { line in
            guard let milliseconds = durationMS(.number(line.time * 1000)) else { return nil }
            return String(format: "[%02d:%02d.%03d]%@", milliseconds / 60000, milliseconds / 1000 % 60, milliseconds % 1000, line.text)
        }.joined(separator: "\n")
    }
}
#endif
