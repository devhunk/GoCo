import CryptoKit
import Foundation

public protocol FeedbackTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, URLResponse)
}

public struct URLSessionFeedbackTransport: FeedbackTransport {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        self.session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

public enum FeedbackLogExcerpt {
    public static let defaultMaxBytes = 32_768
    public static let defaultMaxLines = 260

    public static func extract(
        from rawLog: String,
        maxBytes: Int = defaultMaxBytes,
        maxLines: Int = defaultMaxLines
    ) -> (excerpt: String?, truncated: Bool) {
        let safeMaxBytes = max(1, maxBytes)
        let safeMaxLines = max(1, maxLines)

        let rawLines = rawLog
            .split(whereSeparator: \.isNewline)
            .map { GoCoLogRedactor.redact(String($0)) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        guard !rawLines.isEmpty else {
            return (nil, false)
        }

        var truncated = false
        let lineBounded: [String]
        if rawLines.count > safeMaxLines {
            lineBounded = Array(rawLines.suffix(safeMaxLines))
            truncated = true
        } else {
            lineBounded = rawLines
        }

        var selectedReversed: [String] = []
        var usedBytes = 0

        for line in lineBounded.reversed() {
            let lineBytes = line.utf8.count
            let separatorBytes = selectedReversed.isEmpty ? 0 : 1
            if usedBytes + separatorBytes + lineBytes <= safeMaxBytes {
                selectedReversed.append(line)
                usedBytes += separatorBytes + lineBytes
            } else {
                truncated = true
                if selectedReversed.isEmpty {
                    let suffix = tailUTF8(of: line, maxBytes: safeMaxBytes)
                    if !suffix.isEmpty {
                        selectedReversed.append(suffix)
                    }
                }
                break
            }
        }

        let excerpt = selectedReversed.reversed().joined(separator: "\n")
        return (excerpt.isEmpty ? nil : excerpt, truncated)
    }

    private static func tailUTF8(of text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        let bytes = Array(text.utf8)
        guard bytes.count > maxBytes else { return text }
        var start = bytes.count - maxBytes
        while start < bytes.count && (bytes[start] & 0xC0) == 0x80 {
            start += 1
        }
        return String(decoding: bytes[start...], as: UTF8.self)
    }
}

public enum FeedbackSigner {
    public static func sign(body: Data, timestamp: Int64, secret: String) -> String {
        var payload = Data("\(timestamp).".utf8)
        payload.append(body)
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: payload, using: key)
        let hex = mac.map { String(format: "%02x", $0) }.joined()
        return "sha256=\(hex)"
    }
}

public final class FeedbackService: @unchecked Sendable {
    public static let shared = FeedbackService()
    public static let maxMessageLength = 2_000
    public static let maxContactLength = 120
    private static let clientIDDefaultsKey = "feedback.anonymousClientID"

    private let endpointURL: URL
    private let signingSecret: String?
    private let transport: FeedbackTransport
    private let userDefaults: UserDefaults
    private let bundle: Bundle
    private let now: @Sendable () -> Date
    private let clientIDLock = NSLock()

    public init(
        endpointURL: URL = GoCoIdentity.feedbackEndpointURL,
        signingSecret: String? = GoCoIdentity.feedbackSigningSecret,
        transport: FeedbackTransport = URLSessionFeedbackTransport(),
        userDefaults: UserDefaults = .standard,
        bundle: Bundle = .main,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.endpointURL = endpointURL
        if let secret = signingSecret?.trimmingCharacters(in: .whitespacesAndNewlines),
           !secret.isEmpty {
            self.signingSecret = secret
        } else {
            self.signingSecret = nil
        }
        self.transport = transport
        self.userDefaults = userDefaults
        self.bundle = bundle
        self.now = now
    }

    public func submit(
        category: FeedbackCategory,
        message: String,
        contact: String? = nil,
        includeRunLog: Bool,
        extraContext: [String: String] = [:],
        rawLogOverride: String? = nil
    ) async throws -> FeedbackSubmissionResponse {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else {
            throw FeedbackSubmissionError.emptyMessage
        }
        guard trimmedMessage.count <= Self.maxMessageLength else {
            throw FeedbackSubmissionError.messageTooLong(limit: Self.maxMessageLength)
        }

        let trimmedContact = contact?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedContact: String?
        if let trimmedContact, !trimmedContact.isEmpty {
            guard trimmedContact.count <= Self.maxContactLength else {
                throw FeedbackSubmissionError.contactTooLong(limit: Self.maxContactLength)
            }
            normalizedContact = trimmedContact
        } else {
            normalizedContact = nil
        }

        let logResult: (excerpt: String?, truncated: Bool)
        if includeRunLog {
            let rawLog: String
            if let rawLogOverride {
                rawLog = rawLogOverride
            } else {
                rawLog = await GoCoRunLog.read()
            }
            logResult = FeedbackLogExcerpt.extract(from: rawLog)
        } else {
            logResult = (nil, false)
        }

        let currentDate = now()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let diagnostics = FeedbackDiagnostics.collect(bundle: bundle, extra: extraContext)
        let payload = FeedbackSubmissionRequest(
            category: category.rawValue,
            categoryTitle: category.title,
            message: trimmedMessage,
            contact: normalizedContact,
            clientID: loadOrCreateClientID(),
            diagnostics: diagnostics,
            runLogExcerpt: logResult.excerpt,
            runLogTruncated: logResult.truncated,
            submittedAt: formatter.string(from: currentDate)
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let body = try encoder.encode(payload)

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(
            "GoCo/\(diagnostics.appVersion) (\(diagnostics.platform); build \(diagnostics.appBuild))",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue(diagnostics.platform, forHTTPHeaderField: "X-GoCo-Platform")
        request.setValue(bundle.bundleIdentifier ?? GoCoIdentity.releaseBundleIdentifier, forHTTPHeaderField: "X-GoCo-Bundle")

        if let signingSecret {
            let timestamp = Int64(currentDate.timeIntervalSince1970)
            request.setValue(String(timestamp), forHTTPHeaderField: "X-GoCo-Timestamp")
            request.setValue(
                FeedbackSigner.sign(body: body, timestamp: timestamp, secret: signingSecret),
                forHTTPHeaderField: "X-GoCo-Signature"
            )
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let urlError as URLError where Self.isNetworkUnavailable(urlError) {
            GoCoRunLog.warning(.network, "反馈提交网络异常 code=\(urlError.errorCode) \(GoCoRunLog.describe(urlError))")
            throw FeedbackSubmissionError.networkUnavailable
        } catch {
            GoCoRunLog.warning(.network, "反馈提交请求失败 \(GoCoRunLog.describe(error))")
            throw FeedbackSubmissionError.networkUnavailable
        }

        guard let http = response as? HTTPURLResponse else {
            throw FeedbackSubmissionError.invalidResponse
        }

        switch http.statusCode {
        case 200, 201:
            guard let decoded = try? JSONDecoder().decode(FeedbackSubmissionResponse.self, from: data),
                  decoded.ok,
                  decoded.issueNumber > 0 else {
                throw FeedbackSubmissionError.invalidResponse
            }
            GoCoRunLog.info(.app, "反馈提交成功 issue=#\(decoded.issueNumber) category=\(category.rawValue)")
            return decoded

        case 429:
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After")
                .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            GoCoRunLog.warning(.network, "反馈提交触发限流 retryAfter=\(retryAfter.map(String.init) ?? "-")")
            throw FeedbackSubmissionError.rateLimited(retryAfterSeconds: retryAfter)

        case 503:
            let serverMessage = Self.parseErrorMessage(from: data)
            GoCoRunLog.warning(.network, "反馈服务暂不可用 status=503")
            throw FeedbackSubmissionError.serviceUnavailable(serverMessage)

        default:
            let serverMessage = Self.parseErrorMessage(from: data)
            GoCoRunLog.warning(.network, "反馈提交被拒绝 status=\(http.statusCode)")
            throw FeedbackSubmissionError.serverRejected(statusCode: http.statusCode, message: serverMessage)
        }
    }

    private func loadOrCreateClientID() -> String {
        clientIDLock.lock()
        defer { clientIDLock.unlock() }
        if let existing = userDefaults.string(forKey: Self.clientIDDefaultsKey),
           !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString.lowercased()
        userDefaults.set(generated, forKey: Self.clientIDDefaultsKey)
        return generated
    }

    private static func isNetworkUnavailable(_ error: URLError) -> Bool {
        switch error.code {
        case .notConnectedToInternet,
             .networkConnectionLost,
             .timedOut,
             .cannotFindHost,
             .cannotConnectToHost,
             .dnsLookupFailed,
             .dataNotAllowed,
             .internationalRoamingOff:
            return true
        default:
            return false
        }
    }

    private static func parseErrorMessage(from data: Data) -> String {
        struct ErrorEnvelope: Decodable {
            let error: String?
            let message: String?
        }
        guard let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) else {
            return ""
        }
        return (envelope.error ?? envelope.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
