import Foundation

public enum TelemetryUploadOutcome: Equatable, Sendable {
    case accepted(statusCode: Int)
    case dropped(statusCode: Int)
    case retryable(statusCode: Int?, retryAfterSeconds: TimeInterval?)
    case skipped
}

public struct TelemetryService: Sendable {
    public static let maxBatchSize = 50
    private static let maxRetryAfterSeconds: TimeInterval = 3_600

    public let endpointURL: URL
    public let signingSecret: String?
    private let transport: FeedbackTransport
    private let now: @Sendable () -> Date

    public init(
        endpointURL: URL = GoCoIdentity.telemetryEndpointURL,
        signingSecret: String? = GoCoIdentity.telemetrySigningSecret,
        transport: FeedbackTransport = URLSessionFeedbackTransport(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.endpointURL = endpointURL
        self.signingSecret = signingSecret
        self.transport = transport
        self.now = now
    }

    public func upload(payload: TelemetryBatchPayload) async -> TelemetryUploadOutcome {
        guard !payload.events.isEmpty else {
            return .accepted(statusCode: 204)
        }
        guard let signingSecret, !signingSecret.isEmpty else {
            return .skipped
        }

        let body: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            body = try encoder.encode(payload)
        } catch {
            return .dropped(statusCode: 400)
        }

        let currentDate = now()
        let timestamp = Int64(currentDate.timeIntervalSince1970)
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(String(timestamp), forHTTPHeaderField: "X-GoCo-Timestamp")
        request.setValue(
            FeedbackSigner.sign(body: body, timestamp: timestamp, secret: signingSecret),
            forHTTPHeaderField: "X-GoCo-Signature"
        )

        let response: URLResponse
        do {
            (_, response) = try await transport.send(request)
        } catch {
            return .retryable(statusCode: nil, retryAfterSeconds: nil)
        }

        guard let http = response as? HTTPURLResponse else {
            return .retryable(statusCode: nil, retryAfterSeconds: nil)
        }

        switch http.statusCode {
        case 200, 202, 204:
            return .accepted(statusCode: http.statusCode)
        case 400, 413, 422:
            return .dropped(statusCode: http.statusCode)
        default:
            return .retryable(
                statusCode: http.statusCode,
                retryAfterSeconds: Self.parseRetryAfter(from: http, now: currentDate)
            )
        }
    }

    static func parseRetryAfter(from response: HTTPURLResponse, now: Date) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }

        if let seconds = Int(raw), seconds >= 0 {
            return min(TimeInterval(seconds), maxRetryAfterSeconds)
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let targetDate = formatter.date(from: raw) {
            let delta = targetDate.timeIntervalSince(now)
            if delta >= 0 {
                return min(delta, maxRetryAfterSeconds)
            }
        }
        return nil
    }
}
