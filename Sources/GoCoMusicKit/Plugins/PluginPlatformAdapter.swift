#if canImport(JavaScriptCore)
import CryptoKit
import Foundation

/// Bridges one registered plugin source into GoCo's provider models. The
/// built-in platforms keep their existing native adapters; this type is used
/// only for plugin sources.
@MainActor
public final class PluginPlatformAdapter {
    public let pluginID: String
    let runtime: PluginRuntime
    private var cloudEntries: [Int: JSONValue] = [:]
    private var commentIDs: [Int: String] = [:]
    private var authRequiredWhileSignedOutRevision: UUID?
    private static let maxCachedCommentIDs = 500
    private(set) var revision: UUID? = UUID() {
        didSet {
            guard revision != oldValue else { return }
            cloudEntries.removeAll()
            commentIDs.removeAll()
            authRequiredWhileSignedOutRevision = nil
            for task in pendingDecryptions.values { task.cancel() }
            pendingDecryptions.removeAll()
        }
    }
    private var pendingDecryptions: [UUID: Task<URL, Error>] = [:]
    private(set) var source: PluginManifest.Source
    private(set) var registration: PluginSourceRegistration

    public var provider: MusicProvider { MusicProvider(rawValue: source.id)! }
    public var name: String { source.name.localized }
    public var shortName: String { (source.shortName ?? source.name).localized }
    public private(set) var hasSession = false
    public private(set) var sessionUserID: String?
    public private(set) var sessionNickname: String?
    public private(set) var sessionAvatar: String?

    init(pluginID: String, runtime: PluginRuntime, source: PluginManifest.Source) {
        self.pluginID = pluginID
        self.runtime = runtime
        self.source = source
        registration = PluginSourceRegistration(capabilities: [:], hasAvailability: false)
    }

    func update(_ registration: PluginSourceRegistration, source: PluginManifest.Source) {
        if revision == nil { revision = UUID() }
        self.registration = registration
        self.source = source
    }

    func invalidate() {
        revision = nil
        clearSession()
    }

    func has(_ capability: String, _ member: String) -> Bool {
        revision != nil && registration.has(capability, member)
    }

    func publishDescriptor() {
        guard !provider.isBuiltIn else { return }
        let features = Self.features(of: registration)
        let blocks = Self.homeBlocks(of: registration)
        let modules = Self.homeModules(of: registration)
        let mix = registration.value("coda.home@1", "continuousMix")?.string.flatMap(PluginContinuousMix.init(rawValue:))
        let dailyTitle = registration.value("coda.home@1", "dailyTitle")?.string
            ?? registration.value("recommendations@1", "dailyTitle")?.string
            ?? "每日推荐"
        let dailyRefreshNote = registration.value("recommendations@1", "dailyRefreshNote")?.string
        let likedAlways = registration.value("library@1", "likedSongsAlwaysAvailable")?.bool == true
        let followsByName = registration.value("library@1", "followsArtistsByName")?.bool == true
        let recentsLimit = registration.value("library@1", "recentPlaysLimit")?.int.flatMap { $0 > 0 ? $0 : nil }
        PluginSourceDirectory.shared.register(.init(
            provider: provider,
            name: name,
            shortName: shortName,
            features: features,
            homeModules: modules,
            homeBlocks: blocks,
            continuousMix: mix,
            dailySongsTitle: dailyTitle,
            dailyRefreshNote: dailyRefreshNote,
            playlistSectionTitle: registration.value("library@1", "playlistSectionTitle")?.string ?? "我的播放列表",
            likedSongsAlwaysAvailable: likedAlways,
            followsArtistsByName: followsByName,
            recentPlaysLimit: recentsLimit,
            palette: source.mark?.palette ?? [],
            glyph: source.mark?.glyph,
            pluginID: pluginID
        ))
    }

    func removeDescriptors() {
        guard !provider.isBuiltIn else { return }
        PluginSourceDirectory.shared.remove(provider)
    }

    // MARK: Invocation

    private static let authGatedGuestCalls: Set<String> = [
        "search@1.searchSongs",
        "coda.browse@1.getNewAlbums",
        "coda.browse@1.getTopArtists",
        "coda.home@1.getHomeFeed",
        "explore@1.getSectionItems",
        "recommendations@1.getRecommendedCollections",
    ]

    func call(_ capability: String, _ member: String, _ arguments: [JSONValue] = [],
              timeout: TimeInterval? = nil) async throws -> JSONValue {
        try Task.checkCancellation()
        guard let revision else { throw PluginError.notRunning }
        let isAvailability = capability.isEmpty && member == "getAvailability" && registration.hasAvailability
        guard isAvailability || has(capability, member) else { throw MusicProviderError.unsupported }
        let key = "\(capability).\(member)"
        if !hasSession,
           authRequiredWhileSignedOutRevision == revision,
           Self.authGatedGuestCalls.contains(key) {
            throw PluginError(code: "auth-required", message: String(localized: "请先登录 \(name)。"))
        }
        let ticket = MusicProviderContext.shared.ticket
        let enforcesContextTicket = MusicProviderContext.scoped == nil && MusicProviderContext.shared.current == provider
        do {
            let result = try await runtime.invoke(source: source.id, capability: capability, member: member,
                                                  arguments, timeout: timeout)
            if enforcesContextTicket { try MusicProviderContext.shared.check(ticket) } else { try Task.checkCancellation() }
            guard self.revision == revision else { throw CancellationError() }
            return result
        } catch let error as PluginError {
            if enforcesContextTicket { try MusicProviderContext.shared.check(ticket) } else { try Task.checkCancellation() }
            guard self.revision == revision else { throw CancellationError() }
            if error.code == "auth-required", !hasSession {
                authRequiredWhileSignedOutRevision = revision
            }
            switch error.code {
            case "unsupported": throw MusicProviderError.unsupported
            case "not-found": throw MusicProviderError.missingTrack
            default: throw error
            }
        }
    }

    // MARK: Login

    public var qrChannels: [(id: String, name: String, prompt: String?, singleDeviceHint: String?)] {
        registration.value("auth@1", "qrChannels")?.array?.compactMap { item in
            guard let id = item["id"]?.string else { return nil }
            return (id, item["name"]?.string ?? id, item["prompt"]?.string, item["singleDeviceHint"]?.string)
        } ?? []
    }

    public var supportsQRLogin: Bool { has("auth@1", "createQr") && has("auth@1", "checkLogin") }
    public var supportsSMSLogin: Bool { has("auth@1", "sendSmsCode") && has("auth@1", "smsLogin") }
    public var supportsWebLogin: Bool { has("auth@1", "webLogin") }

    public func createQR(channel: String? = nil) async throws -> JSONValue {
        try await call("auth@1", "createQr", channel.map { [.string($0)] } ?? [])
    }

    public func checkLogin(key: String) async throws -> JSONValue {
        try await call("auth@1", "checkLogin", [.string(key)])
    }

    public func cancelQR(key: String) async {
        _ = try? await call("auth@1", "cancelQr", [.string(key)])
    }

    public func sendSmsCode(phone: String, countryCode: String) async throws -> Int? {
        let value = try await call("auth@1", "sendSmsCode", [.object(["phone": .string(phone), "countryCode": .string(countryCode)])], timeout: 600)
        return value["resendSeconds"]?.int
    }

    public func smsLogin(phone: String, countryCode: String, code: String) async throws -> (credentials: [String: String], nickname: String?) {
        let value = try await call("auth@1", "smsLogin", [
            .object(["phone": .string(phone), "countryCode": .string(countryCode), "code": .string(code)]),
        ], timeout: 600)
        return (Self.credentials(value["credentials"]), value["nickname"]?.string)
    }

    public func webLogin() async throws -> (credentials: [String: String], nickname: String?) {
        let value = try await call("auth@1", "webLogin", timeout: 600)
        return (Self.credentials(value["credentials"]), value["nickname"]?.string)
    }

    public func cancelLogin() async {
        _ = try? await call("auth@1", "cancelLogin")
    }

    public func restoreSession(_ credentials: [String: String]) async throws {
        guard revision != nil else { throw PluginError.notRunning }
        if has("auth@1", "restoreSession") {
            _ = try await call("auth@1", "restoreSession", [.object(credentials.mapValues(JSONValue.string))])
        }
    }

    public func activateSession(_ credentials: [String: String], nickname: String, userID: String) async throws {
        guard revision != nil else { throw PluginError.notRunning }
        let session = UUID()
        revision = session
        let ticket = MusicProviderContext.shared.ticket
        let enforcesContextTicket = MusicProviderContext.scoped == nil && MusicProviderContext.shared.current == provider
        try await restoreSession(credentials)
        let fetched = await profile(credentials)
        if enforcesContextTicket { try MusicProviderContext.shared.check(ticket) } else { try Task.checkCancellation() }
        guard revision == session else { throw CancellationError() }
        hasSession = true
        sessionUserID = userID
        sessionNickname = fetched?.nickname ?? (nickname.isEmpty ? nil : nickname)
        sessionAvatar = fetched?.avatar
    }

    public func logout() async {
        guard revision != nil else { return }
        revision = UUID()
        clearSession()
        _ = try? await call("auth@1", "logout")
    }

    private func clearSession() {
        hasSession = false
        sessionUserID = nil
        sessionNickname = nil
        sessionAvatar = nil
    }

    public func validate(_ credentials: [String: String]) async -> MusicAccountValidity {
        guard has("auth@1", "validate") else { return .unknown }
        guard let value = try? await call("auth@1", "validate", [.object(credentials.mapValues(JSONValue.string))]) else { return .unknown }
        switch value.string {
        case "valid": return .valid
        case "invalid": return .invalid
        default: return .unknown
        }
    }

    public func profile(_ credentials: [String: String]) async -> (nickname: String?, avatar: String?, userID: String?)? {
        guard has("auth@1", "getProfile"),
              let value = try? await call("auth@1", "getProfile", [.object(credentials.mapValues(JSONValue.string))]) else { return nil }
        let userID = value["userId"]?.string ?? value["id"]?.string ?? value["userID"]?.string
        return (value["nickname"]?.string, PluginModels.url(value["avatarUrl"])?.absoluteString, userID)
    }

    private static func credentials(_ value: JSONValue?) -> [String: String] {
        (value?.object ?? [:]).compactMapValues(\.string)
    }

    // MARK: Search and library

    func search(_ keyword: String, type: NeteaseAPI.SearchType, limit: Int, offset: Int) async throws -> NeteaseAPI.SearchResult {
        let member: String
        switch type {
        case .songs: member = "searchSongs"
        case .albums: member = "searchAlbums"
        case .artists: member = "searchArtists"
        case .playlists: member = "searchPlaylists"
        }
        let value = try await call("search@1", member, [.string(keyword), .number(Double(limit)), .number(Double(offset))])
        let api = PlatformMusicAPI.shared
        switch type {
        case .songs:
            return .init(songs: try api.tracks(PluginModels.songs(value, provider: provider)), albums: nil, artists: nil, playlists: nil,
                         songCount: value["total"]?.int, albumCount: nil, artistCount: nil, playlistCount: nil)
        case .albums:
            return .init(songs: nil, albums: try api.registerProviderAlbums(PluginModels.albums(value, provider: provider), provider: provider),
                         artists: nil, playlists: nil, songCount: nil, albumCount: value["total"]?.int, artistCount: nil, playlistCount: nil)
        case .artists:
            return .init(songs: nil, albums: nil,
                         artists: try api.registerProviderArtists(PluginModels.artists(value, provider: provider), provider: provider),
                         playlists: nil, songCount: nil, albumCount: nil, artistCount: value["total"]?.int, playlistCount: nil)
        case .playlists:
            let summaries = try PluginModels.playlists(value, provider: provider).map { try api.playlist($0) }
            return .init(songs: nil, albums: nil, artists: nil, playlists: summaries,
                         songCount: nil, albumCount: nil, artistCount: nil, playlistCount: value["total"]?.int)
        }
    }

    func userPlaylists() async throws -> [PlaylistSummary] {
        let value = try await call("library@1", "getUserPlaylists")
        return try PluginModels.playlists(value, provider: provider).map { try PlatformMusicAPI.shared.playlist($0) }
    }

    func recommendedPlaylists(limit: Int) async throws -> [PlaylistSummary] {
        let value = try await call("recommendations@1", "getRecommendedCollections", [.number(Double(limit))])
        return try PluginModels.playlists(value, provider: provider).map { try PlatformMusicAPI.shared.playlist($0) }
    }

    public var supportsDirectLikedSongs: Bool { has("library@1", "getLikedSongs") }

    func likedSongs() async throws -> [Track] {
        if has("library@1", "getLikedSongs") {
            return try PlatformMusicAPI.shared.tracks(PluginModels.songs(
                try await call("library@1", "getLikedSongs"), provider: provider))
        }
        guard let liked = try await userPlaylists().first(where: { $0.isLikedSongsList }) else { return [] }
        return try await PlatformMusicAPI.shared.playlistDetail(id: liked.id).playlist.tracks
    }

    func recentSongs(limit: Int) async throws -> [RecentSongPlayRecord] {
        let value = try await call("library@1", "getRecentSongs", [.number(Double(limit))])
        let now = Date()
        return try PluginModels.items(value).enumerated().compactMap { index, item in
            let songValue = item["song"] ?? item
            guard let song = PluginModels.song(songValue, provider: provider) else { return nil }
            let playedAt = item["playedAt"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) }
                ?? now.addingTimeInterval(-Double(index))
            return RecentSongPlayRecord(song: try PlatformMusicAPI.shared.register(song), playedAt: playedAt)
        }
    }

    func followedArtists() async throws -> [ArtistSummary] {
        let value = try await call("library@1", "getFollowedArtists")
        return try PlatformMusicAPI.shared.registerProviderArtists(PluginModels.artists(value, provider: provider), provider: provider)
    }

    func savedAlbums() async throws -> [AlbumSummary] {
        let value = try await call("library@1", "getUserAlbums")
        return try PlatformMusicAPI.shared.registerProviderAlbums(PluginModels.albums(value, provider: provider), provider: provider)
    }

    func newAlbums(limit: Int, offset: Int) async throws -> [AlbumSummary] {
        let value = try await call("coda.browse@1", "getNewAlbums",
                                   [.number(Double(limit)), .number(Double(offset))])
        return try PlatformMusicAPI.shared.registerProviderAlbums(PluginModels.albums(value, provider: provider), provider: provider)
    }

    func topArtists(limit: Int) async throws -> [ArtistSummary] {
        let value = try await call("coda.browse@1", "getTopArtists", [.number(Double(limit))])
        return try PlatformMusicAPI.shared.registerProviderArtists(PluginModels.artists(value, provider: provider), provider: provider)
    }

    func cloudSongs() async throws -> NeteaseAPI.CloudResponse {
        let value = try await call("coda.cloud@1", "getCloudTracks")
        var entries: [Int: JSONValue] = [:]
        let items: [CloudSongItem] = try PluginModels.items(value).compactMap { row in
            let songValue = row["song"] ?? row
            if let song = PluginModels.song(songValue, provider: provider) {
                let track = try PlatformMusicAPI.shared.register(song)
                entries[track.id] = row["cloudId"] ?? .null
                return CloudSongItem(track: track, fileSize: row["fileSize"]?.int ?? 0)
            }
            guard let fileID = row["fileId"]?.string ?? row["cloudId"]?.string else { return nil }
            return try PlatformMusicAPI.decode(CloudSongItem.self, [
                "songId": PlatformMusicAPI.identifier(provider: provider, kind: "cloudFile", value: fileID),
                "songName": row["fileName"]?.string ?? "",
                "fileSize": row["fileSize"]?.int ?? 0,
            ])
        }
        cloudEntries = entries
        return .init(data: items, hasMore: value["hasMore"]?.bool ?? false,
                     size: value["size"]?.int.map(Int64.init),
                     maxSize: value["maxSize"]?.int.map(Int64.init))
    }

    public var supportsCloudUpload: Bool { has("coda.cloud@1", "uploadCloudFile") }
    public var supportsCloudDeletion: Bool { has("coda.cloud@1", "deleteCloudTrack") }
    public var listsUnmatchedFiles: Bool { registration.value("coda.cloud@1", "listsUnmatchedFiles")?.bool == true }

    func uploadCloudFile(_ url: URL) async throws {
        guard url.isFileURL, has("coda.cloud@1", "uploadCloudFile") else { throw MusicProviderError.unsupported }
        let handle = runtime.registerFile(url)
        defer { runtime.releaseFile(handle) }
        _ = try await call("coda.cloud@1", "uploadCloudFile", [.string(handle)], timeout: PluginRuntime.uploadTimeout)
    }

    func deleteCloudTrack(_ track: Track) async throws {
        guard track.provider == provider, let entry = cloudEntries[track.id] else { throw MusicProviderError.missingTrack }
        let song = try PlatformMusicAPI.shared.song(track.id)
        _ = try await call("coda.cloud@1", "deleteCloudTrack", [PluginModels.json(song), entry])
        cloudEntries[track.id] = nil
    }

    func albumSubscribed(id: Int) async throws -> Bool? {
        guard has("mutations@1", "isAlbumSubscribed") else { return nil }
        let item = try PlatformMusicAPI.shared.catalogAlbum(id)
        return try await call("mutations@1", "isAlbumSubscribed", [PluginModels.json(item)]).bool
    }

    func artistFollowed(id: Int) async throws -> Bool? {
        guard has("mutations@1", "isArtistFollowed") else { return nil }
        let item = try PlatformMusicAPI.shared.catalogArtist(id)
        return try await call("mutations@1", "isArtistFollowed", [PluginModels.json(item)]).bool
    }

    // MARK: Playlist / album / artist

    func playlistDetail(id: Int) async throws -> NeteaseAPI.PlaylistDetailResponse {
        let item = try PlatformMusicAPI.shared.catalogPlaylist(id)
        let value = try await call("catalog@1", "getPlaylistDetail", [PluginModels.json(item)])
        let api = PlatformMusicAPI.shared
        let returned = value["playlist"].flatMap { PluginModels.playlist($0, provider: provider) }
        let liked = value["isLiked"]?.bool ?? item.pluginData?["_liked"]?.bool == true
        let owned = value["isOwned"]?.bool ?? returned?.isOwned ?? item.isOwned ?? false
        let summary = try api.playlist(returned ?? item, owned: owned, liked: liked)
        var detail = PlaylistDetail(summary: summary)
        detail.subscribed = value["isSubscribed"]?.bool ?? item.isSubscribed ?? false
        detail.tracks = try api.tracks(PluginModels.songs(value["songs"] ?? value, provider: provider))
        detail.trackIds = detail.tracks.map { TrackIDRef(id: $0.id) }
        detail.trackCount = detail.tracks.count
        detail.name = returned?.name.isEmpty == false ? returned!.name : item.name
        if let desc = returned?.description ?? item.description, !desc.isEmpty {
            detail.description = desc
        }
        if let count = returned?.playCount ?? item.playCount {
            detail.playCount = count
        }
        return .init(playlist: detail, privileges: nil)
    }

    func artist(id: Int) async throws -> NeteaseAPI.ArtistResponse {
        let item = try PlatformMusicAPI.shared.catalogArtist(id)
        let value = try await call("catalog@1", "getArtistDetail", [PluginModels.json(item)])
        let returned = value["artist"].flatMap { PluginModels.artist($0, provider: provider) } ?? item
        let summary = try PlatformMusicAPI.shared.registerProviderArtists([returned], provider: provider).first
            ?? PlatformMusicAPI.decode(ArtistSummary.self, ["id": id, "name": returned.name])
        let songs = PluginModels.items(value["hotSongs"] ?? value["songs"] ?? value)
        return .init(artist: summary, hotSongs: try PlatformMusicAPI.shared.tracks(PluginModels.songs(.array(songs), provider: provider)))
    }

    func artistAlbums(id: Int, limit: Int, offset: Int) async throws -> NeteaseAPI.ArtistAlbumsResponse {
        let item = try PlatformMusicAPI.shared.catalogArtist(id)
        let value = try await call("catalog@1", "getArtistAlbums", [PluginModels.json(item), .number(Double(limit)), .number(Double(offset))])
        let albums = try PlatformMusicAPI.shared.registerProviderAlbums(PluginModels.albums(value, provider: provider), provider: provider)
        return .init(hotAlbums: albums, more: value["hasMore"]?.bool ?? value["more"]?.bool)
    }

    func album(id: Int) async throws -> AlbumDetailResponse {
        let item = try PlatformMusicAPI.shared.catalogAlbum(id)
        let value = try await call("catalog@1", "getAlbumDetail", [PluginModels.json(item)])
        let returned = value["album"].flatMap { PluginModels.album($0, provider: provider) } ?? item
        let summary = try PlatformMusicAPI.shared.registerProviderAlbums([returned], provider: provider).first
            ?? PlatformMusicAPI.decode(AlbumSummary.self, ["id": id, "name": returned.name, "artist": ["name": returned.artistName]])
        let songs = try PlatformMusicAPI.shared.tracks(PluginModels.songs(value["songs"] ?? value, provider: provider))
        let artistName = returned.artistName.isEmpty ? item.artistName : returned.artistName
        var artistID = 0
        if let rawArtistID = returned.artistID ?? item.artistID, !rawArtistID.isEmpty,
           let registeredArtist = try? PlatformMusicAPI.shared.registerProviderArtists([
               ProviderArtist(id: rawArtistID, name: artistName, coverURL: nil, source: ProviderSongSource(provider: provider))
           ], provider: provider).first {
            artistID = registeredArtist.id
        }
        var object: [String: Any] = [
            "id": id,
            "name": returned.name.isEmpty ? item.name : returned.name,
            "picUrl": (returned.coverURL ?? item.coverURL)?.absoluteString ?? "",
            "artist": ["id": artistID, "name": artistName],
            "size": returned.trackCount ?? item.trackCount ?? songs.count,
            "publishTime": returned.releaseDateMS ?? item.releaseDateMS ?? 0,
        ]
        if let subType = returned.releaseType ?? item.releaseType, !subType.isEmpty { object["subType"] = subType }
        if let description = returned.description ?? item.description, !description.isEmpty { object["description"] = description }
        if let company = returned.company ?? item.company, !company.isEmpty { object["company"] = company }
        let detail = try PlatformMusicAPI.decode(AlbumDetail.self, object)
        _ = summary
        return .init(album: detail, songs: songs)
    }

    // MARK: Playback and lyrics

    func songURLs(ids: [Int], level: String) async throws -> [SongURLData] {
        var result: [SongURLData] = []
        for id in ids {
            let song = try PlatformMusicAPI.shared.song(id)
            let value: JSONValue
            let playable: URL?
            do {
                value = try await call("playback.audio@1", "getAudioSource",
                                       [PluginModels.json(song), .string(level)],
                                       timeout: runtime.streamTimeout(source: source.id))
                playable = try await playableURL(value)
            } catch {
                guard ids.count > 1, !(error is CancellationError), revision != nil else { throw error }
                try Task.checkCancellation()
                // A single unavailable track must not discard a whole batch.
                result.append(try PlatformMusicAPI.decode(SongURLData.self, ["id": id, "code": 404]))
                continue
            }
            let url = playable?.absoluteString
            if url == nil {
                runtime.onLog?("warn", "getAudioSource returned no playable URL for \(song.name) (id=\(PluginModels.platformHandle(song)))")
            }
            let local = playable.flatMap { $0.isFileURL ? $0 : nil }
            let fileSize = try local?.resourceValues(forKeys: [.fileSizeKey]).fileSize
            let object: [String: Any] = [
                "id": id,
                "url": url.map { $0 as Any } ?? NSNull(),
                "br": Self.bitrate(value) ?? 0,
                "size": fileSize ?? value["size"]?.int ?? 0,
                "type": local?.pathExtension ?? value["format"]?.string ?? "mp3",
                "level": value["quality"]?.string ?? level,
                "code": url == nil ? 404 : 200,
                "time": PluginModels.durationMS(value["durationMs"]) ?? SafeNumericConversion.milliseconds(fromSeconds: song.duration),
            ]
            result.append(try PlatformMusicAPI.decode(SongURLData.self, object))
        }
        return result
    }

    // Plugin SDK accepts kbps and bps. GoCo stores bits per second.
    nonisolated static func bitrate(_ value: JSONValue) -> Int? {
        guard let rate = value["bitrate"]?.int, rate > 0 else { return nil }
        return rate < 10_000 ? rate * 1_000 : rate
    }

    private func options(_ value: JSONValue?) -> [AudioQualityOption] {
        let own = registration.value("playback.audio@1", "namesOwnTiers")?.bool == true
        return PluginModels.items(value).compactMap { item in
            guard let quality = (item["quality"]?.string ?? item.string).flatMap(AudioQuality.init(rawValue:)) else { return nil }
            var option = AudioQualityOption(quality: quality,
                title: item["title"]?.string ?? (own ? quality.displayName : AudioQualityOption.unifiedTitle(quality: quality)))
            option.namesOwnTiers = own
            option.actual = item["actual"]?.string.flatMap(AudioQuality.init(rawValue:))
            if let reason = item["restriction"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
                option.restriction = reason
            }
            return option
        }
    }

    func qualityOptions(id: Int) async throws -> [AudioQualityOption] {
        guard has("playback.audio@1", "qualityOptions") else {
            return options(registration.value("playback.audio@1", "qualities"))
        }
        let song = try PlatformMusicAPI.shared.song(id)
        return options(try await call("playback.audio@1", "qualityOptions", [PluginModels.json(song)]))
    }

    func audioQualities(id: Int) async throws -> [AudioQuality] {
        try await qualityOptions(id: id).filter(\.isPlayable).map(\.quality)
    }

    var fetchesWholeFile: Bool {
        registration.value("playback.audio@1", "wholeFile")?.bool == true
    }

    func isAudioAvailable() async -> Bool {
        guard let revision, has("playback.audio@1", "getAudioSource") else { return false }
        if !hasSession && authRequiredWhileSignedOutRevision == revision { return false }
        guard registration.hasAvailability else { return true }
        do {
            let result = try await call("", "getAvailability", timeout: 5)
            guard revision == self.revision, !Task.isCancelled else { return false }
            return result["configured"]?.bool ?? result.bool ?? true
        } catch {
            guard revision == self.revision, !Task.isCancelled else { return false }
            return hasSession
        }
    }

    private func unblockSong(_ query: UnblockQuery) async throws -> JSONValue? {
        guard let revision else { throw PluginError.notRunning }
        if registration.value("playback.audio@1", "foreignSongs")?.bool == true
            || !has("search@1", "searchSongs") {
            return Self.foreignSong(query)
        }
        let ticket = MusicProviderContext.shared.ticket
        let enforcesContextTicket = MusicProviderContext.scoped == nil && MusicProviderContext.shared.current == provider
        let provider = self.provider
        guard let id = AudioSourceID(platform: provider) else { return nil }
        let match = try await UnblockMatchCache.shared.song(id, query, revision: revision) {
            let page = try await self.call("search@1", "searchSongs", [.string(query.keyword), 10, 0])
            return PluginModels.songs(page, provider: provider)
        }
        if enforcesContextTicket { try MusicProviderContext.shared.check(ticket) } else { try Task.checkCancellation() }
        guard self.revision == revision else { throw CancellationError() }
        return match.map(PluginModels.json)
    }

    func resolveUnblock(_ query: UnblockQuery, quality: AudioQuality) async throws -> UnblockStream? {
        guard let song = try await unblockSong(query) else { return nil }
        let value: JSONValue
        do {
            value = try await call("playback.audio@1", "getAudioSource", [song, .string(quality.rawValue)],
                                   timeout: runtime.streamTimeout(source: source.id))
        } catch MusicProviderError.missingTrack {
            throw UnblockMiss.noMatch
        } catch let error as PluginError where ["no-stream", "unavailable"].contains(error.code) {
            throw UnblockMiss.noStream(error.message)
        }
        guard let playable = try await playableURL(value) else { return nil }
        let served = value["quality"]?.string.flatMap(AudioQuality.init(rawValue:))
        return UnblockStream(
            url: playable,
            quality: served,
            bitrate: Self.bitrate(value),
            title: value["title"]?.string ?? served.map { AudioQualityOption.unifiedTitle(quality: $0) }
        )
    }

    func unblockQualityOptions(_ query: UnblockQuery) async throws -> [AudioQualityOption] {
        guard has("playback.audio@1", "qualityOptions") else {
            return options(registration.value("playback.audio@1", "qualities"))
        }
        guard let song = try await unblockSong(query) else { return [] }
        return options(try await call("playback.audio@1", "qualityOptions", [song]))
    }

    static func foreignSong(_ query: UnblockQuery) -> JSONValue {
        var object: [String: JSONValue] = [
            "source": .string(query.origin.rawValue),
            "title": .string(query.title),
            "artists": .array(query.artists.map(JSONValue.string)),
            "album": .string(query.album),
            "durationMs": .number(Double(query.durationMS)),
        ]
        let numericID = query.neteaseID ?? query.platformSongID
        if let numericID { object["songId"] = .number(Double(numericID)) }
        if let data = query.platformData { object["data"] = .object(data) }
        let handle = query.platformHandle ?? query.qqMid ?? query.kugouHash ?? query.kuwoID ?? numericID.map(String.init)
        if let handle, !handle.isEmpty { object["id"] = .string(handle) }
        return .object(object)
    }

    func lyric(id: Int) async throws -> LyricResponse {
        let song = try PlatformMusicAPI.shared.song(id)
        let value = try await call("lyrics@1", "getLyrics", [PluginModels.json(song)])
        return try PluginModels.lyrics(value)
    }

    // MARK: Recommendations / charts

    func songList(_ capability: String, _ member: String, _ arguments: [JSONValue] = []) async throws -> [Track] {
        let value = try await call(capability, member, arguments)
        return try PlatformMusicAPI.shared.tracks(PluginModels.songs(value, provider: provider))
    }

    func similarSongs(id: Int, limit: Int) async throws -> [Track] {
        let song = try PlatformMusicAPI.shared.song(id)
        return try await songList("catalog@1", "getSimilarSongs", [PluginModels.json(song), .number(Double(limit))])
    }

    func similarArtists(id: Int) async throws -> [ArtistSummary] {
        let artist = try PlatformMusicAPI.shared.catalogArtist(id)
        let value = try await call("catalog@1", "getSimilarArtists", [PluginModels.json(artist)])
        return try PlatformMusicAPI.shared.registerProviderArtists(PluginModels.artists(value, provider: provider), provider: provider)
    }

    func intelligenceList(songID: Int, playlistID: Int) async throws -> [Track] {
        let song = try PlatformMusicAPI.shared.song(songID)
        let playlist = try? PlatformMusicAPI.shared.catalogPlaylist(playlistID)
        return try await songList("recommendations@1", "getIntelligenceList", [PluginModels.json(song), playlist.map(PluginModels.json) ?? .null])
    }

    func dislikeSong(id: Int, fm: Bool) async throws -> Track? {
        let song = try PlatformMusicAPI.shared.song(id)
        let value = try await call("recommendations@1", "dislikeSong", [PluginModels.json(song), .string(fm ? "fm" : "daily")])
        guard let replacement = PluginModels.song(value, provider: provider) else { return nil }
        return try PlatformMusicAPI.shared.register(replacement)
    }

    func browsePlaylists(_ member: String, _ arguments: [JSONValue]) async throws -> ([PlaylistSummary], JSONValue) {
        let value = try await call("coda.browse@1", member, arguments)
        let items = try PluginModels.playlists(value, provider: provider).map { try PlatformMusicAPI.shared.playlist($0) }
        return (items, value)
    }

    func recommendations(fm: Bool) async throws -> [Track] {
        let value: JSONValue
        if fm {
            value = try await call("recommendations@1", "getPersonalFm")
        } else if has("recommendations@1", "getRecommendedSongs") {
            value = try await call("recommendations@1", "getRecommendedSongs")
        } else {
            value = try await call("recommendations@1", "getDailySongs")
        }
        return try PlatformMusicAPI.shared.tracks(PluginModels.songs(value, provider: provider))
    }

    func topLists() async throws -> [ToplistItem] {
        let value = try await call("coda.charts@1", "getToplists")
        return try PluginModels.playlists(value, provider: provider).map { item in
            let summary = try PlatformMusicAPI.shared.playlist(item, chart: true)
            return try PlatformMusicAPI.decode(ToplistItem.self, [
                "id": summary.id, "name": summary.name, "coverImgUrl": summary.coverURL ?? "",
                "playCount": summary.playCount, "tracks": [],
            ])
        }
    }

    func toplistPreviewTracks(id: Int) async throws -> (tracks: [Track], previousRanks: [Int: Int], growthRatios: [Int: Double]) {
        let item = try PlatformMusicAPI.shared.catalogPlaylist(id)
        let value = try await call("coda.charts@1", "getToplistPreview", [PluginModels.json(item)])
        var songs: [Track] = []
        var previous: [Int: Int] = [:]
        var growth: [Int: Double] = [:]
        for row in PluginModels.items(value).prefix(10) {
            guard let song = PluginModels.song(row["song"] ?? row, provider: provider) else { continue }
            let track = try PlatformMusicAPI.shared.register(song)
            songs.append(track)
            if let rank = row["previousRank"]?.int { previous[track.id] = rank }
            if let ratio = row["growthRatio"]?.double { growth[track.id] = ratio }
        }
        return (songs, previous, growth)
    }

    func homeDiscovery(refresh: Bool = false) async throws -> [HomeDiscoverySlot: HomeDiscoveryContent] {
        var result: [HomeDiscoverySlot: HomeDiscoveryContent] = [:]
        if has("coda.home@1", "getHomeFeed") {
            let feed = try await call("coda.home@1", "getHomeFeed", [.bool(refresh)])
            let blocks = Self.homeBlocks(of: registration)
            for (name, content) in feed.object ?? [:] {
                let slot = HomeDiscoverySlot.slot(named: name)
                let items = content.array ?? PluginModels.items(content)
                let block = blocks.first { $0.slot == name }
                let looksLikeSongs = block?.showsSongRows
                    ?? items.contains { $0["artists"] != nil || $0["durationMs"] != nil }
                if looksLikeSongs {
                    result[slot] = .songs(try PlatformMusicAPI.shared.tracks(PluginModels.songs(content, provider: provider)))
                } else {
                    result[slot] = .playlists(try PluginModels.playlists(content, provider: provider).map { try PlatformMusicAPI.shared.playlist($0) })
                }
            }
            if !result.isEmpty { return result }
        }
        if has("recommendations@1", "getRecommendedCollections") {
            result[.playlists] = .playlists(try await recommendedPlaylists(limit: 30))
        }
        if has("recommendations@1", "getRecommendedSongs") || has("recommendations@1", "getDailySongs") {
            result[.trending] = .songs(try await recommendations(fm: false))
        }
        return result
    }

    public func listeningScenes() async throws -> [QishuiListeningScene] {
        let value = try await call("coda.home@1", "getListeningScenes")
        var seen = Set<String>()
        return PluginModels.items(value).compactMap { entry -> QishuiListeningScene? in
            guard let title = entry["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty,
                  let mode = entry["mode"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !mode.isEmpty,
                  seen.insert(mode).inserted else { return nil }
            let sceneID = entry["sceneId"]?.int ?? entry["sceneID"]?.int
            return QishuiListeningScene(title: title, mode: mode, sceneID: sceneID)
        }
    }

    func sceneFeed(state: QishuiFeedState, excluding ids: Set<String>, played: [QishuiPlayedMedia]) async throws -> QishuiFeedPage {
        var payload: [String: JSONValue] = [
            "state": [
                "startedAt": .number(Double(state.startedAt)),
                "requestCount": .number(Double(state.requestCount)),
                "cursor": .string(state.cursor),
                "hasMore": .bool(state.hasMore),
            ],
            "excluding": .array(ids.sorted().map(JSONValue.string)),
            "played": .array(played.map {
                [
                    "media_id": .string($0.id),
                    "type": .string("track"),
                    "duration": .number(Double($0.duration)),
                    "played_mills": .number(Double($0.milliseconds)),
                ]
            }),
        ]
        switch state.kind {
        case .scene(let scene):
            payload["kind"] = .string("scene")
            var scenePayload: [String: JSONValue] = [
                "title": .string(scene.title),
                "mode": .string(scene.mode),
            ]
            if let sceneID = scene.sceneID { scenePayload["sceneId"] = .number(Double(sceneID)) }
            else { scenePayload["sceneId"] = .null }
            payload["scene"] = .object(scenePayload)
        case .radio(let id, let radio):
            payload["kind"] = .string("radio")
            payload["radio"] = [
                "id": .string(id),
                "flowType": .number(Double(radio.flowType)),
                "triggerInfo": .string(radio.triggerInfo),
            ]
        }
        let value = try await call("coda.home@1", "getSceneFeed", [.object(payload)])
        let songs = PluginModels.songs(value["songs"] ?? value, provider: provider)
        var next = state
        if let updated = value["state"]?.object {
            if let count = updated["requestCount"]?.int { next.requestCount = count }
            else { next.requestCount += 1 }
            if let cursor = updated["cursor"]?.string { next.cursor = cursor }
            if let hasMore = updated["hasMore"]?.bool { next.hasMore = hasMore }
        } else {
            next.requestCount += 1
            if let cursor = value["cursor"]?.string { next.cursor = cursor }
            if let hasMore = value["hasMore"]?.bool { next.hasMore = hasMore }
        }
        return QishuiFeedPage(songs: songs, state: next)
    }

    // MARK: Mutations

    func like(id: Int, liked: Bool) async throws {
        let song = try PlatformMusicAPI.shared.song(id)
        _ = try await call("mutations@1", "likeSong", [PluginModels.json(song), .bool(liked)])
    }

    func createPlaylist(name: String, isPrivate: Bool) async throws -> Int {
        let value = try await call("mutations@1", "createPlaylist", [.string(name), .bool(isPrivate)])
        guard let playlist = PluginModels.playlist(value, provider: provider)
                ?? value["playlist"].flatMap({ PluginModels.playlist($0, provider: provider) }) else {
            throw MusicProviderError.missingTrack
        }
        let summary = try PlatformMusicAPI.shared.playlist(playlist, owned: true)
        GoCoMusicKitHooks.accountBridge?.insertCreatedPlaylist(summary)
        return summary.id
    }

    func deletePlaylist(id: Int) async throws {
        let item = try PlatformMusicAPI.shared.catalogPlaylist(id)
        _ = try await call("mutations@1", "deletePlaylist", [PluginModels.json(item)])
        GoCoMusicKitHooks.accountBridge?.removeCreatedPlaylist(id: id)
    }

    func renamePlaylist(id: Int, name: String) async throws -> String {
        let item = try PlatformMusicAPI.shared.catalogPlaylist(id)
        let value = try await call("mutations@1", "renamePlaylist", [PluginModels.json(item), .string(name)])
        let verified = value["name"]?.string ?? value.string ?? name
        GoCoMusicKitHooks.accountBridge?.renameCreatedPlaylist(id: id, name: verified)
        return verified
    }

    func updatePlaylistTracks(id: Int, trackIDs: [Int], adding: Bool) async throws {
        let item = try PlatformMusicAPI.shared.catalogPlaylist(id)
        let songs = try trackIDs.map { try PlatformMusicAPI.shared.song($0) }
        _ = try await call("mutations@1", "updatePlaylistTracks", [PluginModels.json(item), .array(songs.map(PluginModels.json)), .bool(adding)])
        GoCoMusicKitHooks.accountBridge?.invalidateLibrary()
    }

    func subscribePlaylist(id: Int, subscribe: Bool) async throws {
        let item = try PlatformMusicAPI.shared.catalogPlaylist(id)
        _ = try await call("mutations@1", "subscribePlaylist", [PluginModels.json(item), .bool(subscribe)])
    }

    func subscribeAlbum(id: Int, subscribe: Bool) async throws {
        let item = try PlatformMusicAPI.shared.catalogAlbum(id)
        _ = try await call("mutations@1", "subscribeAlbum", [PluginModels.json(item), .bool(subscribe)])
    }

    func followArtist(id: Int, follow: Bool) async throws {
        let item = try PlatformMusicAPI.shared.catalogArtist(id)
        _ = try await call("mutations@1", "followArtist", [PluginModels.json(item), .bool(follow)])
    }

    // MARK: Comments

    public var supportsPostingComments: Bool { has("coda.comments@1", "postComment") }
    public var supportsLikingComments: Bool { has("coda.comments@1", "likeComment") }
    public var supportsDeletingComments: Bool { has("coda.comments@1", "deleteComment") }

    func comments(id: Int, sort: SongCommentSort, offset: Int, limit: Int, before: Double = 0) async throws -> SongCommentsPage {
        let song = try PlatformMusicAPI.shared.song(id)
        if registration.value("coda.comments@1", "needsLogin")?.bool == true && !hasSession {
            throw NeteaseAPIError.needLogin
        }
        let value = try await call("coda.comments@1", "getComments", [
            PluginModels.json(song), .string(sort.rawValue), .number(Double(offset)), .number(Double(limit)), .number(before)
        ])
        let rows: [JSONValue]
        if sort == .hot {
            rows = value["hotComments"]?.array ?? value["comments"]?.array ?? PluginModels.items(value)
        } else {
            rows = value["comments"]?.array ?? PluginModels.items(value)
        }
        let comments: [[String: Any]] = rows.map { row in
            let rawID = row["id"]?.string ?? row["id"]?.int.map(String.init)
            let commentID = row["id"]?.int ?? PlatformMusicAPI.identifier(provider: provider, kind: "comment",
                value: rawID ?? UUID().uuidString)
            if let rawID {
                if commentIDs.count >= Self.maxCachedCommentIDs { commentIDs.removeAll(keepingCapacity: true) }
                commentIDs[commentID] = rawID
            }
            var object: [String: Any] = [
                "commentId": commentID,
                "content": row["content"]?.string ?? "",
                "time": row["time"]?.double ?? 0,
                "likedCount": row["likedCount"]?.int ?? 0,
                "liked": row["liked"]?.bool ?? false,
            ]
            if let reply = row["replyTo"]?.object {
                object["beReplied"] = [["content": reply["content"]?.string ?? "",
                                        "user": ["userId": 0, "nickname": reply["nickname"]?.string ?? ""]]]
            }
            if let user = row["user"] {
                let rawUserID = user["id"]?.string ?? user["id"]?.int.map(String.init)
                let userID = rawUserID.map { PlatformMusicAPI.identifier(provider: provider, kind: "account", value: $0) } ?? 0
                object["user"] = [
                    "userId": userID,
                    "nickname": user["nickname"]?.string ?? "",
                    "avatarUrl": user["avatarUrl"]?.string ?? "",
                ]
            }
            return object
        }
        var object: [String: Any] = [
            "comments": sort == .latest ? comments : [],
            "hotComments": sort == .hot ? comments : [],
            "hasMore": value["hasMore"]?.bool ?? false,
        ]
        if let total = value["total"]?.int { object["total"] = total }
        return try PlatformMusicAPI.decode(SongCommentsPage.self, object)
    }

    func postComment(trackID: Int, content: String, replyTo: Int?) async throws {
        let song = try PlatformMusicAPI.shared.song(trackID)
        let replyID = replyTo.map { commentIDs[$0] ?? String($0) }
        _ = try await call("coda.comments@1", "postComment", [
            PluginModels.json(song), .string(content), replyID.map(JSONValue.string) ?? .null,
        ])
    }

    func likeComment(trackID: Int, commentID: Int, liked: Bool) async throws {
        let song = try PlatformMusicAPI.shared.song(trackID)
        let rawID = commentIDs[commentID] ?? String(commentID)
        _ = try await call("coda.comments@1", "likeComment", [
            PluginModels.json(song), .string(rawID), .bool(liked),
        ])
    }

    func deleteComment(trackID: Int, commentID: Int) async throws {
        let song = try PlatformMusicAPI.shared.song(trackID)
        let rawID = commentIDs[commentID] ?? String(commentID)
        _ = try await call("coda.comments@1", "deleteComment", [
            PluginModels.json(song), .string(rawID),
        ])
        commentIDs[commentID] = nil
    }

    // MARK: Helpers

    private func playableURL(_ value: JSONValue) async throws -> URL? {
        guard let remote = PluginModels.url(value["url"]) else { return nil }
        guard let revision else { throw PluginError.notRunning }
        let ticket = MusicProviderContext.shared.ticket
        let enforcesContextTicket = MusicProviderContext.scoped == nil && MusicProviderContext.shared.current == provider
        let scheme: ContentDecryption.AudioScheme
        let encryption = value["encryption"]
        if let encryption, encryption != .null {
            guard case let .string(name) = encryption["scheme"] else { throw ContentDecryption.Failure.invalidPayload("audio") }
            guard let declared = ContentDecryption.AudioScheme(rawValue: name) else { throw ContentDecryption.Failure.unsupportedScheme(name) }
            scheme = declared
        } else if QMCAudio.looksEncrypted(remote) {
            scheme = .qmc
        } else {
            return remote
        }
        let identifier = UUID()
        let work = Task<URL, Error> { [pluginID] in
            let key: String?
            switch encryption?["key"] {
            case .string(let value): key = value
            case .null, nil: key = nil
            default: throw ContentDecryption.Failure.invalidPayload(scheme.rawValue)
            }
            switch scheme {
            case .qmc:
                return try await QMCAudio.playable(remote, ekey: key, pluginID: pluginID)
            case .qishui:
                guard let key else { throw ContentDecryption.Failure.invalidPayload("qishui") }
                return try await Self.decryptQishui(remote, playAuth: key)
            }
        }
        pendingDecryptions[identifier] = work
        defer { pendingDecryptions[identifier] = nil }
        let playable = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        if enforcesContextTicket { try MusicProviderContext.shared.check(ticket) } else { try Task.checkCancellation() }
        guard self.revision == revision else { throw CancellationError() }
        return playable
    }

    private nonisolated static let qishuiMaxDownloadBytes: Int64 = 128 * 1024 * 1024
    private nonisolated static let qishuiSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        return URLSession(
            configuration: configuration,
            delegate: ExternalURLGuard.RedirectDelegate(allowedSchemes: ["https"]),
            delegateQueue: nil
        )
    }()

    private nonisolated static func decryptQishui(_ remote: URL, playAuth: String) async throws -> URL {
        guard ExternalURLGuard.isAllowed(remote, allowedSchemes: ["https"]) else {
            throw ContentDecryption.Failure.invalidPayload("qishui")
        }
        let key = try QishuiAudio.key(from: playAuth)
        let (download, response) = try await qishuiSession.download(from: remote)
        defer { try? FileManager.default.removeItem(at: download) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ProviderRequestError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? 0, "")
        }
        if http.expectedContentLength > qishuiMaxDownloadBytes {
            throw ContentDecryption.Failure.invalidPayload("qishui")
        }
        let fileSize = (try? download.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard fileSize > 0, fileSize <= qishuiMaxDownloadBytes else {
            throw ContentDecryption.Failure.invalidPayload("qishui")
        }
        try FileManager.default.createDirectory(at: QishuiAudio.directory, withIntermediateDirectories: true)
        let identifier = SHA256.hash(data: Data((remote.absoluteString + playAuth).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let source = QishuiAudio.directory.appendingPathComponent(UUID().uuidString + "-encrypted")
        let destination = QishuiAudio.directory.appendingPathComponent(identifier).appendingPathExtension("m4a")
        try FileManager.default.moveItem(at: download, to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        try QishuiAudio.decryptFile(source, to: destination, key: key)
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
        pruneQishuiCache(keeping: destination)
        return destination
    }

    nonisolated static func pruneQishuiCache(in directory: URL = QishuiAudio.directory, keeping current: URL, maxOthers: Int = 2) {
        let fm = FileManager.default
        let base = directory.standardizedFileURL
        guard let urls = try? fm.contentsOfDirectory(
            at: base,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        ) else { return }
        let currentURL = current.standardizedFileURL
        let others = urls.compactMap { url -> (URL, Date)? in
            let standardized = url.standardizedFileURL
            guard standardized != currentURL,
                  standardized.pathExtension.lowercased() == "m4a",
                  let values = try? standardized.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let date = values.contentModificationDate else { return nil }
            return (standardized, date)
        }.sorted { $0.1 > $1.1 }
        for (url, _) in others.dropFirst(max(0, maxOthers)) {
            try? fm.removeItem(at: url)
        }
    }

    private static let featureMap: [(String, String, [MusicServiceFeature])] = [
        ("search@1", "searchSongs", [.searchSongs]), ("search@1", "searchAlbums", [.searchAlbums]),
        ("search@1", "searchArtists", [.searchArtists]), ("search@1", "searchPlaylists", [.searchPlaylists]),
        ("search@1", "suggestions", [.searchSuggestions]), ("songs@1", "getSongs", [.songDetails]),
        ("playback.audio@1", "getAudioSource", [.playback]), ("playback.audio@1", "qualityOptions", [.audioQualities]),
        ("lyrics@1", "getLyrics", [.lyrics]),
        ("auth@1", "createQr", [.login]), ("auth@1", "smsLogin", [.login]), ("auth@1", "webLogin", [.login]),
        ("auth@1", "getProfile", [.profile]),
        ("library@1", "getUserPlaylists", [.userPlaylists]), ("library@1", "getLikedSongs", [.likedSongs]),
        ("library@1", "getUserAlbums", [.collectionAlbums]), ("library@1", "getFollowedArtists", [.collectionArtists]),
        ("library@1", "getRecentSongs", [.recentPlays]),
        ("catalog@1", "getPlaylistDetail", [.playlistDetail]), ("catalog@1", "getAlbumDetail", [.albumDetail]),
        ("catalog@1", "getArtistTracks", [.artistDetail]),
        ("catalog@1", "getArtistDetail", [.artistDetail]), ("catalog@1", "getArtistAlbums", [.artistAlbums]),
        ("catalog@1", "getSimilarArtists", [.similarArtists]), ("catalog@1", "getSimilarSongs", [.personalizedSuggestions]),
        ("recommendations@1", "getDailySongs", [.dailySongs]), ("recommendations@1", "getRecommendedSongs", [.recommendedSongs]),
        ("recommendations@1", "getPersonalFm", [.personalFM]), ("recommendations@1", "getRecommendedCollections", [.recommendedPlaylists]),
        ("recommendations@1", "dislikeSong", [.recommendationFeedback, .fmFeedback]),
        ("recommendations@1", "getIntelligenceList", [.intelligenceList]),
        ("mutations@1", "likeSong", [.favoriteChanges]), ("mutations@1", "createPlaylist", [.playlistCreation]),
        ("mutations@1", "deletePlaylist", [.playlistDeletion]), ("mutations@1", "updatePlaylistTracks", [.playlistTrackAddition, .playlistChanges]),
        ("mutations@1", "renamePlaylist", [.playlistChanges]), ("mutations@1", "subscribePlaylist", [.playlistSubscriptions]),
        ("mutations@1", "subscribeAlbum", [.collectionAlbums]), ("mutations@1", "followArtist", [.collectionArtists]),
        ("coda.home@1", "getHomeSongs", [.regionalSongs]),
        ("coda.charts@1", "getToplists", [.toplists, .toplistSongs]),
        ("coda.comments@1", "getComments", [.comments]),
        ("coda.comments@1", "postComment", [.commentChanges]),
        ("coda.comments@1", "likeComment", [.commentChanges]),
        ("coda.comments@1", "deleteComment", [.commentChanges]),
        ("coda.stats@1", "getProfileStatistics", [.profileStatistics]),
        ("coda.stats@1", "getPlayRanking", [.playRanking]),
        ("reports@1", "reportPlayback", [.playbackReporting]),
        ("reports@1", "recentPlay", [.playbackReporting]),
        ("coda.cloud@1", "uploadCloudFile", [.cloudChanges]),
        ("coda.cloud@1", "deleteCloudTrack", [.cloudChanges]),
        ("coda.browse@1", "getNewAlbums", [.newAlbums]), ("coda.browse@1", "getTopArtists", [.topArtists]),
        ("coda.browse@1", "getHighQualityPlaylists", [.highQualityPlaylists]),
        ("coda.browse@1", "getRadarPlaylists", [.radarPlaylists]),
        ("coda.cloud@1", "getCloudTracks", [.cloud]),
    ]

    private static func features(of registration: PluginSourceRegistration) -> Set<MusicServiceFeature> {
        var result = Set<MusicServiceFeature>()
        for (capability, member, features) in featureMap where registration.has(capability, member) {
            result.formUnion(features)
        }
        if registration.has("coda.stats@1", "getListeningRank"), !rankingPeriods(of: registration).isEmpty {
            result.insert(.playRanking)
        }
        if registration.value("playback.audio@1", "qualities")?.array?.isEmpty == false { result.insert(.audioQualities) }
        return result
    }

    private static func homeBlocks(of registration: PluginSourceRegistration) -> [PluginHomeBlock] {
        var seen = Set<String>()
        return (registration.value("coda.home@1", "blocks")?.array ?? []).compactMap { block in
            guard let slot = block["slot"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !slot.isEmpty, seen.insert(slot).inserted else { return nil }
            let defaultTitle = HomeDiscoverySlot(rawValue: slot)?.title ?? slot
            let title = block["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = (title?.isEmpty == false ? title : nil) ?? defaultTitle
            let showsSongRows = block["layout"]?.string.map { $0 == "songs" }
                ?? HomeDiscoverySlot(rawValue: slot)?.showsSongRows ?? false
            return PluginHomeBlock(
                slot: slot,
                title: resolvedTitle,
                showsSongRows: showsSongRows,
                requiresLogin: block["requiresLogin"]?.bool ?? false,
                isOptional: block["optional"]?.bool ?? false
            )
        }
    }

    private static func homeModules(of registration: PluginSourceRegistration) -> [HomeModule] {
        let home = registration.capabilities["coda.home@1"]
        func module(named name: String) -> HomeModule {
            switch name {
            case "similar": .similar
            case "scenes": .scenes
            case "albums": .albums
            case "artists": .artists
            default: .discovery(HomeDiscoverySlot.slot(named: name))
            }
        }
        if let names = home?.values["modules"]?.array {
            return names.compactMap(\.string).map(module(named:))
        }
        var result: [HomeModule] = []
        func appendUnique(_ item: HomeModule) {
            if !result.contains(item) { result.append(item) }
        }
        if registration.has("catalog@1", "getSimilarSongs") {
            appendUnique(.similar)
        }
        let blocks = homeBlocks(of: registration)
        if !blocks.isEmpty {
            for block in blocks { appendUnique(module(named: block.slot)) }
        } else if registration.has("coda.home@1", "getHomeSongs") {
            appendUnique(.discovery(.trending))
            appendUnique(.discovery(.regional))
        }
        if registration.has("coda.home@1", "getListeningScenes") {
            appendUnique(.scenes)
        }
        if registration.has("coda.browse@1", "getNewAlbums") {
            appendUnique(.albums)
        }
        if registration.has("coda.browse@1", "getTopArtists") {
            appendUnique(.artists)
        }
        return result
    }
}
#endif
