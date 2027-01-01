import Network
import XCTest
@testable import DeckHarness

/// A stream that cannot open must end in an error the player can act on,
/// never in endless buffering.
@MainActor
final class StreamFailureTests: XCTestCase {
    func testRefusedConnectionFails() async throws {
        let server = try await AnswerServer { _ in nil }
        let port = server.port
        server.stop()
        try await expectFailure(URL(string: "http://127.0.0.1:\(port)/a.mp3")!)
    }

    func testRefusedStatusFails() async throws {
        let server = try await AnswerServer { _ in .init(status: 403, type: "text/plain", body: Data("no".utf8)) }
        defer { server.stop() }
        let error = try await expectFailure(URL(string: "http://127.0.0.1:\(server.port)/a.mp3")!)
        XCTAssertTrue(error.localizedDescription.contains("403"), error.localizedDescription)
    }

    func testServerThatRefusesRangesStillPlays() async throws {
        let file = try XCTUnwrap(Bundle.module.url(forResource: "cbr", withExtension: "mp3", subdirectory: "Fixtures"))
        let audio = try Data(contentsOf: file)
        let server = try await AnswerServer { request in
            request.lowercased().contains("range:")
                ? .init(status: 416, type: "text/plain", body: Data())
                : .init(status: 200, type: "audio/mpeg", body: audio)
        }
        defer { server.stop() }
        let deck = AudioPlaybackDeck()
        deck.volume = 0
        defer { deck.clear() }
        let loaded = await deck.load(URL(string: "http://127.0.0.1:\(server.port)/a.mp3")!)
        XCTAssertTrue(loaded)
    }

    @discardableResult
    private func expectFailure(_ url: URL) async throws -> Error {
        let deck = AudioPlaybackDeck()
        deck.volume = 0
        defer { deck.clear() }
        var failures: [Error] = []
        deck.onFailure = { failures.append($0) }
        let started = Date()
        let loaded = await deck.load(url, autoplay: true)
        XCTAssertFalse(loaded)
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)
        // The service replaces the player on the first callback. A later
        // detailed error cannot correct a premature seekInterrupted.
        XCTAssertEqual(failures.count, 1)
        return try XCTUnwrap(failures.first)
    }
}

private final class AnswerServer: @unchecked Sendable {
    struct Answer {
        let status: Int
        let type: String
        let body: Data
    }

    let port: UInt16
    private let listener: NWListener

    init(_ answer: @escaping @Sendable (String) -> Answer?) async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                guard let data, let reply = answer(String(decoding: data, as: UTF8.self)) else { connection.cancel(); return }
                let head = "HTTP/1.1 \(reply.status) X\r\nContent-Type: \(reply.type)\r\nContent-Length: \(reply.body.count)\r\nServer: test\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + reply.body, isComplete: true, completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }
        self.listener = listener
        port = await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { state in
                if case .ready = state {
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                }
            }
            listener.start(queue: .global())
        }
    }

    func stop() { listener.cancel() }
}
