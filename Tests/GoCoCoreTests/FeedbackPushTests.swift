import Foundation
import Testing

@testable import GoCoMusicKit

private final class FeedbackPushTestTransport: FeedbackTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let handler: @Sendable (URLRequest) throws -> (Data, URLResponse)

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, URLResponse)) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        lock.lock()
        recorded.append(request)
        lock.unlock()
        return try handler(request)
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}

private func feedbackPushResponse(
    for request: URLRequest,
    status: Int = 200
) -> (Data, URLResponse) {
    (
        Data("{}".utf8),
        HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
    )
}

private func feedbackPushDefaults() -> (defaults: UserDefaults, suiteName: String) {
    let suiteName = "com.iodevo.goco.tests.feedback.push.\(UUID().uuidString)"
    return (UserDefaults(suiteName: suiteName)!, suiteName)
}

private func feedbackPushDirectory() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("goco-feedback-push-tests-\(UUID().uuidString)")
}

private struct FeedbackPushRegistrationBody: Decodable {
    let token: String
    let platform: String
    let environment: String
}

@Suite("GoCo feedback push")
struct FeedbackPushTests {
    private let endpoint = URL(string: "https://feedback.example.test/v1/feedback")!

    @Test func registersPushTokenWithDeviceHeadersAndJSON() async throws {
        let directory = feedbackPushDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = feedbackPushDefaults()
        defer { defaults.defaults.removePersistentDomain(forName: defaults.suiteName) }

        let transport = FeedbackPushTestTransport { request in
            feedbackPushResponse(for: request, status: 201)
        }
        let identityStore = FeedbackDeviceIdentityStore(
            directory: directory.appendingPathComponent("identity")
        )
        let identity = try await identityStore.identity()
        let service = FeedbackService(
            endpointURL: endpoint,
            signingSecret: nil,
            transport: transport,
            userDefaults: defaults.defaults,
            identityStore: identityStore,
            ticketDirectory: directory.appendingPathComponent("tickets")
        )

        try await service.registerPushToken(
            "TOKEN-VALUE",
            platform: .ios,
            environment: .sandbox
        )

        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "POST")
        let components = try #require(
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
        )
        #expect(components.path == "/v1/push/registrations")
        #expect(components.query == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(identity.token)")
        #expect(request.value(forHTTPHeaderField: "X-GoCo-Device-ID") == identity.deviceID)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")

        let body = try #require(request.httpBody)
        let payload = try JSONDecoder().decode(FeedbackPushRegistrationBody.self, from: body)
        #expect(payload.token == "token-value")
        #expect(payload.platform == "ios")
        #expect(payload.environment == "sandbox")
    }

    @Test func unregistersPushTokenWithPlatformQueryAndDeviceHeaders() async throws {
        let directory = feedbackPushDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = feedbackPushDefaults()
        defer { defaults.defaults.removePersistentDomain(forName: defaults.suiteName) }

        let transport = FeedbackPushTestTransport { request in
            feedbackPushResponse(for: request, status: 204)
        }
        let identityStore = FeedbackDeviceIdentityStore(
            directory: directory.appendingPathComponent("identity")
        )
        let identity = try await identityStore.identity()
        let service = FeedbackService(
            endpointURL: endpoint,
            signingSecret: nil,
            transport: transport,
            userDefaults: defaults.defaults,
            identityStore: identityStore,
            ticketDirectory: directory.appendingPathComponent("tickets")
        )

        try await service.unregisterPushToken(platform: .watchos)

        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "DELETE")
        #expect(request.httpBody == nil)
        let components = try #require(
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
        )
        #expect(components.path == "/v1/push/registrations")
        #expect(components.query == "platform=watchos")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(identity.token)")
        #expect(request.value(forHTTPHeaderField: "X-GoCo-Device-ID") == identity.deviceID)
        #expect(
            FeedbackPushRequestPath.unregistration(platform: .watchos)
                == "/v1/push/registrations?platform=watchos"
        )
    }

    @Test func parsesFeedbackNotificationRoutes() {
        #expect(
            FeedbackPushNotificationRoute.issueNumber(
                from: ["route": "feedback", "issue_number": 42]
            ) == 42
        )
        #expect(
            FeedbackPushNotificationRoute.issueNumber(
                from: ["route": "FEEDBACK", "issue_number": NSNumber(value: 43)]
            ) == 43
        )
        #expect(
            FeedbackPushNotificationRoute.issueNumber(
                from: ["route": "feedback", "issue_number": "44"]
            ) == 44
        )
        #expect(
            FeedbackPushNotificationRoute.issueNumber(
                from: ["route": "plugin", "issue_number": 45]
            ) == nil
        )
        #expect(
            FeedbackPushNotificationRoute.issueNumber(
                from: ["route": "feedback", "issue_number": 0]
            ) == nil
        )
        #expect(FeedbackPushNotificationRoute.issueNumber(from: [:]) == nil)
    }

    @MainActor
    @Test func routerPersistsPendingIssueUntilConsumed() {
        let suite = feedbackPushDefaults()
        defer { suite.defaults.removePersistentDomain(forName: suite.suiteName) }

        let router = FeedbackPushRouter(defaults: suite.defaults)
        router.open(issueNumber: 77)
        #expect(router.pendingIssueNumber == 77)

        let restored = FeedbackPushRouter(defaults: suite.defaults)
        #expect(restored.pendingIssueNumber == 77)
        #expect(restored.consume() == 77)
        #expect(restored.consume() == nil)

        let empty = FeedbackPushRouter(defaults: suite.defaults)
        #expect(empty.pendingIssueNumber == nil)
    }

    @Test func remotePushSuppressesOnlyNotificationsItCovers() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let previous = FeedbackTicket(
            issueNumber: 12,
            ticketToken: "ticket-token",
            category: .playback,
            title: "播放异常",
            createdAt: date,
            lastKnownStatus: .triage
        )
        let statusChanged = FeedbackStatusSnapshot(
            issueNumber: 12,
            title: "播放异常",
            status: .inProgress,
            labels: [],
            updatedAt: date.addingTimeInterval(10),
            publicURL: nil,
            isClosed: false,
            comments: []
        )
        let resolved = FeedbackStatusSnapshot(
            issueNumber: 12,
            title: "播放异常",
            status: .resolved,
            labels: [],
            updatedAt: date.addingTimeInterval(10),
            publicURL: nil,
            isClosed: false,
            comments: []
        )
        let developerReply = FeedbackStatusSnapshot(
            issueNumber: 12,
            title: "播放异常",
            status: .triage,
            labels: [],
            updatedAt: date.addingTimeInterval(10),
            publicURL: nil,
            isClosed: false,
            comments: [
                FeedbackComment(
                    id: "comment-1",
                    author: "developer",
                    body: "已定位",
                    createdAt: date.addingTimeInterval(5),
                    isDeveloper: true
                )
            ]
        )
        let unchanged = FeedbackStatusSnapshot(
            issueNumber: 12,
            title: "播放异常",
            status: .triage,
            labels: [],
            updatedAt: date,
            publicURL: nil,
            isClosed: false,
            comments: []
        )

        #expect(
            FeedbackNotificationScheduler.shouldScheduleLocalNotification(
                remotePushActive: false,
                previous: previous,
                snapshot: statusChanged
            )
        )
        #expect(
            FeedbackNotificationScheduler.shouldScheduleLocalNotification(
                remotePushActive: true,
                previous: previous,
                snapshot: statusChanged
            )
        )
        #expect(
            !FeedbackNotificationScheduler.shouldScheduleLocalNotification(
                remotePushActive: true,
                previous: previous,
                snapshot: resolved
            )
        )
        #expect(
            !FeedbackNotificationScheduler.shouldScheduleLocalNotification(
                remotePushActive: true,
                previous: previous,
                snapshot: developerReply
            )
        )
        #expect(
            !FeedbackNotificationScheduler.shouldScheduleLocalNotification(
                remotePushActive: false,
                previous: previous,
                snapshot: unchanged
            )
        )
    }

    @MainActor
    @Test func managerMarksRemotePushActiveOnlyAfterSuccessfulUpload() async throws {
        let directory = feedbackPushDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = feedbackPushDefaults()
        defer { suite.defaults.removePersistentDomain(forName: suite.suiteName) }

        let transport = FeedbackPushTestTransport { request in
            feedbackPushResponse(for: request, status: 200)
        }
        let service = FeedbackService(
            endpointURL: endpoint,
            signingSecret: nil,
            transport: transport,
            userDefaults: suite.defaults,
            identityStore: FeedbackDeviceIdentityStore(
                directory: directory.appendingPathComponent("identity")
            ),
            ticketDirectory: directory.appendingPathComponent("tickets")
        )
        let manager = FeedbackPushManager(
            service: service,
            defaults: suite.defaults,
            platform: .ios,
            environment: .sandbox
        )

        manager.didRegisterRemoteNotifications(deviceToken: Data([0xaa, 0xbb, 0xcc, 0xdd]))
        for _ in 0..<200 where !manager.isRemotePushActive {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(manager.isRemotePushActive)
        #expect(transport.requests.count == 1)
        let uploadBody = try #require(transport.requests.first?.httpBody)
        let upload = try JSONDecoder().decode(FeedbackPushRegistrationBody.self, from: uploadBody)
        #expect(upload.token == "aabbccdd")

        await manager.unregister()
        #expect(!manager.isRemotePushActive)
        #expect(transport.requests.count == 2)
        #expect(transport.requests.last?.httpMethod == "DELETE")

        let restored = FeedbackPushManager(
            service: service,
            defaults: suite.defaults,
            platform: .ios,
            environment: .sandbox
        )
        #expect(!restored.isRemotePushActive)
        #expect(FeedbackPushManager.hexEncodedToken(Data([0x0a, 0xff])) == "0aff")
    }
}
