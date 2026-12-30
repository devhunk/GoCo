import Foundation
import Testing
@testable import GoCoMusicKit

#if canImport(JavaScriptCore)
import JavaScriptCore

private final class StubQMCRedirectOrSizeProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (HTTPURLResponse, [Data], URLRequest?))?
    private var cancelled = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let (response, chunks, redirectRequest) = handler(request)
        if let redirectRequest {
            client?.urlProtocol(self, wasRedirectedTo: redirectRequest, redirectResponse: response)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in chunks where !cancelled {
            client?.urlProtocol(self, didLoad: chunk)
        }
        if !cancelled {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        cancelled = true
    }
}

private final class RedirectCookieURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var seenRequests: [(URL, [String: String])] = []
    static let lock = NSLock()

    static func reset() {
        lock.withLock { seenRequests = [] }
    }

    static func recorded() -> [(URL, [String: String])] {
        lock.withLock { seenRequests }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let headers = request.allHTTPHeaderFields ?? [:]
        Self.lock.withLock { Self.seenRequests.append((url, headers)) }

        if url.host == "a.example", url.path == "/login" {
            let nextURL = URL(string: "https://a.example/home")!
            let response = HTTPURLResponse(
                url: url,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Location": nextURL.absoluteString,
                    "Set-Cookie": "session=abc123; Path=/",
                ]
            )!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: nextURL), redirectResponse: response)
            return
        }

        if url.host == "a.example", url.path == "/bounce" {
            let nextURL = URL(string: "https://b.example/target")!
            let response = HTTPURLResponse(
                url: url,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Location": nextURL.absoluteString,
                    "Set-Cookie": "hop=persisted; Path=/",
                ]
            )!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: nextURL), redirectResponse: response)
            return
        }

        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("ok".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func makeIsolatedSession(protocolClass: AnyClass) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [protocolClass]
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCache = nil
    return URLSession(configuration: config)
}
#endif

@Suite("P1 Plugins, Telemetry, and Feedback regressions", .serialized)
struct P1PluginsTelemetryRegressionTests {
    @Test func jsonValueStringNeverTrapsOnNonFiniteOrOutOfRangeNumbers() {
        #expect(JSONValue.number(.infinity).string == "inf")
        #expect(JSONValue.number(-.infinity).string == "-inf")
        #expect(JSONValue.number(.nan).string == "nan")
        #expect(JSONValue.number(Double(Int64.max)).string != nil)
        #expect(JSONValue.number(1e20).string != nil)
        #expect(JSONValue.number(-1e20).string != nil)
        #expect(JSONValue.number(42.0).string == "42")
        #expect(JSONValue.number(-7.0).string == "-7")
        #expect(JSONValue.number(3.5).string == "3.5")
    }

    @Test func feedbackDateCodecHandlesConcurrentEncodeAndDecode() async {
        let samples = [
            "2026-12-30T10:23:12.456Z",
            "2026-12-30T10:23:12Z",
            "2025-01-15T00:00:00.001Z",
            "2024-06-01T12:34:56Z",
        ]
        await withTaskGroup(of: Bool.self) { group in
            for worker in 0..<16 {
                group.addTask {
                    for iteration in 0..<50 {
                        let raw = samples[(worker + iteration) % samples.count]
                        guard let decoded = FeedbackDateCodec.decode(raw) else { return false }
                        let encoded = FeedbackDateCodec.encode(decoded)
                        guard let roundTripped = FeedbackDateCodec.decode(encoded) else { return false }
                        if abs(roundTripped.timeIntervalSince(decoded)) > 0.002 { return false }
                    }
                    return true
                }
            }
            for await passed in group {
                #expect(passed)
            }
        }
    }

    @Test func feedbackDistributionChannelChecksDebugBeforeReceiptAndChecksFileExistence() throws {
        #if DEBUG
        #expect(FeedbackEnvironmentCollector.distributionChannel() == "debug")
        #endif

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-p1-receipt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let missingSandbox = tempDir.appendingPathComponent("sandboxReceipt")
        let missingAppStore = tempDir.appendingPathComponent("receipt")
        #expect(FeedbackEnvironmentCollector.resolveReceiptChannel(receiptURL: nil) == "unknown")
        #expect(FeedbackEnvironmentCollector.resolveReceiptChannel(receiptURL: missingSandbox) == "unknown")
        #expect(FeedbackEnvironmentCollector.resolveReceiptChannel(receiptURL: missingAppStore) == "unknown")

        try Data("x".utf8).write(to: missingSandbox)
        try Data("x".utf8).write(to: missingAppStore)
        #expect(FeedbackEnvironmentCollector.resolveReceiptChannel(receiptURL: missingSandbox) == "testflight")
        #expect(FeedbackEnvironmentCollector.resolveReceiptChannel(receiptURL: missingAppStore) == "appstore")

        let other = tempDir.appendingPathComponent("other.dat")
        try Data("x".utf8).write(to: other)
        #expect(FeedbackEnvironmentCollector.resolveReceiptChannel(receiptURL: other) == "unknown")
    }

    #if canImport(JavaScriptCore)
    @Test func qmcAudioRejectsSSRFHostsRedirectsAndOversizedStreams() async throws {
        let pluginID = "qmc-p1-\(UUID().uuidString.lowercased())"
        defer {
            StubQMCRedirectOrSizeProtocol.handler = nil
            QMCAudio.clear(pluginID: pluginID)
        }
        let session = makeIsolatedSession(protocolClass: StubQMCRedirectOrSizeProtocol.self)

        for blocked in [
            "http://127.0.0.1/track.mflac",
            "http://localhost/track.mflac",
            "http://169.254.169.254/latest/meta-data",
            "http://[::1]/track.mflac",
            "file:///etc/passwd",
        ] {
            let url = try #require(URL(string: blocked))
            await #expect(throws: QMCAudio.Failure.self) {
                _ = try await QMCAudio.playable(url, ekey: nil, pluginID: pluginID, session: session)
            }
        }

        // Redirect hop to loopback must be blocked.
        StubQMCRedirectOrSizeProtocol.handler = { req in
            let target = URL(string: "http://127.0.0.1/internal.mflac")!
            let res = HTTPURLResponse(
                url: req.url!,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": target.absoluteString]
            )!
            return (res, [], URLRequest(url: target))
        }
        let publicURL = try #require(URL(string: "https://cdn.example/track.mflac"))
        await #expect(throws: QMCAudio.Failure.self) {
            _ = try await QMCAudio.playable(publicURL, ekey: nil, pluginID: pluginID, session: session)
        }

        // Declared Content-Length exceeding cap must fail.
        StubQMCRedirectOrSizeProtocol.handler = { req in
            let res = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "4096"]
            )!
            return (res, [Data(count: 1024)], nil)
        }
        await #expect(throws: QMCAudio.Failure.self) {
            _ = try await QMCAudio.playable(publicURL, ekey: nil, pluginID: pluginID, session: session, maxDownloadBytes: 1024)
        }

        // Chunked/unknown Content-Length stream exceeding cap must cancel and fail.
        StubQMCRedirectOrSizeProtocol.handler = { req in
            let res = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [:]
            )!
            return (res, [Data(count: 600), Data(count: 600)], nil)
        }
        await #expect(throws: QMCAudio.Failure.self) {
            _ = try await QMCAudio.playable(publicURL, ekey: nil, pluginID: pluginID, session: session, maxDownloadBytes: 1024)
        }
    }

    @Test func telemetryPluginOriginHelperClassifiesOfficialCatalogPackages() {
        #expect(
            TelemetryPluginOriginHelper.origin(
                for: .index(index: PluginIndex.builtInDefaultName, url: "https://github.com/devhunk/plugins/releases/download/v1/demo.gocoplugin")
            ) == "official"
        )
        #expect(
            TelemetryPluginOriginHelper.origin(
                for: .index(index: "Renamed Official Feed", url: "https://plugins.iodevo.com/packages/demo.gocoplugin")
            ) == "official"
        )
        #expect(
            TelemetryPluginOriginHelper.origin(
                for: .index(index: "GoCo插件源", url: PluginIndex.builtInURLString)
            ) == "official"
        )
        #expect(
            TelemetryPluginOriginHelper.origin(
                for: .index(index: "Custom Feed", url: "https://other.example.com/demo.gocoplugin")
            ) == "custom"
        )
        #expect(
            TelemetryPluginOriginHelper.origin(
                for: .url("https://plugins.iodevo.com/packages/demo.gocoplugin")
            ) == "custom"
        )
    }

    @Test func pluginRuntimeValidatesNumericArgumentsWithoutTrapping() async throws {
        #expect(try PluginRuntime.parseNonNegativeOffset(nil) == 0)
        #expect(try PluginRuntime.parseNonNegativeOffset(NSNumber(value: 0)) == 0)
        #expect(try PluginRuntime.parseNonNegativeOffset(NSNumber(value: 128)) == 128)
        for badOffset in [
            NSNumber(value: -1),
            NSNumber(value: Double.nan),
            NSNumber(value: Double.infinity),
            NSNumber(value: -Double.infinity),
            NSNumber(value: 1.5),
            NSNumber(value: 1e30),
            NSNumber(value: true),
            "10",
        ] as [Any] {
            #expect(throws: Error.self) {
                _ = try PluginRuntime.parseNonNegativeOffset(badOffset)
            }
        }

        #expect(try PluginRuntime.parseOptionalLength(nil) == -1)
        #expect(try PluginRuntime.parseOptionalLength(NSNumber(value: -1)) == -1)
        #expect(try PluginRuntime.parseOptionalLength(NSNumber(value: 0)) == 0)
        #expect(try PluginRuntime.parseOptionalLength(NSNumber(value: 4096)) == 4096)
        for badLength in [
            NSNumber(value: -2),
            NSNumber(value: Double.nan),
            NSNumber(value: Double.infinity),
            NSNumber(value: -Double.infinity),
            NSNumber(value: 2.5),
            NSNumber(value: 1e30),
            NSNumber(value: false),
            "10",
        ] as [Any] {
            #expect(throws: Error.self) {
                _ = try PluginRuntime.parseOptionalLength(badLength)
            }
        }

        // Verify JS calls reject cleanly instead of crashing the host.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-p1-rt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sampleFile = dir.appendingPathComponent("sample.bin")
        try Data("hello-world".utf8).write(to: sampleFile)

        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data("""
        {
          "coda": 1, "id": "p1-numeric-test", "name": "Numeric", "version": "1.0.0", "main": "index.js",
          "permissions": ["net"], "hosts": ["a.example"],
          "sources": [{"id":"num-src","name":"Num","requires":["playback.audio@1"]}]
        }
        """.utf8))
        try """
        module.exports.activate = function(coda) {
          coda.sources.register({
            id: 'num-src',
            capabilities: {
              'playback.audio@1': {
                async getAudioSource(args) {
                  const cases = [
                    () => coda.files.read(args.handle, 0, NaN),
                    () => coda.files.read(args.handle, -1, 4),
                    () => coda.files.read(args.handle, 0, Infinity),
                    () => coda.files.read(args.handle, 0, -2),
                    () => coda.net.upload('https://a.example/up', { file: args.handle, offset: -1 }),
                    () => coda.net.upload('https://a.example/up', { file: args.handle, length: NaN }),
                  ];
                  let rejected = 0;
                  for (const run of cases) {
                    try { await run(); } catch (e) { rejected += 1; }
                  }
                  return { url: 'https://a.example/' + rejected };
                }
              }
            }
          });
        };
        """.write(to: dir.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)

        let runtime = PluginRuntime(manifest: manifest, directory: dir, dataDirectory: dir, legacyKeys: [])
        defer { runtime.stop() }
        try await runtime.start()
        let handle = runtime.registerFile(sampleFile)
        defer { runtime.releaseFile(handle) }
        let out = try await runtime.invoke(
            source: "num-src",
            capability: "playback.audio@1",
            member: "getAudioSource",
            [.object(["handle": .string(handle)])]
        )
        #expect(out["url"]?.string == "https://a.example/6")
    }

    @Test func pluginRuntimeCapturesAndPersistsSetCookieFromRedirects() async throws {
        RedirectCookieURLProtocol.reset()
        defer { RedirectCookieURLProtocol.reset() }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-p1-cookie-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data("""
        {
          "coda": 1, "id": "p1-cookie-test", "name": "Cookie", "version": "1.0.0", "main": "index.js",
          "permissions": ["net"], "hosts": ["a.example", "b.example"],
          "sources": [{"id":"ck-src","name":"Ck","requires":["playback.audio@1"]}]
        }
        """.utf8))
        try """
        module.exports.activate = function(coda) {
          coda.sources.register({
            id: 'ck-src',
            capabilities: {
              'playback.audio@1': {
                async getAudioSource() {
                  await coda.net.fetch('https://a.example/login', { method: 'POST' });
                  await coda.net.fetch('https://a.example/bounce', {
                    method: 'GET',
                    headers: { 'Authorization': 'Bearer secret-token' }
                  });
                  return { url: 'https://a.example/done' };
                }
              }
            }
          });
        };
        """.write(to: dir.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)

        let runtime = PluginRuntime(
            manifest: manifest,
            directory: dir,
            dataDirectory: dir,
            legacyKeys: [],
            protocolClasses: [RedirectCookieURLProtocol.self]
        )
        defer { runtime.stop() }
        try await runtime.start()
        _ = try await runtime.invoke(
            source: "ck-src",
            capability: "playback.audio@1",
            member: "getAudioSource",
            []
        )

        let homeHeader = runtime.cookies.header(for: try #require(URL(string: "https://a.example/home")))
        #expect(homeHeader?.contains("session=abc123") == true)
        #expect(homeHeader?.contains("hop=persisted") == true)

        let requests = RedirectCookieURLProtocol.recorded()
        let homeReq = try #require(requests.first(where: { $0.0.path == "/home" }))
        #expect(homeReq.1["Cookie"]?.contains("session=abc123") == true)

        let targetReq = try #require(requests.first(where: { $0.0.host == "b.example" }))
        #expect(targetReq.1["Authorization"] == nil)
        #expect(targetReq.1["Cookie"] == nil)
    }
    #endif
}
