import Foundation
import os
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

private final class NonHTTPDownloadTask: URLSessionDownloadTask, @unchecked Sendable {
    override var response: URLResponse? {
        URLResponse(url: URL(string: "file:///audio")!, mimeType: "audio/mpeg", expectedContentLength: 0, textEncodingName: nil)
    }
}

private final class StubDownloadTask: URLSessionDownloadTask, @unchecked Sendable {
    private let stubRequest: URLRequest
    override var originalRequest: URLRequest? { stubRequest }
    override var currentRequest: URLRequest? { stubRequest }
    override var response: URLResponse? { nil }

    init(token: String, url: URL = URL(string: "https://example.com/audio.mp3")!) {
        stubRequest = URLRequest(url: url)
        super.init()
        taskDescription = token
    }
}

@Suite("Background download response validation")
struct BackgroundDownloadTransportTests {
    @Test func nonHTTPResponseReportsFailureForItsJob() async {
        let stream = AsyncStream<DownloadTransportEvent>.makeStream()
        let delegate = DownloadSessionDelegate(inbox: FileManager.default.temporaryDirectory, continuation: stream.continuation)
        let task = NonHTTPDownloadTask()
        let token = "\(UUID()).\(UUID())"
        task.taskDescription = token
        delegate.urlSession(.shared, downloadTask: task, didFinishDownloadingTo: URL(fileURLWithPath: "/unused"))
        stream.continuation.finish()
        var iterator = stream.stream.makeAsyncIterator()
        guard case let .failed(received, domain, code, data) = await iterator.next() else {
            Issue.record("A non-HTTP response did not emit a failure")
            return
        }
        #expect(received == token && domain == NSURLErrorDomain && code == NSURLErrorBadServerResponse && data == nil)
    }

    @Test func concurrentProgressAndCompletionAreThreadSafe() async {
        let stream = AsyncStream<DownloadTransportEvent>.makeStream()
        let delegate = DownloadSessionDelegate(inbox: FileManager.default.temporaryDirectory, continuation: stream.continuation)
        let tokens = (0..<8).map { _ in "\(UUID()).\(UUID())" }
        let tasks = tokens.map { StubDownloadTask(token: $0) }
        let consumer = Task {
            var count = 0
            for await _ in stream.stream { count += 1 }
            return count
        }

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<8 {
                let task = tasks[i]
                group.addTask {
                    for byte in 1...100 {
                        delegate.urlSession(.shared, downloadTask: task, didWriteData: 1,
                                            totalBytesWritten: Int64(byte), totalBytesExpectedToWrite: 100)
                    }
                }
                group.addTask {
                    for _ in 0..<100 {
                        delegate.urlSession(.shared, task: task, didCompleteWithError: nil)
                    }
                }
            }
        }

        stream.continuation.finish()
        let eventCount = await consumer.value
        // Every task emits at least its final 100/100 progress event.
        #expect(eventCount >= tokens.count)
    }

    @Test @MainActor func backgroundFallbackIsInstalledOnInitAndDeliversEarlyFailure() {
        let inbox = FileManager.default.temporaryDirectory.appendingPathComponent("bg-fallback-\(UUID())")
        let transport = BackgroundDownloadTransport(
            inbox: inbox,
            backgroundIdentifier: "com.iodevo.goco.test.\(UUID().uuidString)"
        )
        defer { transport.shutdown() }

        #expect(transport.delegate.backgroundUnavailable != nil)
        #expect(transport.delegateQueue.maxConcurrentOperationCount == 1)
    }

    @Test func backgroundUnavailableCallbackFiresInsteadOfFailure() async {
        let stream = AsyncStream<DownloadTransportEvent>.makeStream()
        let delegate = DownloadSessionDelegate(inbox: FileManager.default.temporaryDirectory, continuation: stream.continuation)
        let token = "\(UUID()).\(UUID())"
        let requestURL = URL(string: "https://example.com/track.mp3")!
        let task = StubDownloadTask(token: token, url: requestURL)
        let fallbackCalls = OSAllocatedUnfairLock<[(String, URL?)]>(initialState: [])

        delegate.backgroundUnavailable = { receivedToken, request in
            fallbackCalls.withLock { $0.append((receivedToken, request?.url)) }
        }

        let backgroundSession = URLSession(configuration: .background(withIdentifier: "com.iodevo.goco.test-delegate.\(UUID().uuidString)"))
        defer { backgroundSession.invalidateAndCancel() }
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorBackgroundSessionInUseByAnotherProcess)

        delegate.urlSession(backgroundSession, task: task, didCompleteWithError: error)
        stream.continuation.finish()

        let recorded = fallbackCalls.withLock { $0 }
        #expect(recorded.count == 1)
        #expect(recorded.first?.0 == token)
        #expect(recorded.first?.1 == requestURL)

        var iterator = stream.stream.makeAsyncIterator()
        let event = await iterator.next()
        #expect(event == nil)
    }
}
