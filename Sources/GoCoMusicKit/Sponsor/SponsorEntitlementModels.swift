import CryptoKit
import Foundation

public enum SponsorGateReason: String, Sendable, Identifiable {
    case plugins
    case iCloudSync
    case downloadedTrack
    case watchAccountSync
    case watchLocalTransfer

    public var id: String { rawValue }
}

public extension Notification.Name {
    static let gocoSponsorGateRequested = Notification.Name("goco.sponsorGateRequested")
}

public enum SponsorEntitlementStatus: String, Codable, Equatable, Sendable {
    case free
    case trial
    case legacyGrace
    case active
    case offlineExpired
    case expired
    case revoked
}

public enum SponsorPlanType: String, Codable, Equatable, Sendable {
    case subscription
    case trial
    case legacyGrace = "legacy_grace"
}

public struct SponsorRemoteConfig: Codable, Equatable, Sendable {
    public var gateEnabled: Bool
    public var gatePluginsEnabled: Bool
    public var gateICloudSyncEnabled: Bool
    public var gateDownloadedTracksEnabled: Bool
    public var gateWatchAccountSyncEnabled: Bool
    public var gateWatchLocalTransferEnabled: Bool
    public var newUserTrialEnabled: Bool
    public var newUserTrialDays: Int
    public var newUserTrialAutoStart: Bool
    public var legacyGraceEnabled: Bool
    public var legacyGraceDays: Int
    public var legacyGraceCutoffAt: Int64?
    public var defaultMaxDevices: Int
    public var offlineGraceDays: Int
    public var leaseRefreshIntervalHours: Int
    public var expiryReminderDays: Int
    public var showAboutSponsorEntry: Bool
    public var showUnlockCommunityHint: Bool
    public var communityQQGroup: String
    public var unlockNoticeTitle: String
    public var unlockNoticeBody: String
    public var defaultFreeTabLibrary: Bool
    public var pluginFeedRequireToken: Bool

    public static let secureDefault = SponsorRemoteConfig()

    public init(
        gateEnabled: Bool = true,
        gatePluginsEnabled: Bool = true,
        gateICloudSyncEnabled: Bool = true,
        gateDownloadedTracksEnabled: Bool = true,
        gateWatchAccountSyncEnabled: Bool = true,
        gateWatchLocalTransferEnabled: Bool = false,
        newUserTrialEnabled: Bool = true,
        newUserTrialDays: Int = 3,
        newUserTrialAutoStart: Bool = false,
        legacyGraceEnabled: Bool = true,
        legacyGraceDays: Int = 7,
        legacyGraceCutoffAt: Int64? = nil,
        defaultMaxDevices: Int = 3,
        offlineGraceDays: Int = 7,
        leaseRefreshIntervalHours: Int = 6,
        expiryReminderDays: Int = 3,
        showAboutSponsorEntry: Bool = false,
        showUnlockCommunityHint: Bool = true,
        communityQQGroup: String = "1136187351",
        unlockNoticeTitle: String = "",
        unlockNoticeBody: String = "",
        defaultFreeTabLibrary: Bool = true,
        pluginFeedRequireToken: Bool = false
    ) {
        self.gateEnabled = gateEnabled
        self.gatePluginsEnabled = gatePluginsEnabled
        self.gateICloudSyncEnabled = gateICloudSyncEnabled
        self.gateDownloadedTracksEnabled = gateDownloadedTracksEnabled
        self.gateWatchAccountSyncEnabled = gateWatchAccountSyncEnabled
        self.gateWatchLocalTransferEnabled = gateWatchLocalTransferEnabled
        self.newUserTrialEnabled = newUserTrialEnabled
        self.newUserTrialDays = newUserTrialDays
        self.newUserTrialAutoStart = newUserTrialAutoStart
        self.legacyGraceEnabled = legacyGraceEnabled
        self.legacyGraceDays = legacyGraceDays
        self.legacyGraceCutoffAt = legacyGraceCutoffAt
        self.defaultMaxDevices = defaultMaxDevices
        self.offlineGraceDays = offlineGraceDays
        self.leaseRefreshIntervalHours = leaseRefreshIntervalHours
        self.expiryReminderDays = expiryReminderDays
        self.showAboutSponsorEntry = showAboutSponsorEntry
        self.showUnlockCommunityHint = showUnlockCommunityHint
        self.communityQQGroup = communityQQGroup
        self.unlockNoticeTitle = unlockNoticeTitle
        self.unlockNoticeBody = unlockNoticeBody
        self.defaultFreeTabLibrary = defaultFreeTabLibrary
        self.pluginFeedRequireToken = pluginFeedRequireToken
    }

    public var legacyGraceCutoffDate: Date? {
        legacyGraceCutoffAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    enum CodingKeys: String, CodingKey {
        case gateEnabled = "gate_enabled"
        case gatePluginsEnabled = "gate_plugins_enabled"
        case gateICloudSyncEnabled = "gate_icloud_sync_enabled"
        case gateDownloadedTracksEnabled = "gate_downloaded_tracks_enabled"
        case gateWatchAccountSyncEnabled = "gate_watch_account_sync_enabled"
        case gateWatchLocalTransferEnabled = "gate_watch_local_transfer_enabled"
        case newUserTrialEnabled = "new_user_trial_enabled"
        case newUserTrialDays = "new_user_trial_days"
        case newUserTrialAutoStart = "new_user_trial_auto_start"
        case legacyGraceEnabled = "legacy_grace_enabled"
        case legacyGraceDays = "legacy_grace_days"
        case legacyGraceCutoffAt = "legacy_grace_cutoff_at"
        case defaultMaxDevices = "default_max_devices"
        case offlineGraceDays = "offline_grace_days"
        case leaseRefreshIntervalHours = "lease_refresh_interval_hours"
        case expiryReminderDays = "expiry_reminder_days"
        case showAboutSponsorEntry = "show_about_sponsor_entry"
        case showUnlockCommunityHint = "show_unlock_community_hint"
        case communityQQGroup = "community_qq_group"
        case unlockNoticeTitle = "unlock_notice_title"
        case unlockNoticeBody = "unlock_notice_body"
        case defaultFreeTabLibrary = "default_free_tab_library"
        case pluginFeedRequireToken = "plugin_feed_require_token"
    }

    public init(from decoder: Decoder) throws {
        let defaults = Self.secureDefault
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gateEnabled = try c.decodeIfPresent(Bool.self, forKey: .gateEnabled) ?? defaults.gateEnabled
        gatePluginsEnabled = try c.decodeIfPresent(Bool.self, forKey: .gatePluginsEnabled) ?? defaults.gatePluginsEnabled
        gateICloudSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .gateICloudSyncEnabled) ?? defaults.gateICloudSyncEnabled
        gateDownloadedTracksEnabled = try c.decodeIfPresent(Bool.self, forKey: .gateDownloadedTracksEnabled) ?? defaults.gateDownloadedTracksEnabled
        gateWatchAccountSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .gateWatchAccountSyncEnabled) ?? defaults.gateWatchAccountSyncEnabled
        gateWatchLocalTransferEnabled = try c.decodeIfPresent(Bool.self, forKey: .gateWatchLocalTransferEnabled) ?? defaults.gateWatchLocalTransferEnabled
        newUserTrialEnabled = try c.decodeIfPresent(Bool.self, forKey: .newUserTrialEnabled) ?? defaults.newUserTrialEnabled
        newUserTrialDays = try c.decodeIfPresent(Int.self, forKey: .newUserTrialDays) ?? defaults.newUserTrialDays
        newUserTrialAutoStart = try c.decodeIfPresent(Bool.self, forKey: .newUserTrialAutoStart) ?? defaults.newUserTrialAutoStart
        legacyGraceEnabled = try c.decodeIfPresent(Bool.self, forKey: .legacyGraceEnabled) ?? defaults.legacyGraceEnabled
        legacyGraceDays = try c.decodeIfPresent(Int.self, forKey: .legacyGraceDays) ?? defaults.legacyGraceDays
        legacyGraceCutoffAt = try SponsorTimestampCoding.decodeUnixSecondsIfPresent(from: c, forKey: .legacyGraceCutoffAt)
        defaultMaxDevices = try c.decodeIfPresent(Int.self, forKey: .defaultMaxDevices) ?? defaults.defaultMaxDevices
        offlineGraceDays = try c.decodeIfPresent(Int.self, forKey: .offlineGraceDays) ?? defaults.offlineGraceDays
        leaseRefreshIntervalHours = try c.decodeIfPresent(Int.self, forKey: .leaseRefreshIntervalHours) ?? defaults.leaseRefreshIntervalHours
        expiryReminderDays = try c.decodeIfPresent(Int.self, forKey: .expiryReminderDays) ?? defaults.expiryReminderDays
        showAboutSponsorEntry = try c.decodeIfPresent(Bool.self, forKey: .showAboutSponsorEntry) ?? defaults.showAboutSponsorEntry
        showUnlockCommunityHint = try c.decodeIfPresent(Bool.self, forKey: .showUnlockCommunityHint) ?? defaults.showUnlockCommunityHint
        communityQQGroup = try c.decodeIfPresent(String.self, forKey: .communityQQGroup) ?? defaults.communityQQGroup
        unlockNoticeTitle = try c.decodeIfPresent(String.self, forKey: .unlockNoticeTitle) ?? defaults.unlockNoticeTitle
        unlockNoticeBody = try c.decodeIfPresent(String.self, forKey: .unlockNoticeBody) ?? defaults.unlockNoticeBody
        defaultFreeTabLibrary = try c.decodeIfPresent(Bool.self, forKey: .defaultFreeTabLibrary) ?? defaults.defaultFreeTabLibrary
        pluginFeedRequireToken = try c.decodeIfPresent(Bool.self, forKey: .pluginFeedRequireToken) ?? defaults.pluginFeedRequireToken
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(gateEnabled, forKey: .gateEnabled)
        try c.encode(gatePluginsEnabled, forKey: .gatePluginsEnabled)
        try c.encode(gateICloudSyncEnabled, forKey: .gateICloudSyncEnabled)
        try c.encode(gateDownloadedTracksEnabled, forKey: .gateDownloadedTracksEnabled)
        try c.encode(gateWatchAccountSyncEnabled, forKey: .gateWatchAccountSyncEnabled)
        try c.encode(gateWatchLocalTransferEnabled, forKey: .gateWatchLocalTransferEnabled)
        try c.encode(newUserTrialEnabled, forKey: .newUserTrialEnabled)
        try c.encode(newUserTrialDays, forKey: .newUserTrialDays)
        try c.encode(newUserTrialAutoStart, forKey: .newUserTrialAutoStart)
        try c.encode(legacyGraceEnabled, forKey: .legacyGraceEnabled)
        try c.encode(legacyGraceDays, forKey: .legacyGraceDays)
        try c.encode(legacyGraceCutoffAt, forKey: .legacyGraceCutoffAt)
        try c.encode(defaultMaxDevices, forKey: .defaultMaxDevices)
        try c.encode(offlineGraceDays, forKey: .offlineGraceDays)
        try c.encode(leaseRefreshIntervalHours, forKey: .leaseRefreshIntervalHours)
        try c.encode(expiryReminderDays, forKey: .expiryReminderDays)
        try c.encode(showAboutSponsorEntry, forKey: .showAboutSponsorEntry)
        try c.encode(showUnlockCommunityHint, forKey: .showUnlockCommunityHint)
        try c.encode(communityQQGroup, forKey: .communityQQGroup)
        try c.encode(unlockNoticeTitle, forKey: .unlockNoticeTitle)
        try c.encode(unlockNoticeBody, forKey: .unlockNoticeBody)
        try c.encode(defaultFreeTabLibrary, forKey: .defaultFreeTabLibrary)
        try c.encode(pluginFeedRequireToken, forKey: .pluginFeedRequireToken)
    }
}

public struct SponsorBoundDevice: Codable, Equatable, Sendable, Identifiable {
    public var id: String { deviceID }
    public var deviceID: String
    public var deviceName: String
    public var osVersion: String
    public var appVersion: String
    public var boundAt: Date
    public var lastSeenAt: Date
    public var isCurrent: Bool

    public init(
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        boundAt: Date,
        lastSeenAt: Date,
        isCurrent: Bool = false
    ) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.osVersion = osVersion
        self.appVersion = appVersion
        self.boundAt = boundAt
        self.lastSeenAt = lastSeenAt
        self.isCurrent = isCurrent
    }

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case deviceName = "device_name"
        case osVersion = "os_version"
        case appVersion = "app_version"
        case boundAt = "bound_at"
        case lastSeenAt = "last_seen_at"
        case isCurrent = "is_current"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try c.decode(String.self, forKey: .deviceID)
        deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        osVersion = try c.decodeIfPresent(String.self, forKey: .osVersion) ?? ""
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion) ?? ""
        boundAt = try SponsorTimestampCoding.decodeDateIfPresent(from: c, forKey: .boundAt) ?? Date(timeIntervalSince1970: 0)
        lastSeenAt = try SponsorTimestampCoding.decodeDateIfPresent(from: c, forKey: .lastSeenAt) ?? Date(timeIntervalSince1970: 0)
        isCurrent = try c.decodeIfPresent(Bool.self, forKey: .isCurrent) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(deviceID, forKey: .deviceID)
        try c.encode(deviceName, forKey: .deviceName)
        try c.encode(osVersion, forKey: .osVersion)
        try c.encode(appVersion, forKey: .appVersion)
        try c.encode(Int64(boundAt.timeIntervalSince1970), forKey: .boundAt)
        try c.encode(Int64(lastSeenAt.timeIntervalSince1970), forKey: .lastSeenAt)
        try c.encode(isCurrent, forKey: .isCurrent)
    }
}

public struct SponsorLeasePayload: Codable, Equatable, Sendable {
    public let ver: Int
    public let kind: String
    public let sub: String
    public let dev: String
    public let plan: SponsorPlanType
    public let iat: Int64
    public let exp: Int64
    public let leaseExp: Int64

    enum CodingKeys: String, CodingKey {
        case ver, kind, sub, dev, plan, iat, exp
        case leaseExp = "lease_exp"
    }
}

public struct SponsorConfigPayload: Codable, Equatable, Sendable {
    public let ver: Int
    public let kind: String
    public let configVersion: Int
    public let iat: Int64
    public let config: SponsorRemoteConfig

    enum CodingKeys: String, CodingKey {
        case ver, kind, iat, config
        case configVersion = "config_version"
    }
}

public enum SponsorTokenError: LocalizedError, Equatable, Sendable {
    case missingPublicKey
    case invalidPublicKey
    case malformedToken
    case invalidBase64URL
    case invalidSignature
    case invalidPayload
    case unsupportedVersion(Int)
    case unexpectedKind(String)
    case deviceMismatch
    case configVersionRollback(current: Int, received: Int)

    public var errorDescription: String? {
        switch self {
        case .missingPublicKey: return "未配置赞助验签公钥"
        case .invalidPublicKey: return "赞助验签公钥格式无效"
        case .malformedToken: return "赞助凭证格式无效"
        case .invalidBase64URL: return "赞助凭证编码无效"
        case .invalidSignature: return "赞助凭证签名验证失败"
        case .invalidPayload: return "赞助凭证内容解析失败"
        case .unsupportedVersion(let ver): return "不支持的赞助凭证版本（\(ver)）"
        case .unexpectedKind(let kind): return "赞助凭证类型不匹配（\(kind)）"
        case .deviceMismatch: return "赞助凭证与当前设备不匹配"
        case .configVersionRollback(let current, let received):
            return "云控配置版本回滚被拒绝（当前 \(current)，收到 \(received)）"
        }
    }
}

public enum SponsorTokenVerifier {
    public static func encodeBase64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Strictly decodes unpadded Base64URL (`[A-Za-z0-9_-]`).
    public static func decodeBase64URL(_ string: String) -> Data? {
        guard !string.isEmpty else { return nil }
        for scalar in string.unicodeScalars {
            let v = scalar.value
            let isAlphaNum = (65...90).contains(v) || (97...122).contains(v) || (48...57).contains(v)
            if !isAlphaNum && v != 45 && v != 95 { // '-' or '_'
                return nil
            }
        }
        let remainder = string.count % 4
        if remainder == 1 { return nil }
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let decoded = Data(base64Encoded: base64),
              encodeBase64URL(decoded) == string else {
            return nil
        }
        return decoded
    }

    /// Accepts a 32-byte raw Ed25519 public key encoded as 64-hex, Base64URL, or standard Base64.
    public static func parseEd25519PublicKey(_ raw: String) throws -> Curve25519.Signing.PublicKey {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SponsorTokenError.missingPublicKey }

        let keyBytes: Data
        if let hex = SponsorHex.decode(trimmed), hex.count == 32 {
            keyBytes = hex
        } else if let b64url = decodeBase64URL(trimmed), b64url.count == 32 {
            keyBytes = b64url
        } else if let b64 = Data(base64Encoded: trimmed), b64.count == 32 {
            keyBytes = b64
        } else {
            throw SponsorTokenError.invalidPublicKey
        }

        do {
            return try Curve25519.Signing.PublicKey(rawRepresentation: keyBytes)
        } catch {
            throw SponsorTokenError.invalidPublicKey
        }
    }

    public static func verifyAndDecode<T: Decodable>(
        _ token: String,
        as type: T.Type,
        publicKey rawPublicKey: String?
    ) throws -> T {
        guard let rawPublicKey, !rawPublicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SponsorTokenError.missingPublicKey
        }
        let publicKey = try parseEd25519PublicKey(rawPublicKey)
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            throw SponsorTokenError.malformedToken
        }
        let payloadB64URL = String(parts[0])
        let sigB64URL = String(parts[1])

        guard let sigData = decodeBase64URL(sigB64URL), sigData.count == 64 else {
            throw SponsorTokenError.invalidBase64URL
        }
        guard publicKey.isValidSignature(sigData, for: Data(payloadB64URL.utf8)) else {
            throw SponsorTokenError.invalidSignature
        }
        guard let payloadData = decodeBase64URL(payloadB64URL) else {
            throw SponsorTokenError.invalidBase64URL
        }
        do {
            return try JSONDecoder().decode(T.self, from: payloadData)
        } catch {
            throw SponsorTokenError.invalidPayload
        }
    }

    public static func verifyLease(
        _ token: String,
        publicKey rawPublicKey: String?,
        expectedDeviceID: String?
    ) throws -> SponsorLeasePayload {
        let payload = try verifyAndDecode(token, as: SponsorLeasePayload.self, publicKey: rawPublicKey)
        guard payload.ver == 1 else { throw SponsorTokenError.unsupportedVersion(payload.ver) }
        guard payload.kind == "lease" else { throw SponsorTokenError.unexpectedKind(payload.kind) }
        guard !payload.sub.isEmpty,
              SponsorHex.isHex64(payload.dev),
              payload.iat > 0,
              payload.exp > 0,
              payload.leaseExp > 0 else {
            throw SponsorTokenError.invalidPayload
        }
        if let expectedDeviceID,
           payload.dev.lowercased() != expectedDeviceID.lowercased() {
            throw SponsorTokenError.deviceMismatch
        }
        return payload
    }

    public static func verifyConfig(
        _ token: String,
        publicKey rawPublicKey: String?,
        minConfigVersion: Int? = nil
    ) throws -> SponsorConfigPayload {
        let payload = try verifyAndDecode(token, as: SponsorConfigPayload.self, publicKey: rawPublicKey)
        guard payload.ver == 1 else { throw SponsorTokenError.unsupportedVersion(payload.ver) }
        guard payload.kind == "config" else { throw SponsorTokenError.unexpectedKind(payload.kind) }
        guard payload.configVersion >= 0, payload.iat > 0 else {
            throw SponsorTokenError.invalidPayload
        }
        if let minConfigVersion, payload.configVersion < minConfigVersion {
            throw SponsorTokenError.configVersionRollback(current: minConfigVersion, received: payload.configVersion)
        }
        return payload
    }
}

public enum SponsorAPIError: LocalizedError, Equatable, Sendable {
    case deviceLimitReached(maxDevices: Int, devices: [SponsorBoundDevice], message: String)
    case trialAlreadyClaimed
    case trialDisabled
    case invalidCode
    case rateLimited(retryAfter: Int?)
    case unauthorized(String)
    case server(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .deviceLimitReached(let maxDevices, _, let message):
            return message.isEmpty ? "已达到设备数量上限（最多 \(maxDevices) 台），请先移除旧设备" : message
        case .trialAlreadyClaimed:
            return "该账户或设备已领取过试用或过渡期"
        case .trialDisabled:
            return "新用户试用当前未开放"
        case .invalidCode:
            return "激活码无效，请核对后重试"
        case .rateLimited(let retryAfter):
            if let retryAfter, retryAfter > 0 {
                return "尝试过于频繁，请在 \(retryAfter) 秒后重试"
            }
            return "尝试过于频繁，请稍后重试"
        case .unauthorized(let message):
            return message.isEmpty ? "赞助会话已失效，请重新验证激活码" : message
        case .server(let message):
            return message.isEmpty ? "赞助服务暂时不可用，请稍后重试" : message
        case .network(let message):
            return message.isEmpty ? "网络连接失败，请稍后重试" : message
        }
    }
}

public struct SponsorSession: Codable, Equatable, Sendable {
    public let subscriberID: String
    public let sessionToken: String

    public init(subscriberID: String, sessionToken: String) {
        self.subscriberID = subscriberID
        self.sessionToken = sessionToken
    }

    enum CodingKeys: String, CodingKey {
        case subscriberID = "subscriber_id"
        case sessionToken = "session_token"
    }
}

struct SponsorCachedState: Codable, Equatable, Sendable {
    var leaseToken: String?
    var configToken: String?
    var cachedConfigVersion: Int
    var cachedConfig: SponsorRemoteConfig
    var highWaterMark: TimeInterval
    var revoked: Bool
    var subscriberID: String?
    var expiresAt: Date?
    var maxDevices: Int
    var boundDevices: [SponsorBoundDevice]
    var lastVerifiedAt: Date?
    var hasClaimedTrialLocally: Bool

    static let empty = SponsorCachedState(
        leaseToken: nil,
        configToken: nil,
        cachedConfigVersion: 0,
        cachedConfig: .secureDefault,
        highWaterMark: 0,
        revoked: false,
        subscriberID: nil,
        expiresAt: nil,
        maxDevices: SponsorRemoteConfig.secureDefault.defaultMaxDevices,
        boundDevices: [],
        lastVerifiedAt: nil,
        hasClaimedTrialLocally: false
    )
}

enum SponsorHex {
    static func encode(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(data.count * 2)
        for byte in data {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func decode(_ string: String) -> Data? {
        let bytes = Array(string.utf8)
        guard !bytes.isEmpty, bytes.count.isMultiple(of: 2) else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(bytes.count / 2)
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 65...70: return c - 55
            case 97...102: return c - 87
            default: return nil
            }
        }
        var i = 0
        while i < bytes.count {
            guard let hi = nibble(bytes[i]), let lo = nibble(bytes[i + 1]) else { return nil }
            out.append((hi << 4) | lo)
            i += 2
        }
        return Data(out)
    }

    static func isHex64(_ string: String) -> Bool {
        string.utf8.count == 64 && string.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }
}

enum SponsorTimestampCoding {
    static func decodeUnixSecondsIfPresent<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        forKey key: K
    ) throws -> Int64? {
        guard container.contains(key) else { return nil }
        if try container.decodeNil(forKey: key) { return nil }
        if let intVal = try? container.decode(Int64.self, forKey: key) {
            return intVal
        }
        if let doubleVal = try? container.decode(Double.self, forKey: key) {
            return Int64(doubleVal)
        }
        if let strVal = try? container.decode(String.self, forKey: key),
           let date = parseISO8601(strVal) {
            return Int64(date.timeIntervalSince1970)
        }
        throw DecodingError.dataCorruptedError(
            forKey: key,
            in: container,
            debugDescription: "Invalid timestamp format for \(key.stringValue)"
        )
    }

    static func decodeDateIfPresent<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        forKey key: K
    ) throws -> Date? {
        guard let unix = try decodeUnixSecondsIfPresent(from: container, forKey: key) else {
            return nil
        }
        return Date(timeIntervalSince1970: TimeInterval(unix))
    }

    private static func parseISO8601(_ string: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: string) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: string)
    }
}
