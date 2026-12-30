import Compression
import Foundation
import Testing

@testable import GoCoMusicKit

@Suite("P1 API and unblock regressions")
struct P1ApiUnblockRegressionTests {
    // MARK: - Helpers

    private static func flacHeader(sampleRate: UInt64, bitDepth: Int) -> Data {
        let info = (sampleRate << 44) | (UInt64(2 - 1) << 41)
            | (UInt64(bitDepth - 1) << 36)
        var header = Data("fLaC".utf8)
        header.append(contentsOf: [0, 0, 0, 34])
        header.append(Data(repeating: 0, count: 10))
        for shift in stride(from: 56, through: 0, by: -8) {
            header.append(UInt8((info >> UInt64(shift)) & 0xFF))
        }
        header.append(Data(repeating: 0, count: 16))
        return header
    }

    private static func id3v2Tag(bodySize: Int, includeFooter: Bool) -> Data {
        var data = Data("ID3".utf8)
        data.append(contentsOf: [
            4, 0,
            includeFooter ? 0x10 : 0x00,
            UInt8((bodySize >> 21) & 0x7F),
            UInt8((bodySize >> 14) & 0x7F),
            UInt8((bodySize >> 7) & 0x7F),
            UInt8(bodySize & 0x7F),
        ])
        data.append(Data(count: bodySize))
        if includeFooter {
            data.append(Data("3DI".utf8))
            data.append(contentsOf: [4, 0, 0x10, 0, 0, 0, 0])
        }
        return data
    }

    private static func rawDeflate(_ input: Data) -> Data? {
        let capacity = max(input.count + 1024, 4096)
        var output = Data(count: capacity)
        let encoded = output.withUnsafeMutableBytes { out in
            input.withUnsafeBytes { inp in
                guard let outBase = out.bindMemory(to: UInt8.self).baseAddress,
                      let inBase = inp.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(outBase, capacity, inBase, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard encoded > 0 else { return nil }
        output.removeSubrange(encoded..<capacity)
        return output
    }

    private final class AsyncGate: @unchecked Sendable {
        private let lock = NSLock()
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            await withCheckedContinuation { continuation in
                lock.lock()
                if opened {
                    lock.unlock()
                    continuation.resume()
                } else {
                    waiters.append(continuation)
                    lock.unlock()
                }
            }
        }

        func open() {
            lock.lock()
            opened = true
            let toResume = waiters
            waiters.removeAll()
            lock.unlock()
            toResume.forEach { $0.resume() }
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func increment() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }

        func get() -> Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    // MARK: - 1. NeteaseAPI.lyric uses usesNativeNetease

    @Test func lyricRoutingRespectsUsesNativeNetease() {
        #expect(!MusicProvider.qq.usesNativeNetease)
        #expect(!MusicProvider.kugou.usesNativeNetease)
        #expect(!MusicProvider.bilibili.usesNativeNetease)
        // Guard against regressing back to `!usesNativeClient` in `NeteaseAPI.lyric(id:)`.
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/GoCoMusicKit/API/NeteaseAPI.swift")
        if let source = try? String(contentsOf: file, encoding: .utf8),
           let range = source.range(of: "public static func lyric(id: Int") {
            let snippet = String(source[range.lowerBound...].prefix(600))
            #expect(snippet.contains("!MusicProviderContext.shared.current.usesNativeNetease"))
            #expect(!snippet.contains("!MusicProviderContext.shared.current.usesNativeClient"))
        }
    }

    // MARK: - 2. BilibiliMusicAPI.qualityOptions resolves cid when nil

    private final class BilibiliQualityProtocol: URLProtocol, @unchecked Sendable {
        private static let lock = NSLock()
        private static var seenCIDs: [String] = []

        static func reset() {
            lock.withLock { seenCIDs.removeAll() }
        }

        static func recordedCIDs() -> [String] {
            lock.withLock { seenCIDs }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            let url = request.url!
            let path = url.path
            let payload: [String: Any]
            if path == "/x/web-interface/view" {
                payload = [
                    "code": 0,
                    "data": [
                        "aid": 111,
                        "cid": 98765,
                        "duration": 180,
                        "pages": [
                            ["cid": 98765, "duration": 180],
                        ],
                    ],
                ]
            } else if path == "/x/web-interface/nav" {
                payload = [
                    "code": 0,
                    "data": [
                        "isLogin": false,
                        "wbi_img": [
                            "img_url": "https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png",
                            "sub_url": "https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png",
                        ],
                    ],
                ]
            } else if path == "/x/player/wbi/playurl" || path == "/x/player/playurl" {
                if let cid = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "cid" })?.value {
                    Self.lock.withLock { Self.seenCIDs.append(cid) }
                }
                payload = [
                    "code": 0,
                    "data": [
                        "dash": [
                            "audio": [
                                [
                                    "id": 30280,
                                    "bandwidth": 192_000,
                                    "mimeType": "audio/mp4",
                                    "baseUrl": "https://upos-sz-mirrorcos.bilivideo.com/192.m4s",
                                ],
                                [
                                    "id": 30251,
                                    "bandwidth": 900_000,
                                    "mimeType": "audio/flac",
                                    "baseUrl": "https://upos-sz-mirrorcos.bilivideo.com/flac.m4s",
                                ],
                            ],
                        ],
                    ],
                ]
            } else {
                payload = ["code": 0, "data": [:]]
            }
            let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    @Test @MainActor func bilibiliQualityOptionsResolvesMissingCID() async throws {
        BilibiliQualityProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BilibiliQualityProtocol.self]
        let api = BilibiliMusicAPI(configuration: config, persistsSession: false)
        let ref = BilibiliTrackReference(bvid: "BV1xx411c7mD", aid: nil, cid: nil, page: 1)
        let options = try await api.qualityOptions(ref)
        #expect(BilibiliQualityProtocol.recordedCIDs() == ["98765"])
        #expect(options.map(\.quality).contains(.exhigh))
        #expect(options.map(\.quality).contains(.lossless))
    }

    // MARK: - 3. QualityRace keeps racing after windowEnded when best == nil

    @Test func qualityRaceWaitsForFirstCandidateAfterWindowEndsWhenBestIsNil() async {
        let first: @Sendable () async -> QualityRace.Answer<String> = {
            try? await Task.sleep(nanoseconds: 140_000_000)
            return .found("late-standard", quality: .standard)
        }
        let second: @Sendable () async -> QualityRace.Answer<String> = {
            try? await Task.sleep(nanoseconds: 120_000_000_000)
            return .found("very-late-hires", quality: .hires)
        }
        let result = await QualityRace.run([first, second], wanted: .hires, window: 0.04)
        #expect(result.winner == 0)
    }

    @Test func qualityRaceRespectsOverallTimeoutWhenNoCandidateArrives() async {
        let clock = ContinuousClock()
        let start = clock.now
        let hang: @Sendable () async -> QualityRace.Answer<String> = {
            try? await Task.sleep(nanoseconds: 120_000_000_000)
            return .found("hang", quality: .hires)
        }
        let result = await QualityRace.run([hang], wanted: .hires, window: 0.03, timeout: 0.12)
        #expect(result.winner == nil)
        #expect(start.duration(to: clock.now) < .seconds(15))
    }

    // MARK: - 4. ID3v2-prefixed FLAC/Hi-Res detection in AudioContainer, AudioQualityCheck, QQMusicAPI

    @Test func id3v2WithSynchsafeSizeAndFooterSkipsToFlacHiRes() {
        let tag = Self.id3v2Tag(bodySize: 300, includeFooter: true) // 10 + 300 + 10 = 320
        let flac = Self.flacHeader(sampleRate: 96_000, bitDepth: 24)
        let combined = tag + flac
        #expect(AudioContainer.id3End([UInt8](combined)) == 320)
        #expect(AudioContainer.sniff(combined) == .flac)
        #expect(AudioQualityCheck.tier(header: combined, mimeType: "audio/flac") == .hires)

        // Truncated inside the ID3v2 tag must not be misclassified as `.standard`.
        let truncated = Data(combined.prefix(42))
        #expect(AudioQualityCheck.tier(header: truncated, mimeType: "audio/flac") == nil)
        #expect(AudioQualityCheck.tier(header: truncated, mimeType: nil) == nil)
        #expect(AudioQualityCheck.tier(header: truncated, mimeType: "audio/mpeg") == .standard)

        // Non-synchsafe size byte (>= 0x80) is rejected.
        var bad = Data("ID3".utf8)
        bad.append(contentsOf: [4, 0, 0, 0x80, 0, 0, 10])
        #expect(AudioContainer.id3End([UInt8](bad)) == nil)
    }

    private final class RangeAudioProtocol: URLProtocol, @unchecked Sendable {
        static let payload: Data = {
            let tag = id3v2Tag(bodySize: 3000, includeFooter: true) // 3020 bytes
            let flac = flacHeader(sampleRate: 96_000, bitDepth: 24)
            return tag + flac + Data(count: 256)
        }()

        private static let lock = NSLock()
        private static var ranges: [String] = []
        private static var vkeyBRs: [String] = []

        static func reset() {
            lock.withLock {
                ranges.removeAll()
                vkeyBRs.removeAll()
            }
        }

        static func recordedRanges() -> [String] { lock.withLock { ranges } }
        static func recordedVkeyBRs() -> [String] { lock.withLock { vkeyBRs } }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            let url = request.url!
            if url.host == "u.y.qq.com" {
                if request.httpMethod == "POST" {
                    let body = try! JSONSerialization.data(withJSONObject: [
                        "songinfo": ["code": 0, "data": ["track_info": [
                            "interval": 200,
                            "file": ["media_mid": "ID3FLAC", "size_hires": 50_000_000, "size_flac": 30_000_000],
                        ]]],
                    ])
                    respond(status: 200, contentType: "application/json", data: body)
                    return
                }
                let dataParam = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "data" })?.value ?? ""
                let json = (try? JSONSerialization.jsonObject(with: Data(dataParam.utf8))) as? [String: Any]
                let filenames = ((json?["req_0"] as? [String: Any])?["param"] as? [String: Any])?["filename"] as? [String] ?? []
                let br = String(filenames.first?.prefix(4) ?? "")
                Self.lock.withLock { Self.vkeyBRs.append(br) }
                let infos = filenames.map { ["filename": $0, "result": 0, "purl": "\($0)?vkey=ok"] }
                let body = try! JSONSerialization.data(withJSONObject: [
                    "req_0": ["code": 0, "data": [
                        "uin": "1",
                        "midurlinfo": infos,
                        "sip": ["https://good-id3.stream.qqmusic.qq.com/"],
                    ]],
                ])
                respond(status: 200, contentType: "application/json", data: body)
                return
            }

            let rangeHeader = request.value(forHTTPHeaderField: "Range") ?? ""
            Self.lock.withLock { Self.ranges.append(rangeHeader) }
            if rangeHeader.hasPrefix("bytes="),
               let parts = rangeHeader.dropFirst("bytes=".count).split(separator: "-") as [Substring]?,
               parts.count == 2,
               let start = Int(parts[0]),
               let end = Int(parts[1]),
               start < Self.payload.count {
                let clampedEnd = min(end, Self.payload.count - 1)
                let slice = Self.payload[start...clampedEnd]
                respond(status: 206, contentType: "audio/flac", data: Data(slice))
            } else {
                respond(status: 200, contentType: "audio/flac", data: Self.payload)
            }
        }

        private func respond(status: Int, contentType: String, data: Data) {
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": contentType])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    @Test func remoteTierAndQQMusicKeepID3v2PrefixedHiResFlac() async throws {
        RangeAudioProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RangeAudioProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let tier = await AudioQualityCheck.remoteTier(
            url: "https://good-id3.stream.qqmusic.qq.com/RS01ID3FLAC.flac",
            session: session
        )
        #expect(tier == .hires)
        #expect(RangeAudioProtocol.recordedRanges().contains("bytes=3020-3061"))

        RangeAudioProtocol.reset()
        let api = QQMusicAPI(configuration: config, authentication: QQMusicAuth(persistsSession: false))
        let result = try #require(try await api.songURLResult(songmid: "ID3FLAC01", mediaMid: "ID3FLAC", quality: .hires))
        #expect(result.br == "RS01")
        #expect(result.quality == .hires)
        #expect(RangeAudioProtocol.recordedVkeyBRs() == ["RS01"])
    }

    // MARK: - 5. UnblockSessionPool.kugouAPI auth isolation

    @Test @MainActor func unblockSessionPoolIsolatesKugouAuth() {
        let pool = UnblockSessionPool()
        let sharedBefore = KugouMusicAuth.shared.exportedCredentials
        pool.credentialsProvider = { provider in
            provider == .kugou ? ["userid": "424242", "token": "isolated-token"] : nil
        }
        let apiWithCreds = pool.kugouAPI()
        let authWithCreds = Mirror(reflecting: apiWithCreds).children.first { $0.label == "authentication" }?.value as? KugouMusicAuth
        #expect(authWithCreds != nil)
        #expect(authWithCreds !== KugouMusicAuth.shared)
        #expect(authWithCreds?.userId == "424242")
        authWithCreds?.saveDeviceDFID("isolated-dfid")
        #expect(KugouMusicAuth.shared.exportedCredentials == sharedBefore)

        pool.credentialsProvider = { _ in nil }
        let anonAPI = pool.kugouAPI()
        let anonAuth = Mirror(reflecting: anonAPI).children.first { $0.label == "authentication" }?.value as? KugouMusicAuth
        #expect(anonAuth != nil)
        #expect(anonAuth !== KugouMusicAuth.shared)
        #expect(anonAuth?.isLoggedIn == false)
    }

    // MARK: - 6. ProviderSongSource.builtIn / isBuiltIn derives from MusicProvider

    @Test func providerSongSourceBuiltInMatchesMusicProvider() {
        #expect(ProviderSongSource.builtIn == MusicProvider.builtIn.map(ProviderSongSource.init(provider:)))
        for source in [ProviderSongSource.netease, .qq, .kugou, .qishui, .bilibili, .bodian] {
            #expect(source.isBuiltIn == source.musicProvider.isBuiltIn)
        }
    }

    // MARK: - 7. CustomSourceStore + LXScriptRuntime prompt cancellation

    #if canImport(JavaScriptCore)
    @Test @MainActor func customSourceCancellationDoesNotWaitFullTimeout() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("p1-custom-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let hangingScript = """
        /** @name 挂起音源 */
        const { EVENT_NAMES, on } = globalThis.lx
        on(EVENT_NAMES.request, () => new Promise(() => {}))
        """
        // Write sources.json directly so initial load does not block before the test starts.
        let source = CustomSource(
            id: "hang-id",
            name: "挂起音源",
            summary: "",
            version: "1.0",
            author: "",
            homepage: "",
            script: hangingScript,
            sourceURL: nil,
            isEnabled: true,
            importedAt: Date(),
            capabilities: ["wy": ["128k"]]
        )
        try JSONEncoder().encode([source]).write(to: file)
        let freshStore = CustomSourceStore(fileURL: file, loadsPersisted: true)
        let query = UnblockQuery(origin: .netease, title: "歌", artists: ["人"], album: "", durationMS: 1000, neteaseID: 1)

        let task = Task {
            try await CustomUnblockSource().resolve(query, quality: .standard, store: freshStore)
        }
        // Wait until the hanging script actually enters `.loading` before cancelling.
        for _ in 0..<100 where freshStore.statuses[source.id] != .loading {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(freshStore.statuses[source.id] == .loading)

        let clock = ContinuousClock()
        let start = clock.now
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(start.duration(to: clock.now) < .seconds(2))
        for _ in 0..<100 where freshStore.statuses[source.id] != .idle {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(freshStore.statuses[source.id] == .idle)
    }

    @Test @MainActor func cancellingOneSharedLoadWaiterDoesNotCancelOther() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("p1-custom-shared-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let script = """
        /** @name 慢速音源 */
        const { EVENT_NAMES, on } = globalThis.lx
        on(EVENT_NAMES.request, () => new Promise(() => {}))
        """
        let source = CustomSource(
            id: "slow-id",
            name: "慢速音源",
            summary: "",
            version: "1.0",
            author: "",
            homepage: "",
            script: script,
            sourceURL: nil,
            isEnabled: true,
            importedAt: Date(),
            capabilities: nil
        )
        try JSONEncoder().encode([source]).write(to: file)
        let store = CustomSourceStore(fileURL: file, loadsPersisted: true)

        let waiter1 = Task { try await store.runtime(for: source.id).1 }
        for _ in 0..<500 where store.statuses[source.id] != .loading {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(store.statuses[source.id] == .loading)

        var waiter2Started = false
        let waiter2 = Task {
            waiter2Started = true
            return try await store.runtime(for: source.id).1
        }
        for _ in 0..<100 where !waiter2Started {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(waiter2Started)
        waiter1.cancel()

        do {
            _ = try await waiter1.value
            Issue.record("Expected waiter1 CancellationError")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Unexpected waiter1 error: \(error)")
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
        #expect(store.statuses[source.id] == .loading)

        waiter2.cancel()
        do {
            _ = try await waiter2.value
            Issue.record("Expected waiter2 CancellationError")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Unexpected waiter2 error: \(error)")
        }
        for _ in 0..<100 where store.statuses[source.id] != .idle {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(store.statuses[source.id] == .idle)
    }
    #endif

    // MARK: - 8. BilibiliDanmakuCodec.inflate handles feeds >= 256 KB

    @Test func danmakuInflateDecodesFeedsOver256KBWithoutTruncation() throws {
        var xml = "<i>"
        let count = 4500
        for i in 0..<count {
            xml += "<d p=\"\(i).0,1,25,16777215,1700000000,0,user\(i),\(i)\">第\(i)条超长弹幕内容用于超过256KB压缩解压缓冲区测试</d>"
        }
        xml += "</i>"
        let raw = Data(xml.utf8)
        #expect(raw.count > 300 * 1024)
        let compressed = try #require(Self.rawDeflate(raw))
        let inflated = try #require(BilibiliDanmakuCodec.inflate(compressed))
        #expect(inflated == raw)
        let decoded = BilibiliDanmakuCodec.decode(compressed)
        #expect(decoded.count == count)
        #expect(decoded.last?.text.contains("第\(count - 1)条") == true)

        #expect(BilibiliDanmakuCodec.inflate(compressed, maxOutputBytes: 1024) == nil)
        #expect(BilibiliDanmakuCodec.inflate(Data([0xFF, 0xFF, 0xFF])) == nil)
    }

    // MARK: - 9. QQMusicAuth & QQMusicCollectionTransport invalidate URLSession on deinit

    @Test func qqSessionsInvalidateOnDeinit() async {
        var capturedAuthSession: URLSession?
        var capturedTransportSession: URLSession?
        weak var weakAuth: QQMusicAuth?
        weak var weakTransport: QQMusicCollectionTransport?
        weak var weakAuthDelegate: AnyObject?
        weak var weakTransportDelegate: AnyObject?

        do {
            let config = URLSessionConfiguration.ephemeral
            let auth = QQMusicAuth(persistsSession: false, configuration: config)
            weakAuth = auth
            let authSession = Mirror(reflecting: auth).children.first { $0.label == "session" }?.value as? URLSession
            capturedAuthSession = authSession
            weakAuthDelegate = authSession?.delegate

            let transport = QQMusicCollectionTransport(configuration: .ephemeral, persistDevice: false)
            weakTransport = transport
            let transportSession = Mirror(reflecting: transport).children.first { $0.label == "session" }?.value as? URLSession
            capturedTransportSession = transportSession
            weakTransportDelegate = transportSession?.delegate
        }

        #expect(weakAuth == nil)
        #expect(weakTransport == nil)
        #expect(capturedAuthSession != nil)
        #expect(capturedTransportSession != nil)

        // URLSession releases its strong delegate asynchronously when invalidated in deinit.
        for _ in 0..<100 where weakAuthDelegate != nil || weakTransportDelegate != nil {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(weakAuthDelegate == nil)
        #expect(weakTransportDelegate == nil)
        _ = (capturedAuthSession, capturedTransportSession)
    }

    // MARK: - 10. QQMusicPlaybackCache generation counter & inFlight clearing

    @Test func playbackCacheRemoveAllPreventsStaleInFlightRepopulation() async throws {
        let cache = QQMusicPlaybackCache<String>()
        let staleStarted = AsyncGate()
        let releaseStale = AsyncGate()
        let calls = Counter()

        let staleTask = Task {
            try await cache.value(for: "k", ttl: { _ in 60 }) {
                _ = calls.increment()
                staleStarted.open()
                await releaseStale.wait()
                return "expired-url"
            }
        }
        await staleStarted.wait()

        await cache.removeAll()

        let fresh = try await cache.value(for: "k", ttl: { _ in 60 }) {
            _ = calls.increment()
            return "fresh-url"
        }
        #expect(fresh == "fresh-url")
        #expect(calls.get() == 2)

        releaseStale.open()
        let staleResult = try await staleTask.value
        #expect(staleResult == "expired-url")

        let cached = try await cache.value(for: "k", ttl: { _ in 60 }) {
            _ = calls.increment()
            return "unexpected-third-load"
        }
        #expect(cached == "fresh-url")
        #expect(calls.get() == 2)
    }

    @Test func playbackCacheSynchronousInvalidateDropsInFlightAndEntries() async throws {
        let cache = QQMusicPlaybackCache<String>()
        let staleStarted = AsyncGate()
        let releaseStale = AsyncGate()
        let calls = Counter()

        let staleTask = Task {
            try await cache.value(for: "k", ttl: { _ in 60 }) {
                _ = calls.increment()
                staleStarted.open()
                await releaseStale.wait()
                return "old"
            }
        }
        await staleStarted.wait()

        cache.invalidate()

        let fresh = try await cache.value(for: "k", ttl: { _ in 60 }) {
            _ = calls.increment()
            return "new"
        }
        #expect(fresh == "new")
        releaseStale.open()
        _ = try await staleTask.value

        let cached = try await cache.value(for: "k", ttl: { _ in 60 }) {
            _ = calls.increment()
            return "third"
        }
        #expect(cached == "new")
        #expect(calls.get() == 2)
    }

    // MARK: - 11. BilibiliAudio cookie restriction & redirect stripping

    @Test func bilibiliAudioBlocksCookiesOnPCDNThirdPartyAndInsecureURLs() {
        let cookie = "SESSDATA=secret; bili_jct=csrf"
        let officialURL = URL(string: "https://upos-sz-mirrorcos.bilivideo.com/audio.m4s")!
        #expect(BilibiliAudio.allowsCookies(for: officialURL))
        #expect(BilibiliAudio.makeRequest(url: officialURL, userAgent: "UA", cookieHeader: cookie)
            .value(forHTTPHeaderField: "Cookie") == cookie)

        let blocked = [
            "https://xy123x.mcdn.bilivideo.cn:4483/audio.m4s",
            "https://pcdn.bilivideo.com/audio.m4s",
            "https://edge.szbdyd.com/audio.m4s",
            "https://114.114.114.114:8080/audio.m4s",
            "https://[::1]:8080/audio.m4s",
            "http://upos-sz-mirrorcos.bilivideo.com/audio.m4s",
            "https://cdn.example.com/audio.m4s",
        ]
        for raw in blocked {
            let url = URL(string: raw)!
            #expect(!BilibiliAudio.allowsCookies(for: url), "Should block cookies for \(raw)")
            let req = BilibiliAudio.makeRequest(url: url, userAgent: "UA", cookieHeader: cookie)
            #expect(req.value(forHTTPHeaderField: "Cookie") == nil)

            var redirected = URLRequest(url: url)
            redirected.setValue(cookie, forHTTPHeaderField: "Cookie")
            redirected.setValue("Bearer token", forHTTPHeaderField: "Authorization")
            let sanitized = BilibiliAudio.sanitizedRedirect(redirected)
            #expect(sanitized.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(sanitized.value(forHTTPHeaderField: "Authorization") == nil)
        }
    }
}
