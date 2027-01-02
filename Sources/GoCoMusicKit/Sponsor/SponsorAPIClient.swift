import Foundation

public struct SponsorConfigResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let configToken: String
    public let config: SponsorRemoteConfig

    enum CodingKeys: String, CodingKey {
        case ok
        case configToken = "config_token"
        case config
    }
}

public struct SponsorRedeemResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let subscriberID: String
    public let sessionToken: String
    public let planType: String?
    public let expiresAt: Date?
    public let maxDevices: Int?
    public let revoked: Bool?
    public let leaseToken: String?
    public let devices: [SponsorBoundDevice]?
    public let configToken: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case subscriberID = "subscriber_id"
        case sessionToken = "session_token"
        case planType = "plan_type"
        case expiresAt = "expires_at"
        case maxDevices = "max_devices"
        case revoked
        case leaseToken = "lease_token"
        case devices
        case configToken = "config_token"
    }

    public init(
        ok: Bool,
        subscriberID: String,
        sessionToken: String,
        planType: String? = nil,
        expiresAt: Date? = nil,
        maxDevices: Int? = nil,
        revoked: Bool? = false,
        leaseToken: String? = nil,
        devices: [SponsorBoundDevice]? = nil,
        configToken: String? = nil
    ) {
        self.ok = ok
        self.subscriberID = subscriberID
        self.sessionToken = sessionToken
        self.planType = planType
        self.expiresAt = expiresAt
        self.maxDevices = maxDevices
        self.revoked = revoked
        self.leaseToken = leaseToken
        self.devices = devices
        self.configToken = configToken
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        subscriberID = try c.decode(String.self, forKey: .subscriberID)
        sessionToken = try c.decode(String.self, forKey: .sessionToken)
        planType = try c.decodeIfPresent(String.self, forKey: .planType)
        expiresAt = try SponsorTimestampCoding.decodeDateIfPresent(from: c, forKey: .expiresAt)
        maxDevices = try c.decodeIfPresent(Int.self, forKey: .maxDevices)
        revoked = try c.decodeIfPresent(Bool.self, forKey: .revoked)
        leaseToken = try c.decodeIfPresent(String.self, forKey: .leaseToken)
        devices = try c.decodeIfPresent([SponsorBoundDevice].self, forKey: .devices)
        configToken = try c.decodeIfPresent(String.self, forKey: .configToken)
    }
}

public struct SponsorRefreshResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let subscriberID: String?
    public let planType: String?
    public let expiresAt: Date?
    public let maxDevices: Int?
    public let revoked: Bool?
    public let leaseToken: String?
    public let devices: [SponsorBoundDevice]?
    public let configToken: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case subscriberID = "subscriber_id"
        case planType = "plan_type"
        case expiresAt = "expires_at"
        case maxDevices = "max_devices"
        case revoked
        case leaseToken = "lease_token"
        case devices
        case configToken = "config_token"
    }

    public init(
        ok: Bool,
        subscriberID: String? = nil,
        planType: String? = nil,
        expiresAt: Date? = nil,
        maxDevices: Int? = nil,
        revoked: Bool? = false,
        leaseToken: String? = nil,
        devices: [SponsorBoundDevice]? = nil,
        configToken: String? = nil
    ) {
        self.ok = ok
        self.subscriberID = subscriberID
        self.planType = planType
        self.expiresAt = expiresAt
        self.maxDevices = maxDevices
        self.revoked = revoked
        self.leaseToken = leaseToken
        self.devices = devices
        self.configToken = configToken
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        subscriberID = try c.decodeIfPresent(String.self, forKey: .subscriberID)
        planType = try c.decodeIfPresent(String.self, forKey: .planType)
        expiresAt = try SponsorTimestampCoding.decodeDateIfPresent(from: c, forKey: .expiresAt)
        maxDevices = try c.decodeIfPresent(Int.self, forKey: .maxDevices)
        revoked = try c.decodeIfPresent(Bool.self, forKey: .revoked)
        leaseToken = try c.decodeIfPresent(String.self, forKey: .leaseToken)
        devices = try c.decodeIfPresent([SponsorBoundDevice].self, forKey: .devices)
        configToken = try c.decodeIfPresent(String.self, forKey: .configToken)
    }
}

public struct SponsorDevicesResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let maxDevices: Int
    public let devices: [SponsorBoundDevice]

    enum CodingKeys: String, CodingKey {
        case ok
        case maxDevices = "max_devices"
        case devices
    }

    public init(ok: Bool, maxDevices: Int, devices: [SponsorBoundDevice]) {
        self.ok = ok
        self.maxDevices = maxDevices
        self.devices = devices
    }
}

public protocol SponsorAPIClientProtocol: Sendable {
    func fetchConfig(deviceID: String) async throws -> SponsorConfigResponse
    func redeem(
        code: String,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        replaceDeviceID: String?,
        sessionToken: String?
    ) async throws -> SponsorRedeemResponse
    func refresh(
        sessionToken: String,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        replaceDeviceID: String?
    ) async throws -> SponsorRefreshResponse
    func startTrial(
        sessionToken: String?,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String
    ) async throws -> SponsorRedeemResponse
    func claimLegacyGrace(
        sessionToken: String?,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        installedPluginCount: Int
    ) async throws -> SponsorRedeemResponse
    func fetchDevices(sessionToken: String, deviceID: String) async throws -> SponsorDevicesResponse
    func unbindDevice(targetDeviceID: String, sessionToken: String, deviceID: String) async throws -> SponsorDevicesResponse
}

public final class SponsorAPIClient: SponsorAPIClientProtocol, @unchecked Sendable {
    private let baseURLProvider: @Sendable () -> URL
    private let session: URLSession
    private let ownsSession: Bool

    public init(
        baseURLProvider: @escaping @Sendable () -> URL = { SponsorConfig.endpointURL },
        session: URLSession? = nil
    ) {
        self.baseURLProvider = baseURLProvider
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = SponsorConfig.defaultRequestTimeout
            config.httpCookieStorage = nil
            config.urlCache = nil
            self.session = URLSession(configuration: config)
            self.ownsSession = true
        }
    }

    deinit {
        if ownsSession {
            session.finishTasksAndInvalidate()
        }
    }

    public func fetchConfig(deviceID: String) async throws -> SponsorConfigResponse {
        try await send(path: "config", method: "GET", deviceID: deviceID, sessionToken: nil, body: nil)
    }

    public func redeem(
        code: String,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        replaceDeviceID: String?,
        sessionToken: String? = nil
    ) async throws -> SponsorRedeemResponse {
        var payload: [String: Any] = [
            "code": code,
            "device_name": deviceName,
            "os_version": osVersion,
            "app_version": appVersion,
        ]
        if let replaceDeviceID, !replaceDeviceID.isEmpty {
            payload["replace_device_id"] = replaceDeviceID
        }
        return try await send(
            path: "redeem",
            method: "POST",
            deviceID: deviceID,
            sessionToken: sessionToken,
            body: try JSONSerialization.data(withJSONObject: payload)
        )
    }

    public func refresh(
        sessionToken: String,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        replaceDeviceID: String?
    ) async throws -> SponsorRefreshResponse {
        var payload: [String: Any] = [
            "device_name": deviceName,
            "os_version": osVersion,
            "app_version": appVersion,
        ]
        if let replaceDeviceID, !replaceDeviceID.isEmpty {
            payload["replace_device_id"] = replaceDeviceID
        }
        return try await send(
            path: "refresh",
            method: "POST",
            deviceID: deviceID,
            sessionToken: sessionToken,
            body: try JSONSerialization.data(withJSONObject: payload)
        )
    }

    public func startTrial(
        sessionToken: String?,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String
    ) async throws -> SponsorRedeemResponse {
        let payload: [String: Any] = [
            "device_name": deviceName,
            "os_version": osVersion,
            "app_version": appVersion,
        ]
        return try await send(
            path: "trial/start",
            method: "POST",
            deviceID: deviceID,
            sessionToken: sessionToken,
            body: try JSONSerialization.data(withJSONObject: payload)
        )
    }

    public func claimLegacyGrace(
        sessionToken: String?,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        installedPluginCount: Int
    ) async throws -> SponsorRedeemResponse {
        let payload: [String: Any] = [
            "device_name": deviceName,
            "os_version": osVersion,
            "app_version": appVersion,
            "installed_plugin_count": max(0, installedPluginCount),
        ]
        return try await send(
            path: "trial/legacy-grace",
            method: "POST",
            deviceID: deviceID,
            sessionToken: sessionToken,
            body: try JSONSerialization.data(withJSONObject: payload)
        )
    }

    public func fetchDevices(sessionToken: String, deviceID: String) async throws -> SponsorDevicesResponse {
        try await send(path: "devices", method: "GET", deviceID: deviceID, sessionToken: sessionToken, body: nil)
    }

    public func unbindDevice(
        targetDeviceID: String,
        sessionToken: String,
        deviceID: String
    ) async throws -> SponsorDevicesResponse {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let encoded = targetDeviceID.addingPercentEncoding(withAllowedCharacters: allowed) ?? targetDeviceID
        return try await send(
            path: "devices/\(encoded)",
            method: "DELETE",
            deviceID: deviceID,
            sessionToken: sessionToken,
            body: nil
        )
    }

    private func send<T: Decodable>(
        path: String,
        method: String,
        deviceID: String,
        sessionToken: String?,
        body: Data?
    ) async throws -> T {
        let base = baseURLProvider()
        guard let url = Self.endpointURL(base: base, path: path) else {
            throw SponsorAPIError.server("赞助服务地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(deviceID, forHTTPHeaderField: SponsorConfig.deviceIDHeader)
        if let sessionToken, !sessionToken.isEmpty {
            request.setValue("Bearer \(sessionToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as CancellationError {
            throw error
        } catch {
            throw SponsorAPIError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw SponsorAPIError.network("未收到有效响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.decodeError(statusCode: http.statusCode, headers: http.allHeaderFields, data: data)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw SponsorAPIError.server("赞助服务响应解析失败")
        }
    }

    static func endpointURL(base: URL, path: String) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var basePath = components.path
        while basePath.hasSuffix("/") { basePath.removeLast() }
        let suffix = path.hasPrefix("/") ? String(path.dropFirst()) : path
        components.path = "\(basePath)/\(suffix)"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    static func decodeError(statusCode: Int, headers: [AnyHashable: Any], data: Data) -> SponsorAPIError {
        struct ErrorEnvelope: Decodable {
            var errorCode: String?
            var error: String?
            var message: String?
            var maxDevices: Int?
            var devices: [SponsorBoundDevice]?

            enum CodingKeys: String, CodingKey {
                case errorCode = "error_code"
                case error
                case message
                case maxDevices = "max_devices"
                case devices
            }
        }

        let parsed = try? JSONDecoder().decode(ErrorEnvelope.self, from: data)
        let code = parsed?.errorCode?.lowercased() ?? ""
        let message = [parsed?.error, parsed?.message]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""

        if statusCode == 409 && code == "device_limit_reached" {
            let devices = parsed?.devices ?? []
            let maxDevices = parsed?.maxDevices ?? max(1, devices.count)
            return .deviceLimitReached(maxDevices: maxDevices, devices: devices, message: message)
        }
        if statusCode == 409 && code == "trial_already_claimed" {
            return .trialAlreadyClaimed
        }
        if statusCode == 403 && code == "trial_disabled" {
            return .trialDisabled
        }
        if statusCode == 429 {
            let retryAfter = headers.first(where: {
                String(describing: $0.key).caseInsensitiveCompare("Retry-After") == .orderedSame
            }).flatMap { Int(String(describing: $0.value)) }
            return .rateLimited(retryAfter: retryAfter)
        }
        if code == "invalid_code" || code == "code_not_found" {
            return .invalidCode
        }
        if statusCode == 401 {
            return .unauthorized(message)
        }
        return .server(message.isEmpty ? "HTTP \(statusCode)" : message)
    }
}
