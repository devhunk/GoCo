import CryptoKit
import Foundation
import Testing
@testable import GoCoMusicKit

private final class ScriptedFeedbackTransport: FeedbackTransport, @unchecked Sendable {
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

private func response(
    for request: URLRequest,
    status: Int = 200,
    json: String
) -> (Data, URLResponse) {
    (
        Data(json.utf8),
        HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
    )
}

private func challengeJSON() -> String {
    """
    {
      "challenge_id": "challenge-token",
      "client_secret": "client-secret",
      "nonce": "challenge-nonce",
      "pow_bits": 0,
      "pow_salt": "salt",
      "expires_at": "2030-01-01T00:00:00Z"
    }
    """
}

@Suite("GoCo ticket feedback flow")
struct FeedbackTicketFlowTests {
    private let endpoint = URL(string: "https://feedback.example.test/v1/feedback")!
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func submitsStructuredTicketAndPersistsIt() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-feedback-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = ScriptedFeedbackTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/challenge") {
                return response(for: request, json: challengeJSON())
            }
            if path.hasSuffix("/issues") {
                return response(
                    for: request,
                    status: 201,
                    json: """
                    {
                      "ok": true,
                      "issue_number": 88,
                      "ticket_token": "ticket-token",
                      "status": "triage",
                      "public_url": "https://github.com/devhunk/GoCo-feedback/issues/88"
                    }
                    """
                )
            }
            throw URLError(.badURL)
        }
        let service = FeedbackService(
            endpointURL: endpoint,
            transport: transport,
            now: { fixedDate },
            identityStore: FeedbackDeviceIdentityStore(
                directory: directory.appendingPathComponent("identity")
            ),
            ticketDirectory: directory.appendingPathComponent("tickets")
        )
        let ticket = try await service.submit(
            draft: FeedbackDraft(
                category: .playback,
                title: "",
                detail: "切歌后没有声音",
                reproductionSteps: "播放一首歌后切换下一首",
                expectedBehavior: "继续播放",
                actualBehavior: "输出静音"
            ),
            includeRunLog: true,
            extraContext: ["route": "bluetooth"],
            rawLogOverride: "token=secret-value\nready"
        )

        #expect(ticket.issueNumber == 88)
        #expect(ticket.ticketToken == "ticket-token")
        #expect(ticket.title == "切歌后没有声音")
        #expect(FeedbackTicketStore.loadTickets(directory: directory.appendingPathComponent("tickets")).count == 1)

        let requests = transport.requests
        #expect(requests.count == 2)
        let challengeRequest = try #require(requests.first)
        #expect(challengeRequest.url?.path.hasSuffix("/v1/feedback/challenge") == true)
        let issueRequest = try #require(requests.last)
        #expect(issueRequest.url?.path.hasSuffix("/v1/feedback/issues") == true)
        #expect(issueRequest.value(forHTTPHeaderField: "X-GoCo-Challenge-Id") == "challenge-token")
        #expect(issueRequest.value(forHTTPHeaderField: "X-GoCo-Signature")?.count == 64)
        #expect(issueRequest.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)

        let body = try #require(issueRequest.httpBody)
        let object = try #require(
            JSONSerialization.jsonObject(with: body) as? [String: Any]
        )
        #expect(object["type"] as? String == "bug")
        #expect(object["category"] as? String == "playback")
        #expect(object["title"] as? String == "切歌后没有声音")
        #expect(object["reproduction_steps"] as? String == "播放一首歌后切换下一首")
        let logs = object["logs"] as? [String] ?? []
        #expect(logs.contains { $0.contains("secret-value") } == false)
    }

    @Test func statusRefreshMergesCommentsAndFiltersInternalLabels() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-feedback-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let ticketsDirectory = directory.appendingPathComponent("tickets")
        let ticket = FeedbackTicket(
            issueNumber: 91,
            ticketToken: "ticket-token",
            category: .syncOffline,
            title: "传表卡住",
            createdAt: fixedDate,
            lastKnownStatus: .triage,
            submittedDetail: "手表一直等待"
        )
        _ = FeedbackTicketStore.upsert(ticket, directory: ticketsDirectory)

        let transport = ScriptedFeedbackTransport { request in
            response(
                for: request,
                json: """
                {
                  "issue_number": 91,
                  "title": "传表卡住",
                  "status": "resolved",
                  "updated_at": "2026-12-28T01:02:03Z",
                  "labels": ["status/resolved", "internal/secret"],
                  "public_url": "https://github.com/devhunk/GoCo-feedback/issues/91",
                  "closed": false,
                  "comments": [
                    {
                      "id": "c1",
                      "author": "开发者",
                      "body": "已修复，请更新版本",
                      "created_at": "2026-12-28T01:00:00Z",
                      "is_developer": true
                    }
                  ],
                  "timeline_events": [
                    {
                      "id": "commit-1",
                      "type": "referenced_commit",
                      "actor": "developer",
                      "created_at": "2026-12-28T01:02:03Z",
                      "commit": {
                        "sha": "abcdef1234567890",
                        "short_sha": "abcdef1",
                        "message_headline": "修复传表状态",
                        "message": "修复传表状态",
                        "html_url": "https://github.com/devhunk/GoCo-feedback/commit/abcdef1",
                        "committed_at": "2026-12-28T01:02:03Z",
                        "verified": true
                      }
                    }
                  ]
                }
                """
            )
        }
        let service = FeedbackService(
            endpointURL: endpoint,
            transport: transport,
            now: { fixedDate },
            identityStore: FeedbackDeviceIdentityStore(
                directory: directory.appendingPathComponent("identity")
            ),
            ticketDirectory: ticketsDirectory
        )
        let snapshot = try await service.fetchStatus(ticket: ticket)

        #expect(snapshot.status == .resolved)
        #expect(snapshot.labels == ["status/resolved"])
        #expect(snapshot.comments.first?.isDeveloper == true)
        #expect(snapshot.timelineEvents.count == 2)
        let saved = try #require(
            FeedbackTicketStore.loadTickets(directory: ticketsDirectory).first
        )
        #expect(saved.lastKnownStatus == .resolved)
        #expect(saved.lastKnownDeveloperCommentID == "c1")
        #expect(saved.lastKnownReferencedCommitIDs == ["referenced-commit-1"])
        let request = try #require(transport.requests.first)
        #expect(request.url?.query?.contains("ticket_token=ticket-token") == true)
    }

    @Test func proofOfWorkProducesVerifiableDigest() throws {
        let solution = try #require(
            FeedbackProofOfWork.solve(
                method: "POST",
                path: "/v1/feedback/issues",
                timestamp: "1700000000",
                bodyHashHex: "abc123",
                challengeID: "challenge",
                powSalt: "salt",
                bits: 4,
                maxIterations: 100_000
            )
        )
        let message = [
            "POST",
            "/v1/feedback/issues",
            "1700000000",
            "abc123",
            "challenge",
            "salt",
            solution.nonce,
        ].joined(separator: "\n")
        let digest = SHA256.hash(data: Data(message.utf8))
        #expect(digest.map { String(format: "%02x", $0) }.joined() == solution.hashHex)
        #expect(((Array(digest).first ?? 1) & 0xF0) == 0)
    }

    @Test func installationIdentityIsStableAndExcludedFromBackups() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-feedback-identity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstStore = FeedbackDeviceIdentityStore(directory: directory)
        let secondStore = FeedbackDeviceIdentityStore(directory: directory)
        let first = try await firstStore.identity()
        let second = try await secondStore.identity()
        #expect(first == second)
        #expect(first.token.count == 64)
        #expect(first.deviceID.count == 64)
        let values = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test func syncSnapshotAdoptsIdentityAndTicketsOnEmptyDevice() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-feedback-sync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = FeedbackService(
            endpointURL: endpoint,
            transport: ScriptedFeedbackTransport { _ in throw URLError(.badURL) },
            identityStore: FeedbackDeviceIdentityStore(
                directory: root.appendingPathComponent("source-identity")
            ),
            ticketDirectory: root.appendingPathComponent("source-tickets")
        )
        let ticket = FeedbackTicket(
            issueNumber: 301,
            ticketToken: "ticket-token",
            category: .playback,
            title: "同步测试",
            createdAt: fixedDate,
            lastKnownStatus: .triage,
            submittedDetail: "同步到另一台设备"
        )
        _ = FeedbackTicketStore.upsert(
            ticket,
            directory: root.appendingPathComponent("source-tickets")
        )
        let sourceSnapshot = await source.makeSyncSnapshot()
        let snapshot = try #require(sourceSnapshot)

        let target = FeedbackService(
            endpointURL: endpoint,
            transport: ScriptedFeedbackTransport { _ in throw URLError(.badURL) },
            identityStore: FeedbackDeviceIdentityStore(
                directory: root.appendingPathComponent("target-identity")
            ),
            ticketDirectory: root.appendingPathComponent("target-tickets")
        )
        let appliedSnapshot = await target.applySyncSnapshot(snapshot)
        let canonical = try #require(appliedSnapshot)
        #expect(canonical.identityToken == snapshot.identityToken)
        #expect(canonical.deviceID == snapshot.deviceID)
        #expect(canonical.tickets.map(\.issueNumber) == [301])
        #expect(
            FeedbackTicketStore.loadTickets(
                directory: root.appendingPathComponent("target-tickets")
            ).map(\.issueNumber) == [301]
        )
        let adopted = try await target.makeSyncSnapshot()
        #expect(adopted?.identityToken == snapshot.identityToken)
    }

    @Test func feedbackSyncEnvelopeRoundTrips() throws {
        let snapshot = FeedbackSyncSnapshot(
            identityToken: String(repeating: "a", count: 64),
            deviceID: String(repeating: "b", count: 64),
            tickets: [
                FeedbackTicket(
                    issueNumber: 401,
                    ticketToken: "token",
                    category: .syncOffline,
                    title: "手表同步",
                    createdAt: fixedDate,
                    lastKnownStatus: .inProgress
                ),
            ],
            updatedAt: fixedDate
        )
        let data = try WatchWireEnvelope.feedbackSnapshot(snapshot).encoded()
        let decoded = try WatchWireEnvelope.decode(data)
        guard case .feedbackSnapshot(let restored) = decoded else {
            Issue.record("Expected feedback snapshot envelope")
            return
        }
        #expect(restored == snapshot)
    }
}
