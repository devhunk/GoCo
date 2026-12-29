import Foundation

public enum AppUpdateChannel: String, Codable, Sendable, CaseIterable {
    case appStore
    case testFlight
}

public struct AppUpdateActionLink: Equatable, Hashable, Identifiable, Sendable {
    public let channel: AppUpdateChannel
    public let url: URL

    public init(channel: AppUpdateChannel, url: URL) {
        self.channel = channel
        self.url = url
    }

    public var id: String { "\(channel.rawValue):\(url.absoluteString)" }

    public var buttonTitle: String {
        switch channel {
        case .appStore:
            return String(localized: "前往 App Store 更新")
        case .testFlight:
            return String(localized: "前往 TestFlight 更新")
        }
    }

    public var systemImage: String {
        switch channel {
        case .appStore:
            return "bag.fill"
        case .testFlight:
            return "airplane"
        }
    }
}

public struct AppReleaseInfo: Equatable, Hashable, Identifiable, Sendable {
    public static let testFlightAppURL = URL(string: "itms-beta://")!

    public let version: String
    public let tagName: String
    public let title: String?
    public let notes: String?
    public let publishedAt: Date?
    public let appStoreURL: URL?
    public let testFlightURL: URL?

    public var id: String { version }

    public init(
        version: String,
        tagName: String,
        title: String? = nil,
        notes: String? = nil,
        publishedAt: Date? = nil,
        appStoreURL: URL? = nil,
        testFlightURL: URL? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.notes = notes
        self.publishedAt = publishedAt
        self.appStoreURL = appStoreURL
        self.testFlightURL = testFlightURL
    }

    public static func validatedStoreURL(_ raw: String?, channel: AppUpdateChannel) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              let host = components.host?.lowercased(),
              !host.isEmpty,
              let url = components.url else {
            return nil
        }
        switch channel {
        case .appStore:
            guard host == "apps.apple.com" || host == "itunes.apple.com" else { return nil }
        case .testFlight:
            guard host == "testflight.apple.com" else { return nil }
        }
        return url
    }

    public func orderedActionLinks(preferredDistributionChannel: String) -> [AppUpdateActionLink] {
        let appStore = appStoreURL.map { AppUpdateActionLink(channel: .appStore, url: $0) }
        let testFlight = testFlightURL.map { AppUpdateActionLink(channel: .testFlight, url: $0) }
        if preferredDistributionChannel.lowercased() == "testflight" {
            return [testFlight, appStore].compactMap { $0 }
        }
        return [appStore, testFlight].compactMap { $0 }
    }
}

public enum AppUpdateCheckOutcome: Equatable, Sendable {
    case updateAvailable(AppReleaseInfo)
    case upToDate(currentVersion: String, latestVersion: String?)
    case failed(String)
}

public enum AppUpdateError: LocalizedError, Equatable {
    case invalidResponse
    case unavailable
    case httpStatus(Int)
    case decodingFailed

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return String(localized: "更新服务返回了无效响应")
        case .unavailable:
            return String(localized: "更新服务暂时不可用，请稍后重试")
        case .httpStatus(let code):
            return String(localized: "检查更新失败（HTTP \(code)）")
        case .decodingFailed:
            return String(localized: "无法解析更新信息，请稍后重试")
        }
    }
}

public struct AppUpdateService: Sendable {
    public let endpointURL: URL
    private let transport: FeedbackTransport
    private let userAgent: String

    public init(
        endpointURL: URL = GoCoIdentity.updateEndpointURL,
        transport: FeedbackTransport = URLSessionFeedbackTransport(),
        userAgent: String = "GoCo-App/1.0"
    ) {
        self.endpointURL = endpointURL
        self.transport = transport
        self.userAgent = userAgent
    }

    public func fetchLatestRelease() async throws -> AppReleaseInfo? {
        var request = URLRequest(
            url: endpointURL,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 12
        )
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as AppUpdateError {
            throw error
        } catch {
            throw AppUpdateError.unavailable
        }

        guard let http = response as? HTTPURLResponse else {
            throw AppUpdateError.invalidResponse
        }
        guard http.statusCode == 200 else {
            if http.statusCode == 502 || http.statusCode == 503 {
                throw AppUpdateError.unavailable
            }
            throw AppUpdateError.httpStatus(http.statusCode)
        }

        let payload: UpdateLatestResponsePayload
        do {
            payload = try JSONDecoder().decode(UpdateLatestResponsePayload.self, from: data)
        } catch {
            throw AppUpdateError.decodingFailed
        }

        guard payload.ok else {
            throw AppUpdateError.unavailable
        }
        guard payload.hasRelease else {
            return nil
        }

        guard let rawVersion = payload.version?.trimmingCharacters(in: .whitespacesAndNewlines),
              AppSemanticVersion(rawVersion) != nil else {
            throw AppUpdateError.decodingFailed
        }

        let tagName = payload.tagName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = payload.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = payload.notes?.trimmingCharacters(in: .whitespacesAndNewlines)

        return AppReleaseInfo(
            version: rawVersion,
            tagName: (tagName?.isEmpty == false ? tagName! : "v\(rawVersion)"),
            title: title?.isEmpty == false ? title : nil,
            notes: notes?.isEmpty == false ? notes : nil,
            publishedAt: parseISO8601Date(payload.publishedAt),
            appStoreURL: AppReleaseInfo.validatedStoreURL(payload.appStoreURL, channel: .appStore),
            testFlightURL: AppReleaseInfo.validatedStoreURL(payload.testFlightURL, channel: .testFlight)
        )
    }

    private func parseISO8601Date(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: trimmed) {
            return date
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: trimmed)
    }
}

private struct UpdateLatestResponsePayload: Decodable {
    let ok: Bool
    let hasRelease: Bool
    let version: String?
    let tagName: String?
    let title: String?
    let notes: String?
    let publishedAt: String?
    let appStoreURL: String?
    let testFlightURL: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case hasRelease = "has_release"
        case version
        case tagName = "tag_name"
        case title
        case notes
        case publishedAt = "published_at"
        case appStoreURL = "app_store_url"
        case testFlightURL = "testflight_url"
    }
}
