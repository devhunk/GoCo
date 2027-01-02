import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Watch Networking Configuration")
struct WatchNetworkingConfigurationTests {

    private final class DummyStubProtocol: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { false }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {}
        override func stopLoading() {}
    }

    @Test("watchOS policy enables waitsForConnectivity, bounds resource timeout, and disables caches")
    func watchOSPolicyConfiguresConnectivityAndPrivacy() {
        let config = GoCoURLSession.makeEphemeralConfiguration(
            requestTimeout: 18,
            resourceTimeout: 30,
            forceWatchOSPolicy: true
        )
        #expect(config.waitsForConnectivity == true)
        #expect(config.timeoutIntervalForRequest == 18)
        #expect(config.timeoutIntervalForResource == 30)
        #expect(config.allowsCellularAccess == true)
        #expect(config.allowsExpensiveNetworkAccess == true)
        #expect(config.allowsConstrainedNetworkAccess == true)
        #expect(config.urlCache == nil)
        #expect(config.httpCookieStorage == nil)
        #expect(config.urlCredentialStorage == nil)
        #expect(config.httpShouldSetCookies == false)
        #expect(config.httpCookieAcceptPolicy == .never)
    }

    @Test("watchOS policy does not force waitsForConnectivity when custom URLProtocol stubs are present")
    func watchOSPolicySkipsWaitsForConnectivityForStubbedProtocols() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DummyStubProtocol.self]
        config.waitsForConnectivity = false

        #expect(GoCoURLSession.hasCustomProtocolClasses(config) == true)
        GoCoURLSession.applyWatchConnectivityPolicy(
            to: config,
            resourceTimeout: 25,
            forceWatchOSPolicy: true
        )
        #expect(config.waitsForConnectivity == false)
        #expect(config.timeoutIntervalForResource == 25)
    }

    @Test("default URLSessionConfiguration has no custom protocol classes")
    func defaultConfigurationNotTreatedAsCustomProtocol() {
        let config = URLSessionConfiguration.default
        #expect(GoCoURLSession.hasCustomProtocolClasses(config) == false)

        GoCoURLSession.applyWatchConnectivityPolicy(
            to: config,
            resourceTimeout: 30,
            forceWatchOSPolicy: true
        )
        #expect(config.waitsForConnectivity == true)
        #expect(config.timeoutIntervalForResource == 30)
    }

    @Test("watchOS policy preserves tighter caller-specified resource timeout")
    func watchOSPolicyPreservesTighterTimeout() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForResource = 12

        GoCoURLSession.applyWatchConnectivityPolicy(
            to: config,
            resourceTimeout: 30,
            forceWatchOSPolicy: true
        )
        #expect(config.timeoutIntervalForResource == 12)
    }

    private struct FailingTransport: FeedbackTransport {
        func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
            throw URLError(.notConnectedToInternet)
        }
    }

    @Test("FeedbackService.refreshAllTicketsReportingError returns network error instead of swallowing silently")
    func feedbackRefreshReportsNetworkError() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-feedback-refresh-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let now = Date()
        let ticket = FeedbackTicket(
            issueNumber: 42,
            ticketToken: "token-42",
            category: .playback,
            title: "Test ticket",
            createdAt: now,
            lastKnownStatus: .triage,
            lastCheckedAt: now,
            lastKnownUpdatedAt: now
        )
        _ = FeedbackTicketStore.upsert(ticket, directory: tempDir)

        let identityStore = FeedbackDeviceIdentityStore(directory: tempDir.appendingPathComponent("id", isDirectory: true))
        let service = FeedbackService(
            endpointURL: URL(string: "https://feedback.goco.iodevo.com/v1/feedback")!,
            transport: FailingTransport(),
            identityStore: identityStore,
            ticketDirectory: tempDir
        )

        let error = await service.refreshAllTicketsReportingError()
        #expect(error as? FeedbackSubmissionError == .networkUnavailable)
    }
}
