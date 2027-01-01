import Foundation
import Testing
@testable import GoCoMusicKit

private final class StubTelemetryTransport: FeedbackTransport, @unchecked Sendable {
    struct RecordedRequest: Sendable {
        let request: URLRequest
        let body: Data
    }

    private let lock = NSLock()
    private var requests: [RecordedRequest] = []
    private let handler: @Sendable (URLRequest, Int) throws -> (Data, URLResponse)

    init(handler: @escaping @Sendable (URLRequest, Int) throws -> (Data, URLResponse)) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let body = request.httpBody ?? Data()
        let attemptIndex: Int = lock.withLock {
            let index = requests.count
            requests.append(RecordedRequest(request: request, body: body))
            return index
        }
        return try handler(request, attemptIndex)
    }

    var recordedRequests: [RecordedRequest] {
        lock.withLock { requests }
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        self.current = start
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock {
            current = current.addingTimeInterval(seconds)
        }
    }
}

private func makeTempDirectory(_ name: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("goco-telemetry-tests-\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeIsolatedDefaults() -> (UserDefaults, String) {
    let suiteName = "com.iodevo.goco.tests.telemetry.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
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

private func makeSampleEnvironment() -> TelemetryEnvironment {
    TelemetryEnvironment(
        platform: "ios",
        appVersion: "1.2.3",
        appBuild: "45",
        gitCommit: "abcdef12",
        distributionChannel: "testflight",
        osVersion: "Version 18.0",
        deviceModel: "iPhone16,1",
        locale: "zh_CN",
        timezone: "Asia/Shanghai"
    )
}

private func isLowercaseHex64(_ value: String) -> Bool {
    value.count == 64 && value.allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase }
}

@Suite("GoCo telemetry endpoints and contracts")
struct TelemetryContractTests {
    @Test func derivesTelemetryEndpointFromFeedbackEndpoint() {
        #expect(
            GoCoIdentity.defaultTelemetryEndpointURL.absoluteString
                == "https://feedback.goco.iodevo.com/v1/telemetry/events"
        )
        #expect(
            GoCoIdentity.telemetryEndpointURL
                == GoCoIdentity.derivedTelemetryEndpointURL(from: GoCoIdentity.feedbackEndpointURL)
        )
        #expect(
            GoCoIdentity.telemetrySigningSecret == GoCoIdentity.feedbackSigningSecret
        )

        let standard = URL(string: "https://feedback.goco.iodevo.com/v1/feedback")!
        #expect(
            GoCoIdentity.derivedTelemetryEndpointURL(from: standard).absoluteString
                == "https://feedback.goco.iodevo.com/v1/telemetry/events"
        )

        let trailingWithQuery = URL(string: "https://stats.example.com/proxy/v1/feedback/?debug=1#frag")!
        #expect(
            GoCoIdentity.derivedTelemetryEndpointURL(from: trailingWithQuery).absoluteString
                == "https://stats.example.com/proxy/v1/telemetry/events"
        )

        let bareOrigin = URL(string: "https://stats.example.com/")!
        #expect(
            GoCoIdentity.derivedTelemetryEndpointURL(from: bareOrigin).absoluteString
                == "https://stats.example.com/v1/telemetry/events"
        )
    }

    @Test func sanitizesAllowlistForbiddenKeysControlCharsAndLimits() throws {
        let longValue = "a\u{0000}\u{0007}\n" + String(repeating: "x", count: 200)
        let manyItems = (0..<25).map { "item-\($0)" }

        let event = TelemetryEvent(
            eventID: "evt-1",
            sessionID: "sess-1",
            name: .appLaunch,
            occurredAt: Date(timeIntervalSince1970: 1_700_000_000.123),
            properties: [
                "cold_start": .bool(true),
                "installed_plugin_count": .int(2),
                "connected_platforms": .stringArray(manyItems),
                "unknown_key": .string("drop-me"),
                "title": .string("Secret Song"),
                "Artist": .string("Secret Artist"),
                "album": .string("Secret Album"),
                "query": .string("search text"),
                "keyword": .string("kw"),
                "song_name": .string("song"),
                "track_name": .string("track"),
                "playlist_name": .string("pl"),
                "user_id": .string("123"),
                "uid": .string("456"),
                "cookie": .string("abc"),
                "token": .string("xyz"),
                "password": .string("pw"),
                "download_url": .string("https://private.example/plugin.zip"),
            ]
        )

        #expect(event.properties["cold_start"] == .bool(true))
        #expect(event.properties["installed_plugin_count"] == .int(2))
        #expect(event.properties["unknown_key"] == nil)

        let clampedEvent = TelemetryEvent(
            eventID: "evt-clamp",
            name: .appLaunch,
            properties: [
                "installed_plugin_count": .int(-3),
                "official_plugin_count": .int(0),
            ]
        )
        #expect(clampedEvent.properties["installed_plugin_count"] == .int(0))
        #expect(clampedEvent.properties["official_plugin_count"] == .int(0))

        #expect(TelemetrySanitizer.normalizedUpdateChannel("appstore") == "appstore")
        #expect(TelemetrySanitizer.normalizedUpdateChannel("TestFlight") == "testflight")
        #expect(TelemetrySanitizer.normalizedUpdateChannel("debug") == "none")
        #expect(TelemetrySanitizer.normalizedUpdateChannel("unknown") == "none")
        #expect(TelemetrySanitizer.normalizedUpdateChannel(nil) == "none")
        for key in TelemetrySanitizer.forbiddenKeys {
            #expect(event.properties[key] == nil)
        }
        #expect(event.properties["Artist"] == nil)
        if case .stringArray(let platforms)? = event.properties["connected_platforms"] {
            #expect(platforms.count == TelemetrySanitizer.maxArrayItems)
        } else {
            Issue.record("Expected connected_platforms stringArray")
        }

        let cleaned = TelemetrySanitizer.sanitizeString(longValue)
        #expect(cleaned.count == TelemetrySanitizer.maxStringLength)
        #expect(!cleaned.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })

        let encoded = try JSONEncoder().encode(event)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json["event_id"] as? String == "evt-1")
        #expect(json["session_id"] as? String == "sess-1")
        #expect(json["name"] as? String == "app_launch")
        let occurredAt = try #require(json["occurred_at"] as? String)
        #expect(occurredAt.contains(".123Z"))
        let props = try #require(json["properties"] as? [String: Any])
        #expect(props["cold_start"] as? Bool == true)
        #expect(props["installed_plugin_count"] as? Int == 2)
    }

    @Test func bucketsAndErrorClassifiersMapExpectedValues() {
        #expect(TelemetryBuckets.duration(ms: -5) == "<10s")
        #expect(TelemetryBuckets.duration(ms: 15_000) == "10-30s")
        #expect(TelemetryBuckets.duration(ms: 45_000) == "30s-1m")
        #expect(TelemetryBuckets.duration(ms: 120_000) == "1-3m")
        #expect(TelemetryBuckets.duration(ms: 240_000) == "3-5m")
        #expect(TelemetryBuckets.duration(ms: 600_000) == "5-15m")
        #expect(TelemetryBuckets.duration(ms: 1_200_000) == "15-30m")
        #expect(TelemetryBuckets.duration(ms: 2_000_000) == "30m+")

        #expect(TelemetryBuckets.latency(ms: 50) == "<100ms")
        #expect(TelemetryBuckets.latency(ms: 200) == "100-300ms")
        #expect(TelemetryBuckets.latency(ms: 500) == "300ms-1s")
        #expect(TelemetryBuckets.latency(ms: 2_000) == "1-3s")
        #expect(TelemetryBuckets.latency(ms: 5_000) == "3-10s")
        #expect(TelemetryBuckets.latency(ms: 12_000) == "10s+")

        #expect(TelemetryBuckets.bytes(512) == "<1MB")
        #expect(TelemetryBuckets.bytes(2 * 1_048_576) == "1-5MB")
        #expect(TelemetryBuckets.bytes(10 * 1_048_576) == "5-15MB")
        #expect(TelemetryBuckets.bytes(20 * 1_048_576) == "15-50MB")
        #expect(TelemetryBuckets.bytes(60 * 1_048_576) == "50-100MB")
        #expect(TelemetryBuckets.bytes(150 * 1_048_576) == "100MB+")

        #expect(TelemetryBuckets.count(-1) == "0")
        #expect(TelemetryBuckets.count(0) == "0")
        #expect(TelemetryBuckets.count(3) == "1-5")
        #expect(TelemetryBuckets.count(12) == "6-20")
        #expect(TelemetryBuckets.count(40) == "21-50")
        #expect(TelemetryBuckets.count(100) == "51-200")
        #expect(TelemetryBuckets.count(500) == "200+")

        #expect(TelemetryErrorClassifier.classifyPlayback(URLError(.timedOut)) == "timeout")
        #expect(TelemetryErrorClassifier.classifyPlayback(URLError(.dataNotAllowed)) == "cellular_disabled")
        #expect(TelemetryErrorClassifier.classifyPlayback(URLError(.notConnectedToInternet)) == "network")
        #expect(TelemetryErrorClassifier.classifyPlayback(KugouPlaybackError.needsMembership) == "copyright_or_vip")
        #expect(TelemetryErrorClassifier.classifyPlayback(QQPlaybackError.loginExpired) == "login_required")
        #expect(TelemetryErrorClassifier.classifyPlayback(BilibiliError.notPlayable) == "no_stream")
        #expect(TelemetryErrorClassifier.classifyPlayback(QishuiError.encryptedAudio) == "decode_or_codec")
        #expect(TelemetryErrorClassifier.classifyPlayback(OfflineAudioError.unavailable) == "local_missing")
        #expect(
            TelemetryErrorClassifier.classifyPlayback(
                NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "AVAudioSession activation failed"])
            ) == "audio_session"
        )
        #expect(
            TelemetryErrorClassifier.classifyPlayback(
                NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "iPhone 未连接"])
            ) == "remote_unreachable"
        )

        #expect(TelemetryErrorClassifier.classifyNetwork(URLError(.cannotFindHost)) == "network")
        #expect(TelemetryErrorClassifier.classifyNetwork(CloudSyncEngine.CloudSyncError.unavailable) == "unavailable")
        #expect(TelemetryErrorClassifier.classifyTransferFailure("存储空间不足") == "insufficient_space")
        #expect(TelemetryErrorClassifier.classifyTransferFailure("文件损坏无法读取") == "unreadable")
        #expect(TelemetryErrorClassifier.classifyTransferFailure("WCError send failed") == "send_failed")
        #expect(TelemetryErrorClassifier.classifyTransferFailure("network timeout") == "network")
        #expect(TelemetryErrorClassifier.classifyTransferFailure(nil) == "other")
        #expect(TelemetryErrorClassifier.classifyTransferFailure("Apple Watch 无法保存") == "send_failed")
        #expect(TelemetryErrorClassifier.classifyTransferFailure("找不到本地文件") == "unreadable")
        #expect(
            TelemetryErrorClassifier.classifyPlayback(
                NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "未获取到播放地址"])
            ) == "no_stream"
        )
        #expect(
            TelemetryErrorClassifier.classifyPlayback(
                NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "找不到本地文件"])
            ) == "local_missing"
        )
        #expect(
            TelemetryErrorClassifier.classifyPlayback(
                NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "未找到匹配的歌曲"])
            ) == "no_match"
        )
        #expect(
            TelemetryErrorClassifier.classifyPlayback(
                NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法连接 iPhone"])
            ) == "remote_unreachable"
        )
        #expect(
            TelemetryErrorClassifier.classifyNetwork(
                CloudSyncEngine.CloudSyncError.cloudKitFailed("iCloud 账户未登录")
            ) == "auth"
        )
    }

    @Test func pluginOriginHelperClassifiesOfficialAndCustom() {
        #expect(TelemetryPluginOriginHelper.isOfficialIndexURL(PluginIndex.builtInURLString))
        #expect(!TelemetryPluginOriginHelper.isOfficialIndexURL("https://example.com/index.json"))
        #if canImport(JavaScriptCore)
        #expect(
            TelemetryPluginOriginHelper.origin(
                for: .index(index: "GoCo插件源", url: PluginIndex.builtInURLString)
            ) == "official"
        )
        #expect(
            TelemetryPluginOriginHelper.origin(
                for: .index(index: "Custom", url: "https://other.example.com/index.json")
            ) == "custom"
        )
        #expect(TelemetryPluginOriginHelper.origin(for: .url("https://example.com/p.zip")) == "custom")
        #expect(TelemetryPluginOriginHelper.origin(for: .file("p.gocoplugin")) == "custom")
        #expect(TelemetryPluginOriginHelper.origin(for: .iCloud) == "custom")
        #endif
    }

    @Test func contractEnumValuesMatchBackendSchema() {
        let stateEvent = TelemetryEvent(
            eventID: "plugin-state",
            name: .pluginAction,
            properties: [
                "action": .string("state_change"),
                "plugin_origin": .string("official"),
                "outcome": .string("success"),
            ]
        )
        #expect(stateEvent.properties["action"] == .string("state_change"))

        let syncEvent = TelemetryEvent(
            eventID: "sync-bidi",
            name: .syncResult,
            properties: [
                "sync_type": .string("icloud_plugins"),
                "direction": .string("bidirectional"),
                "outcome": .string("success"),
                "item_count_bucket": .string("0"),
            ]
        )
        #expect(syncEvent.properties["direction"] == .string("bidirectional"))
        #expect(syncEvent.properties["outcome"] == .string("success"))
        #expect(syncEvent.properties["item_count_bucket"] == .string("0"))

        let updateEvent = TelemetryEvent(
            eventID: "update-debug",
            name: .updatePrompt,
            properties: [
                "action": .string("skipped"),
                "update_channel": .string(TelemetrySanitizer.normalizedUpdateChannel("debug")),
                "outcome": .string("skipped"),
            ]
        )
        #expect(updateEvent.properties["update_channel"] == .string("none"))
        #expect(TelemetryManager.privacyNoticeSummary.contains("完整来源 IP 地址"))
        #expect(TelemetrySanitizer.normalizedUpdateChannel("debug") == "none")
        #expect(TelemetrySanitizer.normalizedUpdateChannel("unknown") == "none")
        #expect(TelemetrySanitizer.normalizedUpdateChannel("appstore") == "appstore")
        #expect(TelemetrySanitizer.normalizedUpdateChannel("testflight") == "testflight")
    }

    @Test func watchOfflineSyncConfigDecodesLegacyAndNewPayloads() throws {
        let base = WatchOfflineSyncConfig(
            iCloudAutoSyncEnabled: true,
            telemetryEnabled: true,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let fullData = try JSONEncoder().encode(base)
        var legacyObject = try #require(
            JSONSerialization.jsonObject(with: fullData) as? [String: Any]
        )
        legacyObject.removeValue(forKey: "telemetryEnabled")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyObject)
        let legacy = try JSONDecoder().decode(WatchOfflineSyncConfig.self, from: legacyData)
        #expect(legacy.telemetryEnabled == nil)
        #expect(legacy.iCloudAutoSyncEnabled == true)

        let updated = WatchOfflineSyncConfig(telemetryEnabled: false, updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let encoded = try JSONEncoder().encode(updated)
        let decoded = try JSONDecoder().decode(WatchOfflineSyncConfig.self, from: encoded)
        #expect(decoded.telemetryEnabled == false)
    }
}

@Suite("GoCo telemetry storage and delivery")
struct TelemetryStorageAndServiceTests {
    @Test func installIDIsIsolatedPersistedAndResetsCleanly() async throws {
        let telemetryDir = try makeTempDirectory("identity")
        let feedbackDir = try makeTempDirectory("feedback-identity")
        defer {
            try? FileManager.default.removeItem(at: telemetryDir)
            try? FileManager.default.removeItem(at: feedbackDir)
        }

        let store = TelemetryIdentityStore(directory: telemetryDir)
        let feedbackStore = FeedbackDeviceIdentityStore(directory: feedbackDir)

        #expect(await store.existingInstallID() == nil)
        let firstID = try await store.installID()
        let feedbackIdentity = try await feedbackStore.identity()
        #expect(isLowercaseHex64(firstID))
        #expect(firstID != feedbackIdentity.deviceID)

        let reloadedStore = TelemetryIdentityStore(directory: telemetryDir)
        #expect(try await reloadedStore.installID() == firstID)

        let fileURL = telemetryDir.appendingPathComponent(TelemetryIdentityStore.fileName)
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        #expect(permissions == 0o600)
        let resourceValues = try telemetryDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(resourceValues.isExcludedFromBackup == true)

        try await store.reset()
        #expect(await store.existingInstallID() == nil)
        let secondID = try await store.installID()
        #expect(isLowercaseHex64(secondID))
        #expect(secondID != firstID)
    }

    @Test func queuePersistsDeduplicatesCapsAndClears() async throws {
        let dir = try makeTempDirectory("queue")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TelemetryQueueStore(directory: dir, maxEvents: 3)
        await store.append(TelemetryEvent(eventID: "1", name: .playbackStart))
        await store.append(TelemetryEvent(eventID: "1", name: .playbackStart))
        await store.append(TelemetryEvent(eventID: "2", name: .playbackComplete))
        await store.append(TelemetryEvent(eventID: "3", name: .playbackError))
        await store.append(TelemetryEvent(eventID: "4", name: .searchExecuted))

        let reloaded = TelemetryQueueStore(directory: dir, maxEvents: 3)
        #expect(await reloaded.count() == 3)
        let peeked = await reloaded.peek(limit: 10)
        #expect(peeked.map(\.eventID) == ["2", "3", "4"])

        await reloaded.remove(eventIDs: ["3"])
        #expect(await reloaded.peek(limit: 10).map(\.eventID) == ["2", "4"])

        await reloaded.clear()
        #expect(await reloaded.count() == 0)
        let fileURL = dir.appendingPathComponent(TelemetryQueueStore.fileName)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func serviceSignsPayloadAndClassifiesHTTPResponses() async throws {
        let endpoint = URL(string: "https://telemetry.example.test/v1/telemetry/events")!
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let secret = "unit-test-secret"
        let payload = TelemetryBatchPayload(
            installID: String(repeating: "a", count: 64),
            environment: makeSampleEnvironment(),
            events: [TelemetryEvent(eventID: "e1", name: .appLaunch, occurredAt: fixedNow, properties: ["cold_start": .bool(true)])]
        )

        let transport = StubTelemetryTransport { request, index in
            let statuses = [202, 400, 429, 500]
            let status = statuses[index]
            let headers = status == 429 ? ["Retry-After": "42"] : [:]
            return (Data(), makeHTTPResponse(url: request.url!, statusCode: status, headers: headers))
        }
        let service = TelemetryService(
            endpointURL: endpoint,
            signingSecret: secret,
            transport: transport,
            now: { fixedNow }
        )

        #expect(await service.upload(payload: payload) == .accepted(statusCode: 202))
        #expect(await service.upload(payload: payload) == .dropped(statusCode: 400))
        #expect(await service.upload(payload: payload) == .retryable(statusCode: 429, retryAfterSeconds: 42))
        #expect(await service.upload(payload: payload) == .retryable(statusCode: 500, retryAfterSeconds: nil))

        let first = try #require(transport.recordedRequests.first)
        #expect(first.request.httpMethod == "POST")
        #expect(first.request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(first.request.value(forHTTPHeaderField: "X-GoCo-Timestamp") == "1700000000")
        let expectedSig = FeedbackSigner.sign(body: first.body, timestamp: 1_700_000_000, secret: secret)
        #expect(first.request.value(forHTTPHeaderField: "X-GoCo-Signature") == expectedSig)

        let httpDate = "Tue, 14 Nov 2023 22:14:20 GMT"
        let retryAfterDateResponse = makeHTTPResponse(
            url: endpoint,
            statusCode: 503,
            headers: ["Retry-After": httpDate]
        )
        #expect(TelemetryService.parseRetryAfter(from: retryAfterDateResponse, now: fixedNow) == 60)

        let unsignedService = TelemetryService(
            endpointURL: endpoint,
            signingSecret: nil,
            transport: transport,
            now: { fixedNow }
        )
        #expect(await unsignedService.upload(payload: payload) == .skipped)
    }

    @Test @MainActor func managerHandlesGatingOptOutSessionsBatchingAndBackoff() async throws {
        let dir = try makeTempDirectory("manager")
        let (defaults, suiteName) = makeIsolatedDefaults()
        defaults.set(TelemetryConsent.currentVersion, forKey: TelemetryConsent.acceptedVersionKey)
        defer {
            try? FileManager.default.removeItem(at: dir)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let endpoint = URL(string: "https://telemetry.example.test/v1/telemetry/events")!
        let clock = TestClock(Date(timeIntervalSince1970: 1_700_000_000))
        let identityStore = TelemetryIdentityStore(directory: dir)
        let queueStore = TelemetryQueueStore(directory: dir)

        // 1. Offline UI test always blocks recording and uploading even with env override.
        let offlineTransport = StubTelemetryTransport { request, _ in
            (Data(), makeHTTPResponse(url: request.url!, statusCode: 202))
        }
        let offlineManager = TelemetryManager(
            service: TelemetryService(endpointURL: endpoint, signingSecret: "secret", transport: offlineTransport, now: { clock.now() }),
            identityStore: identityStore,
            queueStore: queueStore,
            userDefaults: defaults,
            environmentProvider: makeSampleEnvironment,
            isOfflineUITestProvider: { true },
            isDebugOrSimulatorProvider: { false },
            environmentVariablesProvider: { [TelemetryManager.debugUploadEnvironmentKey: "1"] },
            nowProvider: { clock.now() }
        )
        offlineManager.track(.playbackStart, properties: ["source_platform": .string("netease")])
        await offlineManager.flushNow()
        #expect(await offlineManager.pendingEventCount() == 0)
        #expect(offlineTransport.recordedRequests.isEmpty)

        // 2. Debug/Simulator blocks by default; env override enables upload.
        let gatedManager = TelemetryManager(
            service: TelemetryService(endpointURL: endpoint, signingSecret: "secret", transport: offlineTransport, now: { clock.now() }),
            identityStore: identityStore,
            queueStore: queueStore,
            userDefaults: defaults,
            environmentProvider: makeSampleEnvironment,
            isOfflineUITestProvider: { false },
            isDebugOrSimulatorProvider: { true },
            environmentVariablesProvider: { [:] },
            nowProvider: { clock.now() }
        )
        #expect(!gatedManager.isUploadPermitted)
        gatedManager.track(.playbackStart, properties: ["source_platform": .string("netease")])
        await gatedManager.flushNow()
        #expect(await gatedManager.pendingEventCount() == 0)

        let overrideManager = TelemetryManager(
            service: TelemetryService(endpointURL: endpoint, signingSecret: "secret", transport: offlineTransport, now: { clock.now() }),
            identityStore: identityStore,
            queueStore: queueStore,
            userDefaults: defaults,
            environmentProvider: makeSampleEnvironment,
            isOfflineUITestProvider: { false },
            isDebugOrSimulatorProvider: { true },
            environmentVariablesProvider: { [TelemetryManager.debugUploadEnvironmentKey: "1"] },
            nowProvider: { clock.now() }
        )
        #expect(overrideManager.isUploadPermitted)

        // 3. Batching (>50 events -> 50 + 5), 400 drops poison batch, 429 retains with Retry-After backoff.
        let batchTransport = StubTelemetryTransport { request, index in
            switch index {
            case 0: return (Data(), makeHTTPResponse(url: request.url!, statusCode: 400))
            case 1: return (Data(), makeHTTPResponse(url: request.url!, statusCode: 429, headers: ["Retry-After": "30"]))
            default: return (Data(), makeHTTPResponse(url: request.url!, statusCode: 202))
            }
        }
        let manager = TelemetryManager(
            service: TelemetryService(endpointURL: endpoint, signingSecret: "secret", transport: batchTransport, now: { clock.now() }),
            identityStore: identityStore,
            queueStore: queueStore,
            userDefaults: defaults,
            environmentProvider: makeSampleEnvironment,
            isOfflineUITestProvider: { false },
            isDebugOrSimulatorProvider: { false },
            environmentVariablesProvider: { [:] },
            nowProvider: { clock.now() }
        )

        var seeded: [TelemetryEvent] = []
        for i in 0..<55 {
            seeded.append(TelemetryEvent(eventID: "seed-\(i)", name: .searchExecuted, occurredAt: clock.now()))
        }
        await queueStore.append(contentsOf: seeded)
        await manager.flushNow()
        #expect(batchTransport.recordedRequests.count == 2)
        // First 50 dropped on 400; remaining 5 retained on 429 with 30s backoff.
        #expect(await manager.pendingEventCount() == 5)
        let backoffUntil = try #require(manager.nextAllowedUploadAt)
        #expect(backoffUntil == clock.now().addingTimeInterval(30))

        // Immediate retry is blocked by backoff.
        await manager.flushNow()
        #expect(batchTransport.recordedRequests.count == 2)

        // Advancing past Retry-After succeeds and empties queue.
        clock.advance(by: 31)
        await manager.flushNow()
        #expect(batchTransport.recordedRequests.count == 3)
        #expect(await manager.pendingEventCount() == 0)

        // 4. Cold launch de-duplication, session counters, and opt-out reset.
        var syncCallbackValues: [Bool] = []
        manager.onEnabledChange = { syncCallbackValues.append($0) }
        manager.recordLaunch(
            watchPaired: true,
            watchAppInstalled: true,
            iCloudSyncEnabled: false,
            connectedPlatforms: ["netease"],
            installedPluginCount: 1,
            officialPluginCount: 1,
            customPluginCount: 0
        )
        manager.recordLaunch(
            iCloudSyncEnabled: false,
            connectedPlatforms: [],
            installedPluginCount: 0,
            officialPluginCount: 0,
            customPluginCount: 0
        )
        manager.track(.playbackStart, properties: ["source_platform": .string("netease")])
        manager.track(.playbackError, properties: ["error_category": .string("network")])
        clock.advance(by: 12)
        manager.recordBackground()
        await manager.waitForPendingWork()
        await manager.flushNow()

        let uploadedBatches = try batchTransport.recordedRequests.map { recorded -> TelemetryBatchPayload in
            try JSONDecoder().decode(TelemetryBatchPayload.self, from: recorded.body)
        }
        let allEvents = uploadedBatches.flatMap(\.events)
        #expect(allEvents.filter { $0.name == .appLaunch }.count == 1)
        let sessionEnd = try #require(allEvents.first(where: { $0.name == .sessionEnd }))
        #expect(sessionEnd.properties["tracks_started"] == .int(1))
        #expect(sessionEnd.properties["playback_errors"] == .int(1))
        #expect(sessionEnd.properties["duration_ms"] == .int(12_000))
        #expect(sessionEnd.properties["duration_bucket"] == .string("10-30s"))

        // Short session (<1000ms) does not emit session_end.
        manager.recordForeground()
        clock.advance(by: 0.5)
        manager.recordBackground()
        await manager.waitForPendingWork()
        await manager.flushNow()
        let eventsAfterShort = try batchTransport.recordedRequests.map { recorded -> TelemetryBatchPayload in
            try JSONDecoder().decode(TelemetryBatchPayload.self, from: recorded.body)
        }.flatMap(\.events)
        #expect(eventsAfterShort.filter { $0.name == .sessionEnd }.count == 1)

        let idBeforeOptOut = try await identityStore.installID()

        // Seed event, then opt out via setEnabled(false): clears queue, resets ID, notifies sync.
        await queueStore.append(TelemetryEvent(eventID: "pending-before-opt-out", name: .playbackStart))
        manager.setEnabled(false)
        await manager.waitForPendingWork()
        #expect(syncCallbackValues == [false])
        #expect(await manager.pendingEventCount() == 0)
        #expect(await identityStore.existingInstallID() == nil)
        #expect(try await identityStore.installID() != idBeforeOptOut)

        // applySyncedEnabled(false) does not trigger onEnabledChange echo.
        manager.applySyncedEnabled(true)
        #expect(syncCallbackValues == [false])
        manager.applySyncedEnabled(false)
        await manager.waitForPendingWork()
        #expect(syncCallbackValues == [false])
    }
}

@MainActor
@Suite("GoCo telemetry consent")
final class TelemetryConsentTests {
    private let dir: URL
    private let defaults: UserDefaults
    private let suiteName: String
    private let identityStore: TelemetryIdentityStore
    private let clock = TestClock(Date(timeIntervalSince1970: 1_700_000_000))
    private let transport = StubTelemetryTransport { request, _ in
        (Data(), makeHTTPResponse(url: request.url!, statusCode: 202))
    }

    init() throws {
        dir = try makeTempDirectory("consent")
        (defaults, suiteName) = makeIsolatedDefaults()
        identityStore = TelemetryIdentityStore(directory: dir)
    }

    deinit {
        try? FileManager.default.removeItem(at: dir)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeManager(debugOverride: Bool = false) -> TelemetryManager {
        let clock = self.clock
        return TelemetryManager(
            service: TelemetryService(
                endpointURL: URL(string: "https://telemetry.example.test/v1/telemetry/events")!,
                signingSecret: "secret", transport: transport, now: { clock.now() }
            ),
            identityStore: identityStore,
            queueStore: TelemetryQueueStore(directory: dir),
            userDefaults: defaults,
            environmentProvider: makeSampleEnvironment,
            isOfflineUITestProvider: { false },
            isDebugOrSimulatorProvider: { debugOverride },
            environmentVariablesProvider: { debugOverride ? [TelemetryManager.debugUploadEnvironmentKey: "1"] : [:] },
            nowProvider: { clock.now() }
        )
    }

    private func recordLaunch(_ manager: TelemetryManager) {
        manager.recordLaunch(
            iCloudSyncEnabled: false, connectedPlatforms: [],
            installedPluginCount: 0, officialPluginCount: 0, customPluginCount: 0
        )
    }

    private func seedLegacyQueue() async throws {
        let event = TelemetryEvent(name: .searchExecuted, occurredAt: clock.now())
        await TelemetryQueueStore(directory: dir).append(event)
        try #require(await TelemetryQueueStore(directory: dir).count() == 1)
    }

    @Test(arguments: [false, true], [false, true])
    func missingOrExpiredConsentBlocksTelemetry(expired: Bool, debugOverride: Bool) async throws {
        if expired {
            defaults.set(TelemetryConsent.currentVersion - 1, forKey: TelemetryConsent.acceptedVersionKey)
        }
        try await seedLegacyQueue()
        let manager = makeManager(debugOverride: debugOverride)
        #expect(!manager.isUploadPermitted)
        #expect(await manager.pendingEventCount() == 0)
        #expect(await TelemetryQueueStore(directory: dir).count() == 0)

        manager.recordForeground()
        recordLaunch(manager)
        manager.track(.playbackStart)
        clock.advance(by: 12)
        manager.recordBackground()
        await manager.flushNow()
        #expect(await manager.pendingEventCount() == 0)
        #expect(transport.recordedRequests.isEmpty)
        #expect(await identityStore.existingInstallID() == nil)
    }

    @Test func acceptingImmediatelyUploadsOnlyOnePostConsentLaunch() async throws {
        defaults.set(TelemetryConsent.currentVersion - 1, forKey: TelemetryConsent.acceptedVersionKey)
        try await seedLegacyQueue()
        let manager = makeManager()
        manager.recordForeground()
        recordLaunch(manager)
        manager.track(.playbackStart)
        clock.advance(by: 12)
        manager.acceptCurrentDisclaimer()
        #expect(defaults.integer(forKey: TelemetryConsent.acceptedVersionKey) == TelemetryConsent.currentVersion)
        #expect(manager.isUploadPermitted)
        manager.recordBackground()
        recordLaunch(manager)
        recordLaunch(manager)
        await manager.flushNow()

        let events = try transport.recordedRequests.flatMap {
            try JSONDecoder().decode(TelemetryBatchPayload.self, from: $0.body).events
        }
        #expect(events.map(\.name) == [.appLaunch])
        #expect(events.first?.occurredAt == TelemetryEvent.formatTimestamp(clock.now()))
        #expect(await manager.pendingEventCount() == 0)
    }

    @Test func watchOptOutSurvivesRestartAndReplay() async throws {
        let manager = makeManager()
        let earlier = WatchTelemetryPreference(acceptedVersion: TelemetryConsent.currentVersion,
                                               enabled: true, changedAt: clock.now())
        let encoded = try JSONEncoder().encode(earlier)
        manager.applyPhonePreference(earlier)
        #expect(manager.isUploadPermitted)
        clock.advance(by: 5)
        manager.setEnabled(false)
        let local = manager.watchPreference
        await manager.waitForPendingWork()

        let restored = makeManager()
        restored.applyPhonePreference(try JSONDecoder().decode(WatchTelemetryPreference.self, from: encoded))
        restored.applySyncedEnabled(true)
        restored.applySyncedEnabled(true, changedAt: local.changedAt)
        #expect(restored.watchPreference == local)
        #expect(!restored.isUploadPermitted)
        clock.advance(by: 5)
        restored.applyPhonePreference(.init(acceptedVersion: TelemetryConsent.currentVersion,
                                             enabled: true, changedAt: clock.now()))
        #expect(restored.isUploadPermitted)
        restored.applySyncedEnabled(false, changedAt: clock.now())
        #expect(!restored.isEnabled)
        await restored.waitForPendingWork()
    }

    @Test func watchNeedsCurrentConsentAndKeepsLegacyOptOut() async {
        defaults.set(false, forKey: TelemetryManager.enabledDefaultsKey)
        let manager = makeManager()
        manager.applyPhonePreference(.init(acceptedVersion: TelemetryConsent.currentVersion - 1,
                                            enabled: true, changedAt: clock.now()))
        #expect(!manager.hasAcceptedDisclaimer)
        manager.applyPhonePreference(.init(acceptedVersion: TelemetryConsent.currentVersion,
                                            enabled: true, changedAt: clock.now()))
        #expect(manager.hasAcceptedDisclaimer)
        #expect(!manager.isEnabled)
        #expect(!manager.isUploadPermitted)
        await manager.waitForPendingWork()
    }

    @Test func mediaSettingsCannotRepublishAnOptIn() async throws {
        let manager = makeManager()
        manager.acceptCurrentDisclaimer()
        manager.setEnabled(false)
        let disabled = manager.watchPreference
        clock.advance(by: 1)
        manager.setEnabled(true)
        let enabled = manager.watchPreference
        var media = WatchOfflineSyncConfig(telemetryEnabled: true, updatedAt: clock.now())
        clock.advance(by: 60)
        media.storageLimit = .fourGB
        media.updatedAt = clock.now()
        let clean = media.withoutTelemetry
        #expect(clean.telemetryEnabled == nil)
        #expect(clean.storageLimit == .fourGB)
        #expect(enabled.legacyConfig(media).telemetryEnabled == nil)
        #expect(manager.watchPreference == enabled)
        let data = try WatchWireEnvelope.offlineSyncConfig(disabled.legacyConfig(media)).encoded()
        guard case .offlineSyncConfig(let decoded) = try WatchWireEnvelope.decode(data) else {
            Issue.record("Expected legacy media settings")
            return
        }
        #expect(decoded.telemetryEnabled == false)
        #expect(decoded.withoutTelemetry == clean)
        await manager.waitForPendingWork()
    }

    @Test func acceptingUpdatedDisclaimerPreservesOptOut() async {
        defaults.set(TelemetryConsent.currentVersion - 1, forKey: TelemetryConsent.acceptedVersionKey)
        defaults.set(false, forKey: TelemetryManager.enabledDefaultsKey)
        let manager = makeManager()
        manager.acceptCurrentDisclaimer()
        #expect(defaults.integer(forKey: TelemetryConsent.acceptedVersionKey) == TelemetryConsent.currentVersion)
        #expect(defaults.object(forKey: TelemetryManager.enabledDefaultsKey) as? Bool == false)
        #expect(!manager.isEnabled)
        #expect(!manager.isUploadPermitted)
        recordLaunch(manager)
        manager.track(.playbackStart)
        await manager.flushNow()
        #expect(await manager.pendingEventCount() == 0)
        #expect(transport.recordedRequests.isEmpty)
        #expect(await identityStore.existingInstallID() == nil)
    }
}
