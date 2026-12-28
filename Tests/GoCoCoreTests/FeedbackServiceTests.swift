import Foundation
import Testing

@testable import GoCoMusicKit

private final class MockFeedbackTransport: FeedbackTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private let handler: @Sendable (URLRequest) throws -> (Data, URLResponse)

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, URLResponse)) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        lock.lock()
        requests.append(request)
        lock.unlock()
        return try handler(request)
    }

    var recordedRequests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

private func makeHTTPResponse(
    url: URL,
    statusCode: Int,
    headers: [String: String] = [:]
) -> HTTPURLResponse {
    HTTPURLResponse(
        url: url,
        statusCode: statusCode,
        httpVersion: "HTTP/1.1",
        headerFields: headers
    )!
}

private func makeIsolatedDefaults() -> (UserDefaults, String) {
    let suiteName = "com.iodevo.goco.tests.feedback.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    return (defaults, suiteName)
}

@Suite("GoCo feedback service")
struct FeedbackServiceTests {
    private let endpointURL = URL(string: "https://feedback.example.test/v1/feedback")!
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func logExcerptHandlesEmptyAndShortLogs() {
        let completelyEmptyResult = FeedbackLogExcerpt.extract(from: "")
        #expect(completelyEmptyResult.excerpt == nil)
        #expect(completelyEmptyResult.truncated == false)

        let emptyResult = FeedbackLogExcerpt.extract(from: "   \n\n\t ")
        #expect(emptyResult.excerpt == nil)
        #expect(emptyResult.truncated == false)

        let shortLog = "line-1 hello\nline-2 world"
        let shortResult = FeedbackLogExcerpt.extract(from: shortLog, maxBytes: 1024, maxLines: 10)
        #expect(shortResult.excerpt == shortLog)
        #expect(shortResult.truncated == false)
    }

    @Test func logExcerptTruncatesByLineLimitToTrailingLines() {
        let log = (1...6).map { "line-\($0)" }.joined(separator: "\n")
        let result = FeedbackLogExcerpt.extract(from: log, maxBytes: 1024, maxLines: 3)

        #expect(result.truncated == true)
        #expect(result.excerpt == "line-4\nline-5\nline-6")
    }

    @Test func logExcerptTruncatesByByteLimitToTrailingWholeLines() {
        let log = [
            "first-line-aaaa",
            "second-line-bbbb",
            "third-line-cccc",
            "fourth-line-dddd",
        ].joined(separator: "\n")
        // Last two lines total: 15 + 1 + 16 = 32 bytes; adding third-line would be 48 bytes.
        let result = FeedbackLogExcerpt.extract(from: log, maxBytes: 35, maxLines: 10)

        #expect(result.truncated == true)
        #expect(result.excerpt == "third-line-cccc\nfourth-line-dddd")
    }

    @Test func logExcerptAppliesRedaction() {
        let raw = """
            Authorization: Bearer secret123
            https://cdn.example.test/audio/song.flac?token=query-secret
            /Users/hunk/Music/song.flac search=周杰伦
            """
        let result = FeedbackLogExcerpt.extract(from: raw, maxBytes: 1024, maxLines: 10)

        #expect(result.truncated == false)
        let excerpt = result.excerpt ?? ""
        #expect(excerpt.contains("authorization=[redacted]"))
        #expect(excerpt.contains("https://cdn.example.test/<redacted>"))
        #expect(excerpt.contains("<local-path>"))
        #expect(excerpt.contains("search=[redacted]"))
        #expect(!excerpt.contains("secret123"))
        #expect(!excerpt.contains("query-secret"))
        #expect(!excerpt.contains("/Users/hunk"))
        #expect(!excerpt.contains("周杰伦"))
    }

    @Test func signerMatchesDeterministicHMACSHA256Vector() {
        let body = Data(#"{"message":"hello"}"#.utf8)
        let signature = FeedbackSigner.sign(
            body: body, timestamp: 1_700_000_000, secret: "test-secret")
        #expect(
            signature == "sha256=543eae34d92c82da22df2744e174c470175e5d72cec71947502699d5cb85672a")
    }

    @Test func submitRejectsEmptyAndOversizedMessages() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let transport = MockFeedbackTransport { _ in
            Issue.record("Transport should not be invoked for invalid message")
            throw URLError(.badURL)
        }
        let service = FeedbackService(
            endpointURL: endpointURL,
            signingSecret: nil,
            transport: transport,
            userDefaults: defaults,
            now: { self.fixedDate }
        )

        await #expect(throws: FeedbackSubmissionError.emptyMessage) {
            try await service.submit(
                category: .playback,
                message: "   \n\t  ",
                contact: nil,
                includeRunLog: false
            )
        }

        let tooLong = String(repeating: "a", count: FeedbackService.maxMessageLength + 1)
        await #expect(
            throws: FeedbackSubmissionError.messageTooLong(limit: FeedbackService.maxMessageLength)
        ) {
            try await service.submit(
                category: .playback,
                message: tooLong,
                contact: nil,
                includeRunLog: false
            )
        }

        #expect(transport.recordedRequests.isEmpty)
    }

    @Test func submitSendsSignedRequestWithPersistedClientIDAndDecodes201() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let responseBody = Data(
            #"{"ok":true,"issueNumber":42,"receivedAt":"2023-11-14T22:13:20Z"}"#.utf8)
        let url = endpointURL
        let transport = MockFeedbackTransport { _ in
            (responseBody, makeHTTPResponse(url: url, statusCode: 201))
        }
        let secret = "unit-test-secret"
        let service = FeedbackService(
            endpointURL: endpointURL,
            signingSecret: secret,
            transport: transport,
            userDefaults: defaults,
            now: { self.fixedDate }
        )

        let first = try await service.submit(
            category: .syncOffline,
            message: "  传表卡在 50%  ",
            contact: "  user@example.test  ",
            includeRunLog: true,
            extraContext: ["queueCount": "3"],
            rawLogOverride: "token=plain-secret\ninfo ready"
        )
        let second = try await service.submit(
            category: .suggestion,
            message: "希望支持定时关闭",
            contact: nil,
            includeRunLog: false
        )

        #expect(first.ok == true)
        #expect(first.issueNumber == 42)
        #expect(second.issueNumber == 42)

        let requests = transport.recordedRequests
        #expect(requests.count == 2)

        let req1 = requests[0]
        #expect(req1.httpMethod == "POST")
        #expect(req1.url == endpointURL)
        let body1 = try #require(req1.httpBody)

        let timestamp = Int64(fixedDate.timeIntervalSince1970)
        #expect(req1.value(forHTTPHeaderField: "X-GoCo-Timestamp") == String(timestamp))
        #expect(
            req1.value(forHTTPHeaderField: "X-GoCo-Signature")
                == FeedbackSigner.sign(body: body1, timestamp: timestamp, secret: secret)
        )

        let decoder = JSONDecoder()
        let payload1 = try decoder.decode(FeedbackSubmissionRequest.self, from: body1)
        #expect(payload1.category == FeedbackCategory.syncOffline.rawValue)
        #expect(payload1.message == "传表卡在 50%")
        #expect(payload1.contact == "user@example.test")
        #expect(!payload1.clientID.isEmpty)
        #expect(payload1.diagnostics.extra["queueCount"] == "3")
        #expect(!payload1.diagnostics.platform.isEmpty)
        #expect(payload1.runLogExcerpt?.contains("token=[redacted]") == true)
        #expect(payload1.runLogExcerpt?.contains("plain-secret") == false)
        #expect(payload1.runLogExcerpt?.contains("info ready") == true)
        #expect(payload1.runLogTruncated == false)

        let body2 = try #require(requests[1].httpBody)
        let payload2 = try decoder.decode(FeedbackSubmissionRequest.self, from: body2)
        #expect(payload2.clientID == payload1.clientID)
        #expect(payload2.contact == nil)
        #expect(payload2.runLogExcerpt == nil)
    }

    @Test func submitOmitsSignatureHeadersWhenSecretUnset() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let url = endpointURL
        let transport = MockFeedbackTransport { _ in
            (
                Data(#"{"ok":true,"issueNumber":7}"#.utf8),
                makeHTTPResponse(url: url, statusCode: 201)
            )
        }
        let service = FeedbackService(
            endpointURL: endpointURL,
            signingSecret: "   ",
            transport: transport,
            userDefaults: defaults,
            now: { self.fixedDate }
        )

        let response = try await service.submit(
            category: .other,
            message: "无签名测试",
            includeRunLog: false
        )

        #expect(response.issueNumber == 7)
        let request = try #require(transport.recordedRequests.first)
        #expect(request.value(forHTTPHeaderField: "X-GoCo-Timestamp") == nil)
        #expect(request.value(forHTTPHeaderField: "X-GoCo-Signature") == nil)
        let body = try #require(request.httpBody)
        let payload = try JSONDecoder().decode(FeedbackSubmissionRequest.self, from: body)
        #expect(payload.contact == nil)
    }

    @Test func messageComposerHandlesPromptsNoteAndOrder() {
        let ordered = ["无法播放", "播放卡顿或加载慢", "外放中断", "切歌或进度异常"]

        #expect(
            FeedbackMessageComposer.compose(
                orderedPrompts: ordered,
                selectedPrompts: ["切歌或进度异常", "无法播放"],
                note: ""
            ) == "无法播放、切歌或进度异常"
        )

        #expect(
            FeedbackMessageComposer.compose(
                orderedPrompts: ordered,
                selectedPrompts: [],
                note: "  切换蓝牙耳机后无声  "
            ) == "切换蓝牙耳机后无声"
        )

        #expect(
            FeedbackMessageComposer.compose(
                orderedPrompts: ordered,
                selectedPrompts: ["外放中断"],
                note: "  熄屏约 2 分钟后停止  "
            ) == "外放中断\n\n熄屏约 2 分钟后停止"
        )

        #expect(
            FeedbackMessageComposer.compose(
                orderedPrompts: ordered,
                selectedPrompts: [],
                note: "   \n\t  "
            ) == ""
        )
    }

    @Test func submitMapsErrorResponsesAndNetworkFailure() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let url = endpointURL

        let rateLimitService = FeedbackService(
            endpointURL: endpointURL,
            signingSecret: nil,
            transport: MockFeedbackTransport { _ in
                (
                    Data(#"{"error":"Too many requests"}"#.utf8),
                    makeHTTPResponse(url: url, statusCode: 429, headers: ["Retry-After": "120"])
                )
            },
            userDefaults: defaults,
            now: { self.fixedDate }
        )
        await #expect(throws: FeedbackSubmissionError.rateLimited(retryAfterSeconds: 120)) {
            try await rateLimitService.submit(
                category: .playback,
                message: "限流测试",
                contact: nil,
                includeRunLog: false
            )
        }

        let unavailableService = FeedbackService(
            endpointURL: endpointURL,
            signingSecret: nil,
            transport: MockFeedbackTransport { _ in
                (
                    Data(#"{"error":"Maintenance"}"#.utf8),
                    makeHTTPResponse(url: url, statusCode: 503)
                )
            },
            userDefaults: defaults,
            now: { self.fixedDate }
        )
        await #expect(throws: FeedbackSubmissionError.serviceUnavailable("Maintenance")) {
            try await unavailableService.submit(
                category: .playback,
                message: "服务不可用测试",
                contact: nil,
                includeRunLog: false
            )
        }

        let serverErrorService = FeedbackService(
            endpointURL: endpointURL,
            signingSecret: nil,
            transport: MockFeedbackTransport { _ in
                (
                    Data(#"{"error":"Upstream failed"}"#.utf8),
                    makeHTTPResponse(url: url, statusCode: 500)
                )
            },
            userDefaults: defaults,
            now: { self.fixedDate }
        )
        await #expect(
            throws: FeedbackSubmissionError.serverRejected(
                statusCode: 500, message: "Upstream failed")
        ) {
            try await serverErrorService.submit(
                category: .playback,
                message: "服务端错误测试",
                contact: nil,
                includeRunLog: false
            )
        }

        let offlineService = FeedbackService(
            endpointURL: endpointURL,
            signingSecret: nil,
            transport: MockFeedbackTransport { _ in
                throw URLError(.notConnectedToInternet)
            },
            userDefaults: defaults,
            now: { self.fixedDate }
        )
        await #expect(throws: FeedbackSubmissionError.networkUnavailable) {
            try await offlineService.submit(
                category: .playback,
                message: "断网测试",
                contact: nil,
                includeRunLog: false
            )
        }
    }
}
