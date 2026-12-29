import Foundation
import Testing
@testable import GoCoMusicKit

private struct StubUpdateTransport: FeedbackTransport {
    let handler: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await handler(request)
    }
}

private func makeHTTPResponse(url: URL, statusCode: Int) -> HTTPURLResponse {
    HTTPURLResponse(
        url: url,
        statusCode: statusCode,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "application/json"]
    )!
}

private func makeIsolatedDefaults() -> (UserDefaults, String) {
    let suiteName = "com.iodevo.goco.tests.updates.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
}

@Suite("App update version comparison and endpoints")
struct AppUpdateCoreTests {
    @Test func semanticVersionParsingAndOrdering() throws {
        let v10 = try #require(AppSemanticVersion("v1.0"))
        let v100 = try #require(AppSemanticVersion("1.0.0"))
        #expect(v10 == v100)
        #expect(v10.description == "1.0.0")

        let v123Build = try #require(AppSemanticVersion("V1.2.3+build.42"))
        #expect(v123Build == AppSemanticVersion("1.2.3"))

        #expect(AppSemanticVersion.isRemoteNewer("1.0.2", than: "1.0.1"))
        #expect(AppSemanticVersion.isRemoteNewer("v1.2", than: "1.1.9"))
        #expect(!AppSemanticVersion.isRemoteNewer("1.0.1", than: "1.0.1"))
        #expect(!AppSemanticVersion.isRemoteNewer("1.0.0", than: "1.0.1"))

        // SemVer 2.0.0 prerelease rules.
        #expect(AppSemanticVersion.isRemoteNewer("1.2.0", than: "1.2.0-beta.1"))
        #expect(!AppSemanticVersion.isRemoteNewer("1.2.0-beta.1", than: "1.2.0"))
        #expect(AppSemanticVersion.isRemoteNewer("1.2.0-alpha.10", than: "1.2.0-alpha.2"))
        #expect(AppSemanticVersion.isRemoteNewer("1.2.0-alpha.beta", than: "1.2.0-alpha.1"))
        #expect(AppSemanticVersion.isRemoteNewer("1.2.0-alpha.1", than: "1.2.0-alpha"))
        #expect(AppSemanticVersion.isRemoteNewer("1.2.0-beta", than: "1.2.0-alpha.99"))

        // Invalid versions never trigger false update prompts.
        #expect(AppSemanticVersion("dev") == nil)
        #expect(AppSemanticVersion("1") == nil)
        #expect(AppSemanticVersion("1.2.3.4") == nil)
        #expect(AppSemanticVersion("1..2") == nil)
        #expect(AppSemanticVersion("1.2.3-") == nil)
        #expect(!AppSemanticVersion.isRemoteNewer("1.2.0", than: "dev"))
        #expect(!AppSemanticVersion.isRemoteNewer("nightly", than: "1.0.0"))
    }

    @Test func derivesUpdateEndpointFromFeedbackEndpoint() {
        let standard = URL(string: "https://feedback.goco.iodevo.com/v1/feedback")!
        #expect(
            GoCoIdentity.derivedUpdateEndpointURL(from: standard).absoluteString
                == "https://feedback.goco.iodevo.com/v1/updates/latest"
        )

        let trailingSlash = URL(string: "https://feedback.example.com/custom/v1/feedback/")!
        #expect(
            GoCoIdentity.derivedUpdateEndpointURL(from: trailingSlash).absoluteString
                == "https://feedback.example.com/custom/v1/updates/latest"
        )

        let bareOrigin = URL(string: "https://feedback.example.com/")!
        #expect(
            GoCoIdentity.derivedUpdateEndpointURL(from: bareOrigin).absoluteString
                == "https://feedback.example.com/v1/updates/latest"
        )

        #expect(
            GoCoIdentity.defaultUpdateEndpointURL.absoluteString
                == "https://feedback.goco.iodevo.com/v1/updates/latest"
        )
    }

    @Test func validatesStoreURLsAndOrdersChannels() {
        let appStore = AppReleaseInfo.validatedStoreURL(
            "https://apps.apple.com/cn/app/goco/id123456",
            channel: .appStore
        )
        let itunes = AppReleaseInfo.validatedStoreURL(
            "https://itunes.apple.com/app/id123456",
            channel: .appStore
        )
        let testFlight = AppReleaseInfo.validatedStoreURL(
            "https://testflight.apple.com/join/AbCdEf",
            channel: .testFlight
        )

        #expect(appStore != nil)
        #expect(itunes != nil)
        #expect(testFlight != nil)

        #expect(AppReleaseInfo.validatedStoreURL("http://apps.apple.com/app/id1", channel: .appStore) == nil)
        #expect(AppReleaseInfo.validatedStoreURL("https://user:pass@apps.apple.com/app/id1", channel: .appStore) == nil)
        #expect(AppReleaseInfo.validatedStoreURL("https://evil.example.com/app/id1", channel: .appStore) == nil)
        #expect(AppReleaseInfo.validatedStoreURL("https://apps.apple.com/app/id1", channel: .testFlight) == nil)
        #expect(AppReleaseInfo.validatedStoreURL("https://testflight.apple.com/join/x", channel: .appStore) == nil)

        let release = AppReleaseInfo(
            version: "1.1.0",
            tagName: "v1.1.0",
            appStoreURL: appStore,
            testFlightURL: testFlight
        )
        #expect(release.orderedActionLinks(preferredDistributionChannel: "testflight").map(\.channel) == [.testFlight, .appStore])
        #expect(release.orderedActionLinks(preferredDistributionChannel: "appstore").map(\.channel) == [.appStore, .testFlight])
        #expect(release.orderedActionLinks(preferredDistributionChannel: "debug").map(\.channel) == [.appStore, .testFlight])

        #expect(AppReleaseInfo.testFlightAppURL.absoluteString == "itms-beta://")
        let noLinks = AppReleaseInfo(version: "1.1.0", tagName: "v1.1.0")
        #expect(noLinks.orderedActionLinks(preferredDistributionChannel: "testflight").isEmpty)
        #expect(noLinks.orderedActionLinks(preferredDistributionChannel: "appstore").isEmpty)
    }

    @Test func updateServiceDecodesReleasesNoReleaseAndErrors() async throws {
        let endpoint = URL(string: "https://feedback.goco.iodevo.com/v1/updates/latest")!
        let releaseJSON = """
        {
          "ok": true,
          "has_release": true,
          "version": "1.2.0",
          "tag_name": "v1.2.0",
          "title": "GoCo 1.2.0",
          "notes": "- 新增自动更新检测",
          "published_at": "2026-12-29T10:00:00.500Z",
          "app_store_url": "https://apps.apple.com/cn/app/id123",
          "testflight_url": "https://evil.example.com/skip"
        }
        """
        let service = AppUpdateService(
            endpointURL: endpoint,
            transport: StubUpdateTransport { request in
                #expect(request.httpMethod == "GET")
                #expect(request.url == endpoint)
                return (Data(releaseJSON.utf8), makeHTTPResponse(url: endpoint, statusCode: 200))
            }
        )
        let release = try #require(await service.fetchLatestRelease())
        #expect(release.version == "1.2.0")
        #expect(release.tagName == "v1.2.0")
        #expect(release.title == "GoCo 1.2.0")
        #expect(release.notes == "- 新增自动更新检测")
        #expect(release.publishedAt != nil)
        #expect(release.appStoreURL?.absoluteString == "https://apps.apple.com/cn/app/id123")
        #expect(release.testFlightURL == nil)

        let noReleaseService = AppUpdateService(
            endpointURL: endpoint,
            transport: StubUpdateTransport { _ in
                (Data(#"{"ok":true,"has_release":false}"#.utf8), makeHTTPResponse(url: endpoint, statusCode: 200))
            }
        )
        #expect(try await noReleaseService.fetchLatestRelease() == nil)

        let unavailableService = AppUpdateService(
            endpointURL: endpoint,
            transport: StubUpdateTransport { _ in
                (Data(#"{"ok":false}"#.utf8), makeHTTPResponse(url: endpoint, statusCode: 503))
            }
        )
        await #expect(throws: AppUpdateError.unavailable) {
            _ = try await unavailableService.fetchLatestRelease()
        }

        let badJSONService = AppUpdateService(
            endpointURL: endpoint,
            transport: StubUpdateTransport { _ in
                (Data("not json".utf8), makeHTTPResponse(url: endpoint, statusCode: 200))
            }
        )
        await #expect(throws: AppUpdateError.decodingFailed) {
            _ = try await badJSONService.fetchLatestRelease()
        }

        let badStatusService = AppUpdateService(
            endpointURL: endpoint,
            transport: StubUpdateTransport { _ in
                (Data("{}".utf8), makeHTTPResponse(url: endpoint, statusCode: 500))
            }
        )
        await #expect(throws: AppUpdateError.httpStatus(500)) {
            _ = try await badStatusService.fetchLatestRelease()
        }
    }
}

@MainActor
@Suite("AppUpdateManager state machine")
struct AppUpdateManagerTests {
    private let endpoint = URL(string: "https://feedback.goco.iodevo.com/v1/updates/latest")!

    private nonisolated func makeReleaseJSON(version: String) -> Data {
        Data(
            """
            {
              "ok": true,
              "has_release": true,
              "version": "\(version)",
              "tag_name": "v\(version)",
              "title": "GoCo \(version)",
              "notes": "Release \(version)",
              "published_at": "2026-12-29T10:00:00Z",
              "app_store_url": "https://apps.apple.com/app/id123",
              "testflight_url": "https://testflight.apple.com/join/abc"
            }
            """.utf8
        )
    }

    @Test func launchCheckPromptsOncePostponesAndRespectsOfflineUITest() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        final class Counter: @unchecked Sendable {
            var count = 0
        }
        let counter = Counter()
        let service = AppUpdateService(
            endpointURL: endpoint,
            transport: StubUpdateTransport { [endpoint] _ in
                counter.count += 1
                return (
                    Data(
                        """
                        {"ok":true,"has_release":true,"version":"1.2.0","tag_name":"v1.2.0"}
                        """.utf8
                    ),
                    makeHTTPResponse(url: endpoint, statusCode: 200)
                )
            }
        )

        let offlineManager = AppUpdateManager(
            service: service,
            currentVersionProvider: { "1.0.1" },
            userDefaults: defaults,
            isOfflineUITestProvider: { true }
        )
        await offlineManager.checkOnLaunch()
        #expect(counter.count == 0)
        #expect(offlineManager.pendingLaunchUpdate == nil)

        let manager1 = AppUpdateManager(
            service: service,
            currentVersionProvider: { "1.0.1" },
            userDefaults: defaults,
            isOfflineUITestProvider: { false }
        )
        await manager1.checkOnLaunch()
        await manager1.checkOnLaunch()
        #expect(counter.count == 1)
        #expect(manager1.availableUpdate?.version == "1.2.0")
        #expect(manager1.activeLaunchPrompt?.version == "1.2.0")

        // Postponing clears the prompt without persisting a skip.
        manager1.postponeLaunchUpdate()
        #expect(manager1.activeLaunchPrompt == nil)
        #expect(manager1.availableUpdate?.version == "1.2.0")
        #expect(manager1.skippedVersion == nil)

        // Next cold launch prompts again.
        let manager2 = AppUpdateManager(
            service: service,
            currentVersionProvider: { "1.0.1" },
            userDefaults: defaults,
            isOfflineUITestProvider: { false }
        )
        await manager2.checkOnLaunch()
        #expect(manager2.activeLaunchPrompt?.version == "1.2.0")
    }

    @Test func skipVersionSuppressesSameVersionPromptsNewerAndPrunesAfterUpgrade() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service120 = AppUpdateService(
            endpointURL: endpoint,
            transport: StubUpdateTransport { [endpoint, makeReleaseJSON] _ in
                (makeReleaseJSON("1.2.0"), makeHTTPResponse(url: endpoint, statusCode: 200))
            }
        )
        let first = AppUpdateManager(
            service: service120,
            currentVersionProvider: { "1.0.1" },
            userDefaults: defaults,
            isOfflineUITestProvider: { false }
        )
        await first.checkOnLaunch()
        first.skipVersion("1.2.0")
        #expect(first.skippedVersion == "1.2.0")
        #expect(first.activeLaunchPrompt == nil)
        #expect(first.availableUpdate?.version == "1.2.0")

        // Cold launch with same skipped version stays silent on launch prompt,
        // keeps availableUpdate, and manual check still returns updateAvailable.
        let second = AppUpdateManager(
            service: service120,
            currentVersionProvider: { "1.0.1" },
            userDefaults: defaults,
            isOfflineUITestProvider: { false }
        )
        await second.checkOnLaunch()
        #expect(second.activeLaunchPrompt == nil)
        #expect(second.availableUpdate?.version == "1.2.0")
        let manualOutcome = await second.checkManually()
        if case .updateAvailable(let release) = manualOutcome {
            #expect(release.version == "1.2.0")
        } else {
            Issue.record("Expected updateAvailable for skipped version on manual check")
        }

        // Higher remote version prompts again even when an older version was skipped.
        let service130 = AppUpdateService(
            endpointURL: endpoint,
            transport: StubUpdateTransport { [endpoint, makeReleaseJSON] _ in
                (makeReleaseJSON("1.3.0"), makeHTTPResponse(url: endpoint, statusCode: 200))
            }
        )
        let third = AppUpdateManager(
            service: service130,
            currentVersionProvider: { "1.0.1" },
            userDefaults: defaults,
            isOfflineUITestProvider: { false }
        )
        await third.checkOnLaunch()
        #expect(third.activeLaunchPrompt?.version == "1.3.0")

        // After upgrading local version past skipped version, skippedVersion is pruned.
        let upgraded = AppUpdateManager(
            service: service120,
            currentVersionProvider: { "1.2.0" },
            userDefaults: defaults,
            isOfflineUITestProvider: { false }
        )
        await upgraded.checkOnLaunch()
        #expect(upgraded.skippedVersion == nil)
        #expect(upgraded.availableUpdate == nil)
        #expect(upgraded.activeLaunchPrompt == nil)
        let upToDate = await upgraded.checkManually()
        #expect(upToDate == .upToDate(currentVersion: "1.2.0", latestVersion: "1.2.0"))
    }

    @Test func launchFailureIsSilentManualFailureReturnsErrorAndDeferGatesPrompt() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let failingService = AppUpdateService(
            endpointURL: endpoint,
            transport: StubUpdateTransport { [endpoint] _ in
                (Data(), makeHTTPResponse(url: endpoint, statusCode: 503))
            }
        )
        let failingManager = AppUpdateManager(
            service: failingService,
            currentVersionProvider: { "1.0.1" },
            userDefaults: defaults,
            isOfflineUITestProvider: { false }
        )
        await failingManager.checkOnLaunch()
        #expect(failingManager.activeLaunchPrompt == nil)
        #expect(failingManager.availableUpdate == nil)
        #expect(failingManager.lastError != nil)

        let manualFail = await failingManager.checkManually()
        #expect(manualFail == .failed(AppUpdateError.unavailable.errorDescription!))

        let okService = AppUpdateService(
            endpointURL: endpoint,
            transport: StubUpdateTransport { [endpoint, makeReleaseJSON] _ in
                (makeReleaseJSON("2.0.0"), makeHTTPResponse(url: endpoint, statusCode: 200))
            }
        )
        let deferredManager = AppUpdateManager(
            service: okService,
            currentVersionProvider: { "1.0.1" },
            userDefaults: defaults,
            isOfflineUITestProvider: { false }
        )
        deferredManager.beginDeferringLaunchPrompt()
        deferredManager.beginDeferringLaunchPrompt()
        await deferredManager.checkOnLaunch()
        #expect(deferredManager.pendingLaunchUpdate?.version == "2.0.0")
        #expect(deferredManager.activeLaunchPrompt == nil)
        deferredManager.endDeferringLaunchPrompt()
        #expect(deferredManager.activeLaunchPrompt == nil)
        deferredManager.endDeferringLaunchPrompt()
        #expect(deferredManager.activeLaunchPrompt?.version == "2.0.0")
        deferredManager.endDeferringLaunchPrompt()
        #expect(!deferredManager.isLaunchPromptDeferred)
    }
}
