import Foundation

public enum TelemetryEventName: String, Codable, CaseIterable, Sendable {
    case appLaunch = "app_launch"
    case sessionEnd = "session_end"
    case playbackStart = "playback_start"
    case playbackComplete = "playback_complete"
    case playbackError = "playback_error"
    case watchTransferResult = "watch_transfer_result"
    case syncResult = "sync_result"
    case pluginAction = "plugin_action"
    case searchExecuted = "search_executed"
    case lyricsLoaded = "lyrics_loaded"
    case updatePrompt = "update_prompt"
    case feedbackFunnel = "feedback_funnel"

    public var allowedPropertyKeys: Set<String> {
        switch self {
        case .appLaunch:
            return [
                "cold_start",
                "watch_paired",
                "watch_app_installed",
                "icloud_sync_enabled",
                "connected_platforms",
                "installed_plugin_count",
                "official_plugin_count",
                "custom_plugin_count",
            ]
        case .sessionEnd:
            return [
                "duration_ms",
                "duration_bucket",
                "tracks_started",
                "playback_errors",
            ]
        case .playbackStart:
            return [
                "source_platform",
                "delivery_mode",
                "unblock_source",
                "plugin_id",
                "plugin_origin",
                "requested_quality",
                "served_quality",
                "is_trial",
                "watch_route",
                "audio_output",
            ]
        case .playbackComplete:
            return [
                "source_platform",
                "delivery_mode",
                "served_quality",
                "completed",
                "duration_bucket",
                "auto_upgraded",
            ]
        case .playbackError:
            return [
                "source_platform",
                "delivery_mode",
                "unblock_source",
                "plugin_id",
                "plugin_origin",
                "error_category",
                "is_terminal",
                "retry_count",
                "watch_route",
            ]
        case .watchTransferResult:
            return [
                "outcome",
                "channel",
                "source_platform",
                "encoding",
                "size_bucket",
                "duration_bucket",
                "failure_reason",
            ]
        case .syncResult:
            return [
                "sync_type",
                "direction",
                "outcome",
                "error_category",
                "item_count_bucket",
            ]
        case .pluginAction:
            return [
                "action",
                "plugin_id",
                "plugin_version",
                "previous_version",
                "plugin_origin",
                "plugin_state",
                "outcome",
                "error_category",
            ]
        case .searchExecuted:
            return [
                "scope",
                "target_platform",
                "search_tab",
                "result_status",
                "failed_provider_count",
                "latency_bucket",
            ]
        case .lyricsLoaded:
            return [
                "track_platform",
                "requested_source",
                "resolved_source",
                "outcome",
                "cache_hit",
                "word_timed",
                "has_translation",
                "user_initiated",
                "latency_bucket",
            ]
        case .updatePrompt:
            return [
                "action",
                "target_version",
                "update_channel",
                "outcome",
            ]
        case .feedbackFunnel:
            return [
                "action",
                "category",
                "include_run_log",
                "error_category",
            ]
        }
    }
}

public enum TelemetryValue: Codable, Hashable, Sendable {
    case string(String)
    case int(Int)
    case bool(Bool)
    case stringArray([String])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let boolValue = try? container.decode(Bool.self) {
            self = .bool(boolValue)
        } else if let intValue = try? container.decode(Int.self) {
            self = .int(intValue)
        } else if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
        } else if let arrayValue = try? container.decode([String].self) {
            self = .stringArray(arrayValue)
        } else {
            throw DecodingError.typeMismatch(
                TelemetryValue.self,
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Unsupported telemetry value type"
                )
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .stringArray(let value):
            try container.encode(value)
        }
    }
}

public enum TelemetrySanitizer {
    public static let maxStringLength = 128
    public static let maxArrayItems = 16

    public static let forbiddenKeys: Set<String> = [
        "title",
        "artist",
        "album",
        "query",
        "keyword",
        "song_name",
        "track_name",
        "playlist_name",
        "user_id",
        "uid",
        "cookie",
        "token",
        "password",
        "download_url",
    ]

    public static func sanitizeString(_ raw: String, maxLength: Int = maxStringLength) -> String {
        let strippedScalars = raw.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(strippedScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard maxLength > 0 else { return "" }
        if cleaned.count <= maxLength {
            return cleaned
        }
        return String(cleaned.prefix(maxLength))
    }

    public static func sanitizeProperties(
        _ properties: [String: TelemetryValue],
        for event: TelemetryEventName
    ) -> [String: TelemetryValue] {
        let allowed = event.allowedPropertyKeys
        var sanitized: [String: TelemetryValue] = [:]
        sanitized.reserveCapacity(min(properties.count, allowed.count))

        for (key, value) in properties {
            let normalizedKey = key.lowercased()
            if forbiddenKeys.contains(normalizedKey) { continue }
            guard allowed.contains(key) else { continue }

            switch value {
            case .string(let raw):
                let cleaned = sanitizeString(raw)
                if !cleaned.isEmpty {
                    sanitized[key] = .string(cleaned)
                }
            case .int(let intValue):
                sanitized[key] = .int(max(0, intValue))
            case .bool(let boolValue):
                sanitized[key] = .bool(boolValue)
            case .stringArray(let items):
                let cleanedItems = items
                    .map { sanitizeString($0) }
                    .filter { !$0.isEmpty }
                    .prefix(maxArrayItems)
                sanitized[key] = .stringArray(Array(cleanedItems))
            }
        }
        return sanitized
    }

    public static func normalizedUpdateChannel(_ raw: String?) -> String {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return "none"
        }
        switch normalized {
        case "appstore": return "appstore"
        case "testflight": return "testflight"
        default: return "none"
        }
    }
}

public struct TelemetryEnvironment: Codable, Equatable, Sendable {
    public let platform: String
    public let appVersion: String
    public let appBuild: String
    public let gitCommit: String
    public let distributionChannel: String
    public let osVersion: String
    public let deviceModel: String
    public let locale: String
    public let timezone: String

    enum CodingKeys: String, CodingKey {
        case platform
        case appVersion = "app_version"
        case appBuild = "app_build"
        case gitCommit = "git_commit"
        case distributionChannel = "distribution_channel"
        case osVersion = "os_version"
        case deviceModel = "device_model"
        case locale
        case timezone
    }

    public init(
        platform: String,
        appVersion: String,
        appBuild: String,
        gitCommit: String,
        distributionChannel: String,
        osVersion: String,
        deviceModel: String,
        locale: String,
        timezone: String
    ) {
        self.platform = TelemetrySanitizer.sanitizeString(platform)
        self.appVersion = TelemetrySanitizer.sanitizeString(appVersion)
        self.appBuild = TelemetrySanitizer.sanitizeString(appBuild)
        self.gitCommit = TelemetrySanitizer.sanitizeString(gitCommit)
        self.distributionChannel = TelemetrySanitizer.sanitizeString(distributionChannel)
        self.osVersion = TelemetrySanitizer.sanitizeString(osVersion)
        self.deviceModel = TelemetrySanitizer.sanitizeString(deviceModel)
        self.locale = TelemetrySanitizer.sanitizeString(locale)
        self.timezone = TelemetrySanitizer.sanitizeString(timezone)
    }

    public static func collect(
        bundle: Bundle = .main,
        platform: FeedbackPlatform = .current
    ) -> TelemetryEnvironment {
        let snapshot = FeedbackEnvironmentCollector.collectSnapshot(bundle: bundle, platform: platform)
        return TelemetryEnvironment(
            platform: snapshot.platform,
            appVersion: snapshot.appVersion,
            appBuild: snapshot.appBuild,
            gitCommit: snapshot.gitCommitHash,
            distributionChannel: snapshot.distributionChannel,
            osVersion: snapshot.osVersion,
            deviceModel: snapshot.deviceModel,
            locale: snapshot.localeIdentifier,
            timezone: snapshot.timezoneIdentifier
        )
    }
}

public struct TelemetryEvent: Codable, Equatable, Sendable {
    public let eventID: String
    public let sessionID: String?
    public let name: TelemetryEventName
    public let occurredAt: String
    public let properties: [String: TelemetryValue]

    enum CodingKeys: String, CodingKey {
        case eventID = "event_id"
        case sessionID = "session_id"
        case name
        case occurredAt = "occurred_at"
        case properties
    }

    public init(
        eventID: String = UUID().uuidString.lowercased(),
        sessionID: String? = nil,
        name: TelemetryEventName,
        occurredAt: Date = Date(),
        properties: [String: TelemetryValue] = [:]
    ) {
        self.eventID = TelemetrySanitizer.sanitizeString(eventID)
        if let sessionID {
            let cleaned = TelemetrySanitizer.sanitizeString(sessionID)
            self.sessionID = cleaned.isEmpty ? nil : cleaned
        } else {
            self.sessionID = nil
        }
        self.name = name
        self.occurredAt = Self.formatTimestamp(occurredAt)
        self.properties = TelemetrySanitizer.sanitizeProperties(properties, for: name)
    }

    public static func formatTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

public struct TelemetryBatchPayload: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let installID: String
    public let environment: TelemetryEnvironment
    public let events: [TelemetryEvent]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case installID = "install_id"
        case environment
        case events
    }

    public init(
        schemaVersion: Int = currentSchemaVersion,
        installID: String,
        environment: TelemetryEnvironment,
        events: [TelemetryEvent]
    ) {
        self.schemaVersion = schemaVersion
        self.installID = installID
        self.environment = environment
        self.events = events
    }
}

public enum TelemetryBuckets {
    public static func duration(ms: Int) -> String {
        let clamped = max(0, ms)
        switch clamped {
        case ..<10_000: return "<10s"
        case ..<30_000: return "10-30s"
        case ..<60_000: return "30s-1m"
        case ..<180_000: return "1-3m"
        case ..<300_000: return "3-5m"
        case ..<900_000: return "5-15m"
        case ..<1_800_000: return "15-30m"
        default: return "30m+"
        }
    }

    public static func latency(ms: Int) -> String {
        let clamped = max(0, ms)
        switch clamped {
        case ..<100: return "<100ms"
        case ..<300: return "100-300ms"
        case ..<1_000: return "300ms-1s"
        case ..<3_000: return "1-3s"
        case ..<10_000: return "3-10s"
        default: return "10s+"
        }
    }

    public static func bytes(_ count: Int64) -> String {
        let clamped = max(0, count)
        let mb: Int64 = 1_048_576
        switch clamped {
        case ..<mb: return "<1MB"
        case ..<(5 * mb): return "1-5MB"
        case ..<(15 * mb): return "5-15MB"
        case ..<(50 * mb): return "15-50MB"
        case ..<(100 * mb): return "50-100MB"
        default: return "100MB+"
        }
    }

    public static func count(_ n: Int) -> String {
        let clamped = max(0, n)
        switch clamped {
        case 0: return "0"
        case 1...5: return "1-5"
        case 6...20: return "6-20"
        case 21...50: return "21-50"
        case 51...200: return "51-200"
        default: return "200+"
        }
    }
}

public enum TelemetryErrorClassifier {
    public static func classifyPlayback(_ error: Error?) -> String {
        guard let rawError = error else { return "other" }
        let unwrapped = ConnectivityFailure.unwrapped(rawError)

        if let kugou = unwrapped as? KugouPlaybackError {
            switch kugou {
            case .needsLogin, .loginExpired, .verification: return "login_required"
            case .needsMembership, .needsPurchase, .noRights: return "copyright_or_vip"
            case .missingHash: return "no_stream"
            case .refused: return "other"
            }
        }

        if let qq = unwrapped as? QQPlaybackError {
            switch qq {
            case .loginExpired, .loginUnrecognized, .needsLogin: return "login_required"
            case .needsMembership: return "copyright_or_vip"
            case .fileMissing: return "no_stream"
            case .http, .invalidResponse: return "network"
            case .refused: return "other"
            }
        }

        if let qishui = unwrapped as? QishuiError {
            switch qishui {
            case .expiredLogin, .loginRejected: return "login_required"
            case .previewOnly, .unavailable: return "copyright_or_vip"
            case .encryptedAudio: return "decode_or_codec"
            case .business, .invalidResponse, .noLyrics, .signerFailed, .invalidPlaylistName:
                return "other"
            }
        }

        if let bodian = unwrapped as? BodianError {
            switch bodian {
            case .authRequired, .qrExpired: return "login_required"
            case .regionRestricted, .notPlayable, .previewOnly: return "copyright_or_vip"
            case .invalidResponse: return "network"
            case .business: return "other"
            }
        }

        if let bilibili = unwrapped as? BilibiliError {
            switch bilibili {
            case .authRequired, .qrExpired: return "login_required"
            case .notPlayable: return "no_stream"
            case .rateLimited, .invalidResponse: return "network"
            case .business: return "other"
            }
        }

        if let netease = unwrapped as? NeteaseAPIError {
            switch netease {
            case .needLogin: return "login_required"
            case .http(let status):
                if status == 401 { return "login_required" }
                if status == 403 { return "copyright_or_vip" }
                return "network"
            case .decoding: return "network"
            case .business(let code, _):
                if code == 301 { return "login_required" }
                if code == 404 || code == -110 || code == -105 { return "copyright_or_vip" }
                return "other"
            }
        }

        if let offline = unwrapped as? OfflineAudioError {
            switch offline {
            case .invalidAudio: return "decode_or_codec"
            case .unavailable, .incomplete, .changedResource, .checksumMismatch: return "local_missing"
            case .invalidResponse: return "network"
            case .invalidResource, .busy, .retained, .insufficientSpace, .database: return "other"
            }
        }

        if let urlCategory = classifyURLError(unwrapped as NSError) {
            return urlCategory
        }

        let nsError = unwrapped as NSError
        if nsError.domain == "AVFoundationErrorDomain" {
            return "decode_or_codec"
        }
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoSuchFileError {
            return "local_missing"
        }

        let text = unwrapped.localizedDescription.lowercased()
        if text.contains("audiosession") || text.contains("avaudiosession") || text.contains("音频会话") {
            return "audio_session"
        }
        if text.contains("cellular") || text.contains("蜂窝") || text.contains("移动网络") || text.contains("data not allowed") {
            return "cellular_disabled"
        }
        if text.contains("unreachable") || text.contains("不可达") || text.contains("未连接手机") || text.contains("iphone 未连接") || text.contains("无法连接 iphone") || text.contains("未连接 iphone") {
            return "remote_unreachable"
        }
        if text.contains("local missing") || text.contains("文件不存在") || text.contains("本地文件缺失") || text.contains("missing file") || text.contains("找不到本地文件") || text.contains("找不到本地音频文件") {
            return "local_missing"
        }
        if text.contains("decode") || text.contains("codec") || text.contains("无法解码") || text.contains("格式不支持") || text.contains("无法读取") {
            return "decode_or_codec"
        }
        if text.contains("timeout") || text.contains("timed out") || text.contains("超时") {
            return "timeout"
        }
        if text.contains("login") || text.contains("auth") || text.contains("登录") {
            return "login_required"
        }
        if text.contains("vip") || text.contains("copyright") || text.contains("会员") || text.contains("版权") || text.contains("付费") || text.contains("试听") || text.contains("preview") || text.contains("下架") {
            return "copyright_or_vip"
        }
        if text.contains("no match") || text.contains("未匹配") || text.contains("找不到匹配") || text.contains("未找到匹配") {
            return "no_match"
        }
        if text.contains("no stream") || text.contains("没有返回播放地址") || text.contains("无播放地址") || text.contains("无可用音频") || text.contains("未获取到播放地址") || text.contains("未返回可播放地址") {
            return "no_stream"
        }
        if text.contains("network") || text.contains("offline") || text.contains("网络") || text.contains("连接") || text.contains("dns") {
            return "network"
        }
        return "other"
    }

    public static func classifyNetwork(_ error: Error?) -> String {
        guard let rawError = error else { return "other" }
        let unwrapped = ConnectivityFailure.unwrapped(rawError)

        if let cloudError = unwrapped as? CloudSyncEngine.CloudSyncError {
            switch cloudError {
            case .unavailable: return "unavailable"
            case .schemaUnavailable: return "unavailable"
            case .encodingFailed: return "other"
            case .storageFailed: return "auth"
            case .cloudKitFailed(let message):
                let lower = message.lowercased()
                if lower.contains("timeout") || lower.contains("超时") { return "timeout" }
                if lower.contains("quota") || lower.contains("空间") { return "quota" }
                if lower.contains("auth") || lower.contains("account") || lower.contains("账号") || lower.contains("账户") { return "auth" }
                if lower.contains("conflict") || lower.contains("changed") { return "conflict" }
                if lower.contains("network") || lower.contains("网络") { return "network" }
                return "other"
            }
        }

        if let urlCategory = classifyURLError(unwrapped as NSError) {
            return urlCategory
        }

        let text = unwrapped.localizedDescription.lowercased()
        if text.contains("timeout") || text.contains("timed out") || text.contains("超时") {
            return "timeout"
        }
        if text.contains("cellular") || text.contains("蜂窝") || text.contains("data not allowed") {
            return "cellular_disabled"
        }
        if text.contains("network") || text.contains("offline") || text.contains("connection") || text.contains("网络") || text.contains("连接") {
            return "network"
        }
        if text.contains("unavailable") || text.contains("不可用") {
            return "unavailable"
        }
        return "other"
    }

    public static func classifyTransferFailure(_ raw: String?) -> String {
        guard let raw else { return "other" }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return "other" }

        if text.contains("insufficient") || text.contains("space") || text.contains("storage") || text.contains("no space")
            || text.contains("空间不足") || text.contains("存储空间") || text.contains("容量不足") {
            return "insufficient_space"
        }
        if text.contains("unreadable") || text.contains("corrupt") || text.contains("decode")
            || text.contains("cannot read") || text.contains("file not found") || text.contains("missing")
            || text.contains("无法读取") || text.contains("文件损坏") || text.contains("不存在") || text.contains("找不到") {
            return "unreadable"
        }
        if text.contains("network") || text.contains("timeout") || text.contains("timed out")
            || text.contains("offline") || text.contains("unreachable")
            || text.contains("网络") || text.contains("超时") || text.contains("不可达") {
            return "network"
        }
        if text.contains("send") || text.contains("transfer") || text.contains("wcerror")
            || text.contains("session") || text.contains("发送失败") || text.contains("传输失败") || text.contains("无法保存") {
            return "send_failed"
        }
        return "other"
    }

    private static func classifyURLError(_ error: NSError) -> String? {
        var current = error
        for _ in 0..<4 {
            if current.domain == NSURLErrorDomain {
                switch current.code {
                case NSURLErrorTimedOut:
                    return "timeout"
                case NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
                    return "cellular_disabled"
                case NSURLErrorFileDoesNotExist, NSURLErrorNoPermissionsToReadFile:
                    return "local_missing"
                case NSURLErrorNotConnectedToInternet,
                     NSURLErrorNetworkConnectionLost,
                     NSURLErrorCannotFindHost,
                     NSURLErrorCannotConnectToHost,
                     NSURLErrorDNSLookupFailed,
                     NSURLErrorBadServerResponse,
                     NSURLErrorSecureConnectionFailed,
                     NSURLErrorServerCertificateHasBadDate,
                     NSURLErrorServerCertificateUntrusted,
                     NSURLErrorServerCertificateHasUnknownRoot,
                     NSURLErrorServerCertificateNotYetValid:
                    return "network"
                default:
                    return nil
                }
            }
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            current = underlying
        }
        return nil
    }
}

public enum TelemetryPluginOriginHelper {
    public static func isOfficialIndexURL(_ url: String) -> Bool {
        url.trimmingCharacters(in: .whitespacesAndNewlines) == PluginIndex.builtInURLString
    }

    private static func isOfficialCatalogHost(_ url: String) -> Bool {
        guard let parsed = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsed.scheme?.lowercased() == "https",
              let officialHost = PluginIndex.builtInURL.host?.lowercased(),
              let host = parsed.host?.lowercased() else {
            return false
        }
        return host == officialHost
    }

    #if canImport(JavaScriptCore)
    public static func origin(for origin: InstalledPlugin.Origin) -> String {
        if case .index(let index, let url) = origin {
            let trimmedIndex = index.trimmingCharacters(in: .whitespacesAndNewlines)
            if isOfficialIndexURL(url)
                || isOfficialIndexURL(trimmedIndex)
                || trimmedIndex == PluginIndex.builtInDefaultName
                || isOfficialCatalogHost(url) {
                return "official"
            }
        }
        return "custom"
    }
    #endif

    @MainActor
    public static func pluginOrigin(forPluginID pluginID: String?) -> String {
        guard let pluginID = pluginID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !pluginID.isEmpty else {
            return "none"
        }
        #if canImport(JavaScriptCore)
        if let installed = PluginManager.shared.plugin(pluginID) {
            return origin(for: installed.origin)
        }
        #endif
        return "custom"
    }
}
