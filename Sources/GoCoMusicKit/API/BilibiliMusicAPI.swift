import CryptoKit
import Foundation

public struct BilibiliTrackReference: Codable, Hashable, Sendable {
    public let bvid: String
    public var aid: Int64? = nil
    public var cid: Int64? = nil
    public var page: Int = 1
    public var authorMid: String? = nil

    public var stableID: String {
        page > 1 ? "\(bvid):p\(page)" : bvid
    }

    public init(bvid: String, aid: Int64? = nil, cid: Int64? = nil, page: Int = 1, authorMid: String? = nil) {
        self.bvid = bvid
        self.aid = aid
        self.cid = cid
        self.page = max(1, page)
        self.authorMid = authorMid
    }
}

public struct BilibiliPlaylistReference: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case favFolder
        case season
    }

    public let mediaID: String
    public let kind: Kind
    public var mid: String? = nil

    public var stableID: String {
        "\(kind.rawValue):\(mediaID)"
    }

    public init(mediaID: String, kind: Kind = .favFolder, mid: String? = nil) {
        self.mediaID = mediaID
        self.kind = kind
        self.mid = mid
    }
}

public enum BilibiliError: LocalizedError, Equatable {
    case authRequired
    case rateLimited
    case notPlayable
    case business(Int, String?)
    case invalidResponse
    case qrExpired

    public var errorDescription: String? {
        switch self {
        case .authRequired:
            return "哔哩哔哩登录已失效，请使用哔哩哔哩 App 重新扫码"
        case .rateLimited:
            return "哔哩哔哩请求过于频繁或触发风控，请稍后再试"
        case .notPlayable:
            return "哔哩哔哩无此内容的可播放音频流"
        case .business(let code, let message):
            if let message, !message.isEmpty { return "哔哩哔哩请求出错（\(code)：\(message)）" }
            return "哔哩哔哩拒绝了请求（\(code)），请稍后重试"
        case .invalidResponse:
            return "哔哩哔哩返回了无法识别的数据，请稍后重试"
        case .qrExpired:
            return "二维码已过期，请刷新"
        }
    }
}

/// WBI signing for Bilibili web APIs (`/x/web-interface/wbi/...`, `/x/player/wbi/...`, etc.).
public enum BilibiliWBI {
    private static let mixinKeyEncTab: [Int] = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
        37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
        22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
    ]

    private static let filteredCharacters = CharacterSet(charactersIn: "!'()*")

    private static let allowedQueryCharacters: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-_.~")
        return set
    }()

    public static func extractKey(from urlString: String) -> String {
        let last = urlString.split(separator: "/").last.map(String.init) ?? urlString
        if let dot = last.firstIndex(of: ".") {
            return String(last[..<dot])
        }
        return last
    }

    public static func mixinKey(imgURL: String, subURL: String) -> String? {
        let raw = Array(extractKey(from: imgURL) + extractKey(from: subURL))
        guard !raw.isEmpty else { return nil }
        var mixed = ""
        mixed.reserveCapacity(32)
        for index in mixinKeyEncTab where index < raw.count {
            mixed.append(raw[index])
            if mixed.count == 32 { break }
        }
        return mixed.count == 32 ? mixed : nil
    }

    public static func percentEncode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: allowedQueryCharacters) ?? text
    }

    public static func sign(params: [String: String], mixinKey: String, timestamp: Int) -> [(String, String)] {
        var all = params
        all["wts"] = String(timestamp)
        let sorted = all.keys.sorted().map { key -> (String, String) in
            let cleaned = String((all[key] ?? "").unicodeScalars.filter { !filteredCharacters.contains($0) })
            return (key, cleaned)
        }
        let query = sorted.map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }.joined(separator: "&")
        let digest = Insecure.MD5.hash(data: Data((query + mixinKey).utf8))
        let wRid = digest.map { String(format: "%02x", $0) }.joined()
        return sorted + [("w_rid", wRid)]
    }
}

@MainActor
public final class BilibiliMusicAPI {
    public static let shared = BilibiliMusicAPI(persistsSession: true)

    public static let apiOrigin = "https://api.bilibili.com"
    public static let passportOrigin = "https://passport.bilibili.com"
    public static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private static let credentialKey = "bilibili.session.v1"
    private static let qrLifetime: TimeInterval = 180
    private static let wbiCacheTTL: TimeInterval = 30 * 60

    public struct PlaybackResource: Sendable {
        public let url: String
        public let bitrate: Int
        public let format: String
        public let quality: AudioQuality
        public let durationMS: Int
    }

    public struct AudioStream: Hashable, Sendable {
        public let id: Int
        public let urls: [URL]
        public let bitrate: Int
        public let mimeType: String
        public let quality: AudioQuality
        public let format: String

        public init(id: Int, urls: [URL], bitrate: Int, mimeType: String = "audio/mp4", quality: AudioQuality, format: String) {
            self.id = id
            self.urls = urls
            self.bitrate = bitrate
            self.mimeType = mimeType
            self.quality = quality
            self.format = format
        }
    }

    public struct VideoStream: Hashable, Sendable {
        public let id: Int
        public let codec: String
        public let width: Int
        public let height: Int
        public let bandwidth: Int
        public let urls: [URL]

        public init(id: Int, codec: String, width: Int, height: Int, bandwidth: Int, urls: [URL]) {
            self.id = id
            self.codec = codec
            self.width = width
            self.height = height
            self.bandwidth = bandwidth
            self.urls = urls
        }
    }

    /// Video streams plus session headers for AVPlayer. `audioURLs` is empty
    /// for a muxed MP4 (`durl`) response.
    public struct VideoPlayback: Sendable {
        public let videoURLs: [URL]
        public let audioURLs: [URL]
        public let headers: [String: String]
        public let durationMS: Int
        public let qualityTitle: String
        public let isMuxed: Bool
        /// Resolved video page id, needed for the danmaku feed.
        public let cid: Int64?

        public init(videoURLs: [URL], audioURLs: [URL], headers: [String: String], durationMS: Int, qualityTitle: String, isMuxed: Bool, cid: Int64? = nil) {
            self.videoURLs = videoURLs
            self.audioURLs = audioURLs
            self.headers = headers
            self.durationMS = durationMS
            self.qualityTitle = qualityTitle
            self.isMuxed = isMuxed
            self.cid = cid
        }
    }

    public enum QRStatus: Equatable {
        case waiting
        case scanned
        case expired
        case confirmed([String: String])
    }

    private let session: URLSession
    private let persistsSession: Bool
    private let now: () -> Date

    public private(set) var credentials: [String: String] = [:]
    public private(set) var revision = UUID()

    private var pendingQRCodes: [String: (expiresAt: Date, revision: UUID)] = [:]
    private var guestCookies: [String: String] = [:]
    private var cachedMixinKey: (key: String, fetchedAt: Date)?

    public var userID: String { credentials["userid"] ?? "" }
    public var nickname: String { credentials["nickname"] ?? "" }
    public var avatarURL: String? { credentials["avatar"].flatMap { $0.isEmpty ? nil : $0 } }
    public var isLoggedIn: Bool { Self.validSession(credentials) }

    public init(
        configuration: URLSessionConfiguration = GoCoURLSession.makeEphemeralConfiguration(requestTimeout: 15, resourceTimeout: 30),
        persistsSession: Bool = false,
        now: @escaping () -> Date = Date.init
    ) {
        configuration.timeoutIntervalForRequest = 15
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        GoCoURLSession.applyWatchConnectivityPolicy(to: configuration, resourceTimeout: 30)
        self.session = URLSession(configuration: configuration)
        self.persistsSession = persistsSession
        self.now = now
        if persistsSession,
           let saved = ProviderCredentialDefaults.shared.dictionary(forKey: Self.credentialKey) as? [String: String],
           Self.validSession(saved) {
            credentials = saved
        }
    }

    // MARK: - Session & Credentials

    public nonisolated static func validUserID(_ value: String) -> Bool {
        (1...20).contains(value.count) && value.allSatisfy(\.isASCII) && value.allSatisfy(\.isNumber) && value.first != "0"
    }

    public nonisolated static func validSession(_ value: [String: String]) -> Bool {
        guard validUserID(value["userid"] ?? ""),
              let sessdata = value["SESSDATA"], !sessdata.isEmpty, sessdata.utf8.count <= 4096 else {
            return false
        }
        return !sessdata.contains { $0.isWhitespace || $0.asciiValue.map { $0 < 32 || $0 == 127 } == true }
    }

    public func restore(_ value: [String: String]) throws {
        guard Self.validSession(value) else { throw BilibiliError.authRequired }
        if persistsSession, !ProviderCredentialDefaults.shared.set(value, forKey: Self.credentialKey) {
            throw MusicProviderError.storage(ProviderCredentialDefaults.shared.lastError ?? -1)
        }
        credentials = value
        revision = UUID()
        cachedMixinKey = nil
    }

    public func logout() throws {
        if persistsSession {
            ProviderCredentialDefaults.shared.removeObject(forKey: Self.credentialKey)
        }
        credentials = [:]
        pendingQRCodes = [:]
        revision = UUID()
        cachedMixinKey = nil
    }

    private func cookieHeader(using overrideCredentials: [String: String]? = nil, includeGuest: Bool = true) async -> String {
        if includeGuest && guestCookies["buvid3"] == nil {
            await ensureGuestCookies()
        }
        var pairs: [String: String] = includeGuest ? guestCookies : [:]
        let active = overrideCredentials ?? credentials
        for key in ["SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "sid", "buvid3", "buvid4"] {
            if let value = active[key], !value.isEmpty {
                pairs[key] = value
            }
        }
        return pairs.keys.sorted().compactMap { key in
            pairs[key].map { "\(key)=\($0)" }
        }.joined(separator: "; ")
    }

    // MARK: - QR Login

    public func qrCode() async throws -> (key: String, scanURL: URL) {
        let data = try await rawGET("\(Self.passportOrigin)/x/passport-login/web/qrcode/generate")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Self.int(root["code"]) == 0,
              let payload = root["data"] as? [String: Any],
              let urlText = payload["url"] as? String,
              let scanURL = URL(string: urlText),
              let key = payload["qrcode_key"] as? String, !key.isEmpty else {
            throw BilibiliError.invalidResponse
        }
        pendingQRCodes[key] = (now().addingTimeInterval(Self.qrLifetime), revision)
        return (key, scanURL)
    }

    public func pollQRCode(_ key: String) async throws -> QRStatus {
        guard let pending = pendingQRCodes[key], pending.revision == revision else {
            throw BilibiliError.invalidResponse
        }
        if now() >= pending.expiresAt {
            pendingQRCodes.removeValue(forKey: key)
            return .expired
        }
        var components = URLComponents(string: "\(Self.passportOrigin)/x/passport-login/web/qrcode/poll")!
        components.queryItems = [URLQueryItem(name: "qrcode_key", value: key)]
        var request = URLRequest(url: components.url!)
        request.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Self.int(root["code"]) == 0,
              let payload = root["data"] as? [String: Any],
              let statusCode = Self.int(payload["code"]) else {
            throw BilibiliError.invalidResponse
        }

        switch statusCode {
        case 86101:
            return .waiting
        case 86090:
            return .scanned
        case 86038:
            pendingQRCodes.removeValue(forKey: key)
            return .expired
        case 0:
            pendingQRCodes.removeValue(forKey: key)
            var extracted = Self.extractCookies(from: http, callbackURL: payload["url"] as? String)
            if !extracted.isEmpty, let profile = try? await fetchNavProfile(credentials: extracted) {
                extracted["userid"] = profile.userID
                extracted["nickname"] = profile.nickname
                if let avatar = profile.avatar { extracted["avatar"] = avatar }
            }
            if extracted["userid"] == nil, let dede = extracted["DedeUserID"], Self.validUserID(dede) {
                extracted["userid"] = dede
            }
            if extracted["nickname"] == nil {
                extracted["nickname"] = "哔哩哔哩用户"
            }
            guard Self.validSession(extracted) else { throw BilibiliError.invalidResponse }
            return .confirmed(extracted)
        default:
            throw BilibiliError.business(statusCode, payload["message"] as? String)
        }
    }

    public func validity(credentials: [String: String]) async throws -> MusicAccountValidity {
        guard Self.validSession(credentials) else { return .invalid }
        do {
            let nav = try await fetchNavRaw(credentials: credentials)
            guard let data = nav["data"] as? [String: Any] else { return .unknown }
            if data["isLogin"] as? Bool == true {
                if let mid = Self.idString(data["mid"]), let expected = credentials["userid"], !expected.isEmpty {
                    return mid == expected ? .valid : .invalid
                }
                return .valid
            }
            return .invalid
        } catch BilibiliError.authRequired {
            return .invalid
        } catch {
            return .unknown
        }
    }

    public func membership(credentials: [String: String]) async throws -> MusicMembership {
        guard Self.validSession(credentials) else { return .none }
        let nav = try await fetchNavRaw(credentials: credentials)
        guard let data = nav["data"] as? [String: Any], data["isLogin"] as? Bool == true else {
            return .none
        }
        let vipStatus = Self.int(data["vipStatus"]) ?? 0
        let vipType = Self.int(data["vipType"]) ?? 0
        return (vipStatus == 1 && vipType >= 1) ? .bilibiliBigVIP : .none
    }

    // MARK: - Search

    public func searchSongs(keyword: String, limit: Int = 30, offset: Int = 0) async throws -> (songs: [ProviderSong], total: Int?) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], 0) }

        let size = min(max(limit, 1), 50)
        let page = max(0, offset) / size + 1
        let skip = max(0, offset) % size

        let params: [String: String] = [
            "search_type": "video",
            "keyword": trimmed,
            "page": String(page),
            "page_size": String(size),
        ]

        let root: [String: Any]
        do {
            root = try await wbiGET("/x/web-interface/wbi/search/type", params: params)
        } catch BilibiliError.rateLimited {
            // Refresh guest fingerprint and WBI keys once, then fall back to legacy search endpoint if needed.
            await ensureGuestCookies(force: true)
            cachedMixinKey = nil
            do {
                root = try await wbiGET("/x/web-interface/wbi/search/type", params: params)
            } catch {
                root = try await plainGET("/x/web-interface/search/type", params: params)
            }
        }

        let parsed = Self.parseSearchVideos(root)
        let slice = Array(parsed.songs.dropFirst(skip).prefix(size))
        return (slice, parsed.total)
    }

    public func searchArtists(keyword: String, limit: Int = 20, offset: Int = 0) async throws -> (artists: [ProviderArtist], total: Int?) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], 0) }

        let size = min(max(limit, 1), 50)
        let page = max(0, offset) / size + 1
        let params: [String: String] = [
            "search_type": "bili_user",
            "keyword": trimmed,
            "page": String(page),
            "page_size": String(size),
        ]
        let root = try await wbiGET("/x/web-interface/wbi/search/type", params: params)
        return Self.parseSearchUsers(root)
    }

    // MARK: - Playback & Qualities

    public func qualityOptions(_ reference: BilibiliTrackReference) async throws -> [AudioQualityOption] {
        let detail = try await resolveTrackMetadata(reference)
        let streams = try await playStreams(reference: detail.reference)
        var seen = Set<AudioQuality>()
        var options: [AudioQualityOption] = []
        for stream in streams where seen.insert(stream.quality).inserted {
            let title = AudioQualityOption.unifiedTitle(
                quality: stream.quality,
                bitrate: stream.bitrate > 0 ? Double(stream.bitrate) : nil
            )
            options.append(AudioQualityOption(quality: stream.quality, title: title))
        }
        return options.sorted {
            (AudioQuality.allCases.firstIndex(of: $0.quality) ?? 0) < (AudioQuality.allCases.firstIndex(of: $1.quality) ?? 0)
        }
    }

    public func playback(_ reference: BilibiliTrackReference, quality: AudioQuality? = nil) async throws -> PlaybackResource {
        let detail = try await resolveTrackMetadata(reference)
        let streams = try await playStreams(reference: detail.reference)
        guard let selected = Self.selectStream(from: streams, quality: quality ?? .standard) else {
            throw BilibiliError.notPlayable
        }
        let hasCookieCapableURL = selected.urls.contains { BilibiliAudio.allowsCookies(for: $0) }
        let cookie = hasCookieCapableURL ? await cookieHeader(using: [:], includeGuest: true) : ""
        let cacheKey = "\(detail.reference.stableID):\(selected.id):\(selected.urls.first?.path ?? "")"
        let localURL = try await BilibiliAudio.downloadToCache(
            urls: selected.urls,
            cacheKey: cacheKey,
            ext: selected.format,
            userAgent: Self.desktopUserAgent,
            cookieHeader: cookie.isEmpty ? nil : cookie
        )
        return PlaybackResource(
            url: localURL.absoluteString,
            bitrate: selected.bitrate,
            format: selected.format,
            quality: selected.quality,
            durationMS: detail.durationMS
        )
    }

    private func resolveTrackMetadata(_ reference: BilibiliTrackReference) async throws -> (reference: BilibiliTrackReference, durationMS: Int) {
        if let cid = reference.cid, cid > 0 {
            return (reference, 0)
        }
        let root = try await plainGET("/x/web-interface/view", params: ["bvid": reference.bvid])
        guard let data = root["data"] as? [String: Any] else { throw BilibiliError.invalidResponse }
        var resolved = reference
        if let aid = Self.int64(data["aid"]) { resolved.aid = aid }
        if let pages = data["pages"] as? [[String: Any]], !pages.isEmpty {
            let targetIndex = max(0, reference.page - 1)
            let pageObject = pages.indices.contains(targetIndex) ? pages[targetIndex] : pages[0]
            if let cid = Self.int64(pageObject["cid"]) { resolved.cid = cid }
            let durationSec = Self.int(pageObject["duration"]) ?? Self.int(data["duration"]) ?? 0
            return (resolved, SafeNumericConversion.milliseconds(fromSeconds: Double(durationSec)))
        }
        if let cid = Self.int64(data["cid"]) { resolved.cid = cid }
        let durationSec = Self.int(data["duration"]) ?? 0
        return (resolved, SafeNumericConversion.milliseconds(fromSeconds: Double(durationSec)))
    }

    private func playStreams(reference: BilibiliTrackReference) async throws -> [AudioStream] {
        let root = try await playurlRoot(reference)
        let streams = Self.parseAudioStreams(root)
        guard !streams.isEmpty else { throw BilibiliError.notPlayable }
        return streams
    }

    private func playurlRoot(
        _ reference: BilibiliTrackReference,
        fnval: String = "4048",
        qn: String? = nil
    ) async throws -> [String: Any] {
        guard let cid = reference.cid, cid > 0 else { throw BilibiliError.notPlayable }
        var params: [String: String] = [
            "bvid": reference.bvid,
            "cid": String(cid),
            "fnval": fnval,
            "fnver": "0",
            "fourk": "1",
        ]
        if let qn { params["qn"] = qn }
        if let aid = reference.aid, aid > 0 {
            params["avid"] = String(aid)
        }
        do {
            return try await wbiGET("/x/player/wbi/playurl", params: params)
        } catch {
            return try await plainGET("/x/player/playurl", params: params)
        }
    }

    /// Headers the Bilibili CDN needs on media requests. AVPlayer can attach
    /// them through the video resource loader; the audio path only downloads
    /// to its own cache and does not use this.
    public func streamRequestHeaders() async -> [String: String] {
        var headers = [
            "User-Agent": Self.desktopUserAgent,
            "Referer": "https://www.bilibili.com/",
            "Origin": "https://www.bilibili.com",
        ]
        let cookie = await cookieHeader()
        if !cookie.isEmpty { headers["Cookie"] = cookie }
        return headers
    }

    /// Resolve the video counterpart of a track: a DASH video stream paired
    /// with its AAC audio, or a muxed MP4 when DASH video is unavailable.
    public func videoPlayback(_ reference: BilibiliTrackReference) async throws -> VideoPlayback {
        let detail = try await resolveTrackMetadata(reference)
        let resolved = detail.reference

        let dashRoot = try await playurlRoot(resolved)
        let videos = Self.parseVideoStreams(dashRoot)
        if !videos.isEmpty, let video = Self.selectVideoStream(from: videos) {
            let audios = Self.parseAudioStreams(dashRoot)
            let audio = Self.selectAudioForVideo(from: audios)
            let headers = await streamRequestHeaders()
            let dashDurationMS = Self.int(((dashRoot["data"] as? [String: Any])?["dash"] as? [String: Any])?["duration"]) ?? 0
            return VideoPlayback(
                videoURLs: video.urls,
                audioURLs: audio?.urls ?? [],
                headers: headers,
                durationMS: detail.durationMS > 0 ? detail.durationMS : SafeNumericConversion.milliseconds(fromSeconds: Double(dashDurationMS)),
                qualityTitle: Self.videoQualityTitle(id: video.id),
                isMuxed: false,
                cid: detail.reference.cid
            )
        }

        // No DASH video: ask for a muxed MP4 instead of failing outright.
        let muxedRoot = try await playurlRoot(resolved, fnval: "1", qn: "80")
        let muxed = Self.parseMuxedVideoStreams(muxedRoot)
        guard !muxed.isEmpty else { throw BilibiliError.notPlayable }
        let headers = await streamRequestHeaders()
        let muxedDurationMS = Self.int((muxedRoot["data"] as? [String: Any])?["timelength"]) ?? 0
        return VideoPlayback(
            videoURLs: muxed,
            audioURLs: [],
            headers: headers,
            durationMS: detail.durationMS > 0 ? detail.durationMS : muxedDurationMS,
            qualityTitle: "MP4",
            isMuxed: true,
            cid: detail.reference.cid
        )
    }

    /// Muxed MP4 only. watchOS has no `AVAssetResourceLoader` and no
    /// `AVMutableComposition` combination that can attach the CDN headers, so
    /// the watch asks for the single-file `durl` stream instead of DASH.
    public func muxedVideoPlayback(_ reference: BilibiliTrackReference) async throws -> VideoPlayback {
        let detail = try await resolveTrackMetadata(reference)
        let root = try await playurlRoot(detail.reference, fnval: "1", qn: "80")
        let muxed = Self.parseMuxedVideoStreams(root)
        guard !muxed.isEmpty else { throw BilibiliError.notPlayable }
        let headers = await streamRequestHeaders()
        let muxedDurationMS = Self.int((root["data"] as? [String: Any])?["timelength"]) ?? 0
        return VideoPlayback(
            videoURLs: muxed,
            audioURLs: [],
            headers: headers,
            durationMS: detail.durationMS > 0 ? detail.durationMS : muxedDurationMS,
            qualityTitle: "MP4",
            isMuxed: true,
            cid: detail.reference.cid
        )
    }

    // MARK: - User Library & UP主 Catalog

    public func userPlaylists() async throws -> [ProviderPlaylist] {
        guard isLoggedIn, !userID.isEmpty else { throw BilibiliError.authRequired }
        var result: [ProviderPlaylist] = []
        var seen = Set<String>()

        if let createdRoot = try? await plainGET("/x/v3/fav/folder/created/list-all", params: ["up_mid": userID]),
           let data = createdRoot["data"] as? [String: Any],
           let list = data["list"] as? [[String: Any]] {
            for row in list {
                guard let playlist = Self.parseFavFolder(row, ownerID: userID, subscribed: false),
                      let key = playlist.bilibili?.stableID, seen.insert(key).inserted else {
                    continue
                }
                result.append(playlist)
            }
        }

        if let collectedRoot = try? await plainGET("/x/v3/fav/folder/collected/list", params: ["up_mid": userID, "pn": "1", "ps": "20"]),
           let data = collectedRoot["data"] as? [String: Any],
           let list = data["list"] as? [[String: Any]] {
            for row in list {
                guard let playlist = Self.parseFavFolder(row, ownerID: nil, subscribed: true),
                      let key = playlist.bilibili?.stableID, seen.insert(key).inserted else {
                    continue
                }
                result.append(playlist)
            }
        }
        return result
    }

    public func playlistDetail(_ reference: BilibiliPlaylistReference) async throws -> (playlist: ProviderPlaylist?, songs: [ProviderSong]) {
        var page = 1
        var hasMore = true
        var songs: [ProviderSong] = []
        var metadata: ProviderPlaylist?

        while hasMore && page <= 10 {
            let root = try await plainGET("/x/v3/fav/resource/list", params: [
                "media_id": reference.mediaID,
                "pn": String(page),
                "ps": "20",
                "platform": "web",
            ])
            guard let data = root["data"] as? [String: Any] else { break }
            if metadata == nil, let info = data["info"] as? [String: Any] {
                metadata = Self.parseFavFolder(info, ownerID: Self.idString((info["upper"] as? [String: Any])?["mid"]), subscribed: nil)
            }
            let medias = data["medias"] as? [[String: Any]] ?? []
            for row in medias {
                if let song = Self.parseFavMedia(row) {
                    songs.append(song)
                }
            }
            hasMore = (data["has_more"] as? Bool ?? false) && !medias.isEmpty
            page += 1
        }
        return (metadata, songs)
    }

    public func artistDetail(mid: String) async throws -> (artist: ProviderArtist?, songs: [ProviderSong]) {
        let params: [String: String] = [
            "mid": mid,
            "pn": "1",
            "ps": "30",
            "order": "click",
        ]
        let root = try await wbiGET("/x/space/wbi/arc/search", params: params)
        guard let data = root["data"] as? [String: Any],
              let list = data["list"] as? [String: Any],
              let vlist = list["vlist"] as? [[String: Any]] else {
            return (nil, [])
        }
        let songs = vlist.compactMap { Self.parseArchiveVideo($0, fallbackMid: mid) }
        let firstAuthor = songs.first?.artists ?? ""
        let artist = firstAuthor.isEmpty ? nil : ProviderArtist(id: mid, name: firstAuthor, coverURL: nil, source: .bilibili)
        return (artist, songs)
    }

    // MARK: - Networking & WBI Key Management

    private func ensureGuestCookies(force: Bool = false) async {
        if !force && guestCookies["buvid3"] != nil { return }
        if let data = try? await rawGET("\(Self.apiOrigin)/x/frontend/finger/spi"),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let payload = root["data"] as? [String: Any] {
            if let b3 = payload["b_3"] as? String, !b3.isEmpty { guestCookies["buvid3"] = b3 }
            if let b4 = payload["b_4"] as? String, !b4.isEmpty { guestCookies["buvid4"] = b4 }
        }
        if guestCookies["buvid3"] == nil {
            guestCookies["buvid3"] = "\(UUID().uuidString.uppercased())infoc"
        }
    }

    private func mixinKey(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh,
           let cached = cachedMixinKey,
           now().timeIntervalSince(cached.fetchedAt) < Self.wbiCacheTTL {
            return cached.key
        }
        let nav = try await fetchNavRaw(credentials: credentials.isEmpty ? nil : credentials)
        guard let data = nav["data"] as? [String: Any],
              let wbiImg = data["wbi_img"] as? [String: Any],
              let imgURL = wbiImg["img_url"] as? String,
              let subURL = wbiImg["sub_url"] as? String,
              let key = BilibiliWBI.mixinKey(imgURL: imgURL, subURL: subURL) else {
            throw BilibiliError.invalidResponse
        }
        cachedMixinKey = (key, now())
        return key
    }

    private func fetchNavRaw(credentials: [String: String]?) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "\(Self.apiOrigin)/x/web-interface/nav")!)
        request.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
        let cookie = await cookieHeader(using: credentials, includeGuest: true)
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BilibiliError.invalidResponse
        }
        return root
    }

    private func fetchNavProfile(credentials: [String: String]) async throws -> (userID: String, nickname: String, avatar: String?) {
        let root = try await fetchNavRaw(credentials: credentials)
        guard let data = root["data"] as? [String: Any],
              data["isLogin"] as? Bool == true,
              let mid = Self.idString(data["mid"]) else {
            throw BilibiliError.authRequired
        }
        let uname = (data["uname"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "哔哩哔哩用户"
        let face = Self.normalizedURL(data["face"] as? String)?.absoluteString
        return (mid, uname.isEmpty ? "哔哩哔哩用户" : uname, face)
    }

    private func wbiGET(_ path: String, params: [String: String]) async throws -> [String: Any] {
        let key = try await mixinKey()
        let signed = BilibiliWBI.sign(params: params, mixinKey: key, timestamp: Int(now().timeIntervalSince1970))
        return try await requestJSON(path: path, queryItems: signed)
    }

    private func plainGET(_ path: String, params: [String: String]) async throws -> [String: Any] {
        let items = params.keys.sorted().map { ($0, params[$0] ?? "") }
        return try await requestJSON(path: path, queryItems: items)
    }

    private func requestJSON(path: String, queryItems: [(String, String)]) async throws -> [String: Any] {
        var components = URLComponents(string: Self.apiOrigin + path)!
        components.percentEncodedQuery = queryItems.map {
            "\(BilibiliWBI.percentEncode($0.0))=\(BilibiliWBI.percentEncode($0.1))"
        }.joined(separator: "&")
        guard let url = components.url else { throw BilibiliError.invalidResponse }

        var request = URLRequest(url: url)
        request.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let cookie = await cookieHeader()
        if !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }

        let startedAt = Date()
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                GoCoRunLog.warning(.network, "哔哩哔哩请求出错 path=\(path) reason=\(GoCoRunLog.describe(error)) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))")
            }
            throw error
        }
        let elapsedMS = GoCoRunLog.elapsedMS(since: startedAt)
        guard let http = response as? HTTPURLResponse else {
            GoCoRunLog.warning(.network, "哔哩哔哩响应无效（非 HTTP） path=\(path) elapsedMs=\(elapsedMS)")
            throw BilibiliError.invalidResponse
        }
        if http.statusCode == 412 {
            GoCoRunLog.warning(.network, "哔哩哔哩触发限流 path=\(path) status=412 elapsedMs=\(elapsedMS)")
            throw BilibiliError.rateLimited
        }
        guard (200..<300).contains(http.statusCode) else {
            GoCoRunLog.warning(.network, "哔哩哔哩 HTTP 失败 path=\(path) status=\(http.statusCode) elapsedMs=\(elapsedMS)")
            throw ProviderRequestError.httpStatus(http.statusCode, "")
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            GoCoRunLog.warning(.network, "哔哩哔哩响应解析失败 path=\(path) bytes=\(data.count) elapsedMs=\(elapsedMS)")
            throw BilibiliError.invalidResponse
        }
        let code = Self.int(root["code"]) ?? 0
        if code == 0 {
            GoCoRunLog.debug(.network, "哔哩哔哩请求成功 path=\(path) status=\(http.statusCode) bytes=\(data.count) elapsedMs=\(elapsedMS)")
            return root
        }
        GoCoRunLog.warning(.network, "哔哩哔哩业务错误 path=\(path) code=\(code) elapsedMs=\(elapsedMS)")
        switch code {
        case -101: throw BilibiliError.authRequired
        case -412, -509, -799: throw BilibiliError.rateLimited
        case -404: throw BilibiliError.notPlayable
        default: throw BilibiliError.business(code, root["message"] as? String)
        }
    }

    private func rawGET(_ urlString: String) async throws -> Data {
        guard let url = URL(string: urlString) else { throw BilibiliError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        let startedAt = Date()
        let host = url.host ?? "-"
        let path = url.path
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                GoCoRunLog.warning(.network, "哔哩哔哩请求出错 host=\(host) path=\(path) reason=\(GoCoRunLog.describe(error)) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))")
            }
            throw error
        }
        let elapsedMS = GoCoRunLog.elapsedMS(since: startedAt)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            GoCoRunLog.warning(.network, "哔哩哔哩 HTTP 失败 host=\(host) path=\(path) status=\(status) elapsedMs=\(elapsedMS)")
            throw BilibiliError.invalidResponse
        }
        GoCoRunLog.debug(.network, "哔哩哔哩请求成功 host=\(host) path=\(path) status=\(http.statusCode) bytes=\(data.count) elapsedMs=\(elapsedMS)")
        return data
    }

    // MARK: - Pure Parsing & Stream Selection Helpers

    public nonisolated static func cleanTitle(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let noTags = raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        var text = noTags
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        if text.contains("&#") {
            let ns = text as NSString
            if let regex = try? NSRegularExpression(pattern: "&#(x?[0-9A-Fa-f]+);") {
                let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
                for match in matches.reversed() {
                    let body = ns.substring(with: match.range(at: 1))
                    let scalarValue: UInt32?
                    if body.hasPrefix("x") || body.hasPrefix("X") {
                        scalarValue = UInt32(body.dropFirst(), radix: 16)
                    } else {
                        scalarValue = UInt32(body, radix: 10)
                    }
                    if let scalarValue, let scalar = UnicodeScalar(scalarValue) {
                        text = (text as NSString).replacingCharacters(in: match.range, with: String(scalar))
                    }
                }
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public nonisolated static func normalizedURL(_ raw: String?) -> URL? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("//") {
            trimmed = "https:" + trimmed
        } else if trimmed.hasPrefix("http://") {
            trimmed = "https://" + trimmed.dropFirst("http://".count)
        }
        return URL(string: trimmed)
    }

    public nonisolated static func parseDurationSeconds(_ value: Any?) -> TimeInterval {
        if let seconds = value as? TimeInterval { return max(0, seconds) }
        if let seconds = value as? Int { return max(0, TimeInterval(seconds)) }
        guard let text = value as? String else { return 0 }
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard !parts.isEmpty else { return 0 }
        var total = 0
        for part in parts {
            guard let number = Int(part) else { return 0 }
            total = total * 60 + number
        }
        return TimeInterval(max(0, total))
    }

    public nonisolated static func parseSearchVideos(_ root: [String: Any]) -> (songs: [ProviderSong], total: Int?) {
        guard let data = root["data"] as? [String: Any],
              let rows = data["result"] as? [[String: Any]] else {
            return ([], nil)
        }
        let total = int(data["numResults"])
        let songs: [ProviderSong] = rows.compactMap { row in
            let type = row["type"] as? String
            if let type, !type.isEmpty, type != "video" { return nil }
            guard let bvid = (row["bvid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !bvid.isEmpty else {
                return nil
            }
            let title = cleanTitle(row["title"] as? String ?? "")
            guard !title.isEmpty else { return nil }
            let author = cleanTitle(row["author"] as? String ?? "")
            let aid = int64(row["aid"]) ?? int64(row["id"])
            let mid = idString(row["mid"])
            let cover = normalizedURL(row["pic"] as? String)
            let duration = parseDurationSeconds(row["duration"])
            let ref = BilibiliTrackReference(bvid: bvid, aid: aid, cid: nil, page: 1, authorMid: mid)
            let stableNumericID = PlatformMusicAPI.identifier(provider: .bilibili, kind: "song", value: ref.stableID)
            return ProviderSong(
                id: stableNumericID,
                name: title,
                artists: author,
                album: cleanTitle(row["typename"] as? String ?? ""),
                coverURL: cover,
                duration: duration,
                source: .bilibili,
                bilibili: ref,
                fee: 0
            )
        }
        return (songs, total)
    }

    public nonisolated static func parseSearchUsers(_ root: [String: Any]) -> (artists: [ProviderArtist], total: Int?) {
        guard let data = root["data"] as? [String: Any],
              let rows = data["result"] as? [[String: Any]] else {
            return ([], nil)
        }
        let total = int(data["numResults"])
        let artists: [ProviderArtist] = rows.compactMap { row in
            guard let mid = idString(row["mid"]), !mid.isEmpty,
                  let name = (row["uname"] as? String).map(cleanTitle), !name.isEmpty else {
                return nil
            }
            return ProviderArtist(
                id: mid,
                name: name,
                coverURL: normalizedURL(row["upic"] as? String),
                source: .bilibili,
                description: (row["usign"] as? String).map(cleanTitle)
            )
        }
        return (artists, total)
    }

    public nonisolated static func parseAudioStreams(_ root: [String: Any]) -> [AudioStream] {
        guard let data = root["data"] as? [String: Any] else { return [] }
        var streams: [AudioStream] = []

        if let dash = data["dash"] as? [String: Any] {
            var candidates: [[String: Any]] = []
            if let audio = dash["audio"] as? [[String: Any]] {
                candidates.append(contentsOf: audio)
            }
            if let flac = dash["flac"] as? [String: Any], let flacAudio = flac["audio"] as? [String: Any] {
                candidates.append(flacAudio)
            }
            if let dolby = dash["dolby"] as? [String: Any], let dolbyAudio = dolby["audio"] as? [[String: Any]] {
                candidates.append(contentsOf: dolbyAudio)
            }

            for item in candidates {
                guard let id = int(item["id"]) else { continue }
                var urlStrings: [String] = []
                if let base = item["baseUrl"] as? String ?? item["base_url"] as? String {
                    urlStrings.append(base)
                }
                if let backups = item["backupUrl"] as? [String] ?? item["backup_url"] as? [String] {
                    urlStrings.append(contentsOf: backups)
                }
                let urls = urlStrings.compactMap { normalizedURL($0) }
                guard !urls.isEmpty else { continue }

                let bandwidth = int(item["bandwidth"]) ?? 0
                let mimeType = (item["mimeType"] as? String ?? item["mime_type"] as? String ?? "audio/mp4").lowercased()
                let (quality, format) = qualityAndFormat(streamID: id, mimeType: mimeType, bandwidth: bandwidth)
                streams.append(AudioStream(
                    id: id,
                    urls: urls,
                    bitrate: bandwidth,
                    mimeType: mimeType,
                    quality: quality,
                    format: format
                ))
            }
        }

        if streams.isEmpty, let durl = data["durl"] as? [[String: Any]] {
            for item in durl {
                var urlStrings: [String] = []
                if let base = item["url"] as? String { urlStrings.append(base) }
                if let backups = item["backup_url"] as? [String] { urlStrings.append(contentsOf: backups) }
                let urls = urlStrings.compactMap { normalizedURL($0) }
                guard !urls.isEmpty else { continue }
                streams.append(AudioStream(
                    id: 0,
                    urls: urls,
                    bitrate: 128_000,
                    mimeType: "video/mp4",
                    quality: .standard,
                    format: "mp4"
                ))
            }
        }

        return streams
    }

    public nonisolated static func selectStream(from streams: [AudioStream], quality: AudioQuality) -> AudioStream? {
        guard !streams.isEmpty else { return nil }
        let preferredIDs: [Int]
        switch quality {
        case .standard:
            preferredIDs = [30232, 30216, 30280, 30251]
        case .higher:
            preferredIDs = [30232, 30280, 30216, 30251]
        case .exhigh:
            preferredIDs = [30280, 30232, 30216, 30251]
        case .lossless, .hires, .jyeffect, .sky, .jymaster:
            preferredIDs = [30251, 30280, 30232, 30216]
        }
        for id in preferredIDs {
            if let match = streams.first(where: { $0.id == id }) {
                return match
            }
        }
        return streams.max { $0.bitrate < $1.bitrate }
    }

    // MARK: - Video Streams

    public nonisolated static func parseVideoStreams(_ root: [String: Any]) -> [VideoStream] {
        guard let data = root["data"] as? [String: Any],
              let dash = data["dash"] as? [String: Any],
              let videos = dash["video"] as? [[String: Any]] else { return [] }
        return videos.compactMap { item in
            guard let id = int(item["id"]) else { return nil }
            var urlStrings: [String] = []
            if let base = item["baseUrl"] as? String ?? item["base_url"] as? String {
                urlStrings.append(base)
            }
            if let backups = item["backupUrl"] as? [String] ?? item["backup_url"] as? [String] {
                urlStrings.append(contentsOf: backups)
            }
            let urls = urlStrings.compactMap { normalizedURL($0) }
            guard !urls.isEmpty else { return nil }
            let codecs = (item["codecs"] as? String ?? "").lowercased()
            let codecid = int(item["codecid"]) ?? 7
            let codec: String
            if codecs.hasPrefix("avc") || codecid == 7 {
                codec = "avc"
            } else if codecs.hasPrefix("hev") || codecs.hasPrefix("hvc") || codecid == 12 {
                codec = "hevc"
            } else if codecs.hasPrefix("av01") || codecid == 13 {
                codec = "av1"
            } else {
                codec = codecs.isEmpty ? "avc" : codecs
            }
            return VideoStream(
                id: id,
                codec: codec,
                width: int(item["width"]) ?? 0,
                height: int(item["height"]) ?? 0,
                bandwidth: int(item["bandwidth"]) ?? 0,
                urls: urls
            )
        }
    }

    /// Prefer H.264 for the widest hardware decoding, then the highest
    /// resolution that does not exceed `maxHeight`.
    public nonisolated static func selectVideoStream(from streams: [VideoStream], maxHeight: Int = 1080) -> VideoStream? {
        guard !streams.isEmpty else { return nil }
        let avc = streams.filter { $0.codec == "avc" }
        let pool = avc.isEmpty ? streams : avc
        let capped = pool.filter { $0.height == 0 || $0.height <= maxHeight }
        let candidates = capped.isEmpty ? pool : capped
        return candidates.max { lhs, rhs in
            (lhs.height, lhs.bandwidth) < (rhs.height, rhs.bandwidth)
        }
    }

    /// Only AAC streams are handed to AVPlayer alongside a DASH video track;
    /// FLAC/Dolby audio stays in the music path.
    public nonisolated static func selectAudioForVideo(from streams: [AudioStream]) -> AudioStream? {
        guard !streams.isEmpty else { return nil }
        for id in [30280, 30232, 30216] {
            if let match = streams.first(where: { $0.id == id }) { return match }
        }
        return streams.first { $0.format.lowercased() == "m4a" }
    }

    public nonisolated static func parseMuxedVideoStreams(_ root: [String: Any]) -> [URL] {
        guard let data = root["data"] as? [String: Any],
              let durl = data["durl"] as? [[String: Any]] else { return [] }
        var urls: [URL] = []
        for item in durl {
            if let base = item["url"] as? String, let url = normalizedURL(base) {
                urls.append(url)
            }
            if let backups = item["backup_url"] as? [String] {
                urls.append(contentsOf: backups.compactMap { normalizedURL($0) })
            }
        }
        return urls
    }

    public nonisolated static func videoQualityTitle(id: Int) -> String {
        switch id {
        case 16: return "360P"
        case 32: return "480P"
        case 64: return "720P"
        case 74: return "720P60"
        case 80: return "1080P"
        case 112: return "1080P+"
        case 116: return "1080P60"
        case 120: return "4K"
        case 125: return "HDR"
        case 126: return "杜比视界"
        case 127: return "8K"
        default:
            if id >= 80 { return "1080P" }
            if id >= 64 { return "720P" }
            if id >= 32 { return "480P" }
            return "360P"
        }
    }

    private nonisolated static func qualityAndFormat(streamID: Int, mimeType: String, bandwidth: Int) -> (AudioQuality, String) {
        switch streamID {
        case 30251:
            return (.lossless, mimeType.contains("flac") ? "flac" : "m4a")
        case 30250:
            return (.hires, "m4a")
        case 30280:
            return (.exhigh, "m4a")
        case 30232:
            return (.standard, "m4a")
        case 30216:
            return (.standard, "m4a")
        default:
            if bandwidth >= 500_000 { return (.lossless, mimeType.contains("flac") ? "flac" : "m4a") }
            if bandwidth >= 160_000 { return (.exhigh, "m4a") }
            return (.standard, "m4a")
        }
    }

    private nonisolated static func parseFavFolder(_ row: [String: Any], ownerID: String?, subscribed: Bool?) -> ProviderPlaylist? {
        guard let mediaID = idString(row["id"]) ?? idString(row["fid"]), !mediaID.isEmpty else {
            return nil
        }
        let title = cleanTitle(row["title"] as? String ?? "")
        guard !title.isEmpty else { return nil }
        let count = int(row["media_count"]) ?? 0
        let cover = normalizedURL(row["cover"] as? String)
        let ref = BilibiliPlaylistReference(mediaID: mediaID, kind: .favFolder, mid: ownerID)
        let numericID = PlatformMusicAPI.identifier(provider: .bilibili, kind: "playlist", value: ref.stableID)
        var playlist = ProviderPlaylist(
            id: numericID,
            name: title,
            coverURL: cover,
            trackCount: count,
            source: .bilibili
        )
        playlist.bilibili = ref
        playlist.ownerID = ownerID
        playlist.isOwned = subscribed.map { !$0 }
        playlist.isSubscribed = subscribed
        if let upper = row["upper"] as? [String: Any] {
            playlist.creatorName = cleanTitle(upper["name"] as? String ?? "")
            playlist.creatorAvatarURL = normalizedURL(upper["face"] as? String)
        }
        playlist.description = (row["intro"] as? String).map(cleanTitle)
        return playlist
    }

    private nonisolated static func parseFavMedia(_ row: [String: Any]) -> ProviderSong? {
        if int(row["attr"]) == 9 { return nil }
        guard let bvid = (row["bvid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bvid.isEmpty else {
            return nil
        }
        let title = cleanTitle(row["title"] as? String ?? "")
        guard !title.isEmpty, title != "已失效视频" else { return nil }
        let upper = row["upper"] as? [String: Any]
        let author = cleanTitle(upper?["name"] as? String ?? "")
        let mid = idString(upper?["mid"])
        let aid = int64(row["id"])
        let duration = parseDurationSeconds(row["duration"])
        let cover = normalizedURL(row["cover"] as? String)
        let ref = BilibiliTrackReference(bvid: bvid, aid: aid, cid: nil, page: 1, authorMid: mid)
        let stableID = PlatformMusicAPI.identifier(provider: .bilibili, kind: "song", value: ref.stableID)
        return ProviderSong(
            id: stableID,
            name: title,
            artists: author,
            album: "",
            coverURL: cover,
            duration: duration,
            source: .bilibili,
            bilibili: ref,
            fee: 0
        )
    }

    private nonisolated static func parseArchiveVideo(_ row: [String: Any], fallbackMid: String) -> ProviderSong? {
        guard let bvid = (row["bvid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bvid.isEmpty else {
            return nil
        }
        let title = cleanTitle(row["title"] as? String ?? "")
        guard !title.isEmpty else { return nil }
        let author = cleanTitle(row["author"] as? String ?? "")
        let mid = idString(row["mid"]) ?? fallbackMid
        let aid = int64(row["aid"])
        let duration = parseDurationSeconds(row["length"])
        let cover = normalizedURL(row["pic"] as? String)
        let ref = BilibiliTrackReference(bvid: bvid, aid: aid, cid: nil, page: 1, authorMid: mid)
        let stableID = PlatformMusicAPI.identifier(provider: .bilibili, kind: "song", value: ref.stableID)
        return ProviderSong(
            id: stableID,
            name: title,
            artists: author,
            album: "",
            coverURL: cover,
            duration: duration,
            source: .bilibili,
            bilibili: ref,
            fee: 0
        )
    }

    private nonisolated static func extractCookies(from http: HTTPURLResponse, callbackURL: String?) -> [String: String] {
        var result: [String: String] = [:]
        if let url = http.url,
           let headers = http.allHeaderFields as? [String: String] {
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: url) {
                result[cookie.name] = cookie.value
            }
        }
        if let callbackURL,
           let components = URLComponents(string: callbackURL),
           let items = components.queryItems {
            for item in items where result[item.name] == nil {
                if let value = item.value, !value.isEmpty {
                    result[item.name] = value
                }
            }
        }
        return result
    }

    private nonisolated static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }

    private nonisolated static func int64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text) }
        return nil
    }

    private nonisolated static func idString(_ value: Any?) -> String? {
        if let text = value as? String, !text.isEmpty { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }
}
