import CloudKit
import Foundation
import SwiftUI
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

private final class DelayedCancelURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }
    override func stopLoading() {}
}

@Suite("iOS 16 stability regressions")
struct IOS16StabilityRegressionTests {
    @Test func cleanUpStaleArtifactsPreservesActiveFilesAndSharedDirectories() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-xfer-cleanup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let preparedDir = root.appendingPathComponent("prepared", isDirectory: true)
        let playlistsDir = root.appendingPathComponent("playlists", isDirectory: true)
        try FileManager.default.createDirectory(at: preparedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: playlistsDir, withIntermediateDirectories: true)

        let preservedTop = root.appendingPathComponent("active-top.m4a")
        let staleTop = root.appendingPathComponent("stale-top.m4a")
        let preservedNested = preparedDir.appendingPathComponent("active-nested.m4a")
        let staleNested = preparedDir.appendingPathComponent("stale-nested.m4a")
        let freshNested = preparedDir.appendingPathComponent("fresh-nested.m4a")

        for url in [preservedTop, staleTop, preservedNested, staleNested, freshNested] {
            try Data("audio".utf8).write(to: url)
        }

        let oldDate = Date().addingTimeInterval(-7200)
        for url in [preservedTop, staleTop, preservedNested, staleNested, preparedDir, playlistsDir] {
            try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: url.path)
        }

        WatchTransferPreprocessor.cleanUpStaleArtifacts(
            in: root,
            olderThan: 3600,
            preserving: [preservedTop, preservedNested]
        )

        let fm = FileManager.default
        #expect(fm.fileExists(atPath: preservedTop.path))
        #expect(fm.fileExists(atPath: preservedNested.path))
        #expect(fm.fileExists(atPath: freshNested.path))
        #expect(fm.fileExists(atPath: preparedDir.path))
        #expect(fm.fileExists(atPath: playlistsDir.path))
        #expect(!fm.fileExists(atPath: staleTop.path))
        #expect(!fm.fileExists(atPath: staleNested.path))
    }

    @Test @MainActor func cloudKitPermanentSchemaRejectionDetection() {
        let underlying = NSError(
            domain: "CKInternalErrorDomain",
            code: 2006,
            userInfo: [NSLocalizedDescriptionKey: "Cannot create new type AccountCredential in production schema"]
        )
        let ckRejected = NSError(
            domain: CKErrorDomain,
            code: CKError.serverRejectedRequest.rawValue,
            userInfo: [
                NSLocalizedDescriptionKey: "Error saving record",
                NSUnderlyingErrorKey: underlying,
            ]
        )
        #expect(CloudSyncEngine.isPermanentSchemaRejection(ckRejected))

        let textRejected = NSError(
            domain: CKErrorDomain,
            code: CKError.serverRejectedRequest.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "Cannot create new type AccountCredential"]
        )
        #expect(CloudSyncEngine.isPermanentSchemaRejection(textRejected))

        let transient = NSError(
            domain: CKErrorDomain,
            code: CKError.networkUnavailable.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "Offline"]
        )
        #expect(!CloudSyncEngine.isPermanentSchemaRejection(transient))
    }

    @Test func musicAccountAndMembershipSnapshotAreEquatable() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let snap1 = MusicMembershipSnapshot(membership: .neteaseVIP, checkedAt: date)
        let snap2 = MusicMembershipSnapshot(membership: .neteaseVIP, checkedAt: date)
        let snap3 = MusicMembershipSnapshot(membership: .neteaseSVIP, checkedAt: date)
        #expect(snap1 == snap2)
        #expect(snap1 != snap3)

        let a1 = MusicAccount(
            id: "netease:1",
            provider: .netease,
            userID: "1",
            nickname: "Test",
            credentials: ["MUSIC_U": "abc"],
            membership: snap1
        )
        let a2 = MusicAccount(
            id: "netease:1",
            provider: .netease,
            userID: "1",
            nickname: "Test",
            credentials: ["MUSIC_U": "abc"],
            membership: snap2
        )
        var a3 = a1
        a3.nickname = "Renamed"
        #expect(a1 == a2)
        #expect(a1 != a3)
    }

    @Test func qmcStreamDownloadHandlesPreCancellationWithoutHanging() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DelayedCancelURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let task = Task { () throws -> (URL, HTTPURLResponse) in
            let request = URLRequest(url: URL(string: "https://example.invalid/audio.mflac")!)
            return try await QMCAudio.streamDownload(request: request, session: session, maxBytes: 1024)
        }
        task.cancel()
        do {
            let (url, _) = try await task.value
            try? FileManager.default.removeItem(at: url)
            Issue.record("Expected cancellation error")
        } catch is CancellationError {
            // Expected.
        } catch let urlError as URLError where urlError.code == .cancelled {
            // Also valid if URLSession delivered cancelled before check.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func unblockTimeoutPreCancelledAndNonFiniteDurationsDoNotTrap() async {
        let ran = LockBox(false)
        let cancelledTask = Task {
            try await UnblockResolver.withTimeout(10) {
                ran.set(true)
                return 42
            }
        }
        cancelledTask.cancel()
        do {
            _ = try await cancelledTask.value
        } catch {
            // Expected cancellation or timeout.
        }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(!ran.get())

        for bad in [Double(-5), .nan, .infinity, -.infinity] {
            do {
                _ = try await UnblockResolver.withTimeout(bad) {
                    try await Task.sleep(for: .milliseconds(100))
                    return 1
                }
            } catch {
                // Must throw TimeoutError without trapping on UInt64 conversion.
            }
        }

        let raced = await QualityRace.run(
            [{ .found(1, quality: .standard) }],
            wanted: .lossless,
            window: .infinity,
            timeout: .nan
        )
        #expect(raced.winner == 0)

        let racedNeg = await QualityRace.run(
            [{ .found(2, quality: .lossless) }],
            wanted: .lossless,
            window: -1,
            timeout: -.infinity
        )
        #expect(racedNeg.winner == 0)
    }

    @Test @MainActor func audioSourceIDMapsRegisteredPluginDescriptorsOnly() {
        #expect(AudioSourceID.custom.platform == nil)
        let rawID = "ios16-test-plugin-\(UUID().uuidString.prefix(8).lowercased())"
        let provider = MusicProvider(rawValue: rawID)!
        defer { PluginSourceDirectory.shared.remove(provider) }

        PluginSourceDirectory.shared.register(PluginProviderDescriptor(
            provider: provider,
            name: "测试来源",
            shortName: "测试",
            features: [],
            pluginID: "test.plugin"
        ))

        let sourceID = AudioSourceID(rawValue: rawID)!
        #expect(sourceID.platform == provider)
        #expect(!sourceID.isImported)
        #expect(AudioSourceID.custom.isImported)
    }

    @Test func runLogWriteSyncAndRecordLaunchRAM() async {
        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-runlog-sync-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: logURL) }

        let store = GoCoRunLogStore(fileURL: logURL)
        store.writeSync(.warning, category: .app, message: "sync-line-check")
        let immediate = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        #expect(immediate.contains("sync-line-check"))

        GoCoRunLog.flush()
        let before = await GoCoRunLog.read()
        GoCoRunLog.recordLaunch()
        GoCoRunLog.flush()
        let after = await GoCoRunLog.read()
        #expect(after.count >= before.count)
        #expect(after.contains("RAM="))
    }

    @Test @MainActor func runOnMainActorCompatExecutesSynchronouslyAndReturnsValue() {
        var events: [String] = []
        let value = runOnMainActorCompat {
            #expect(Thread.isMainThread)
            events.append("inside")
            return 42
        }
        events.append("after")
        #expect(value == 42)
        #expect(events == ["inside", "after"])
    }

    @Test @MainActor func compatOnGeometryChangeSignatureIsAvailable() {
        let view = Color.clear.compatOnGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { _ in }
        _ = AnyView(view)
    }

    @Test @MainActor func exploreCategoryModelHandlesDuplicateSourcesWithoutTrapping() async throws {
        let duplicate = ExploreCategory.Source(provider: .netease, feed: .netease("华语"))
        let category = ExploreCategory(title: "重复来源测试", sources: [duplicate, duplicate])
        var fetchCount = 0
        let sample = try JSONDecoder().decode(
            PlaylistSummary.self,
            from: Data(#"{"id":101,"name":"歌单"}"#.utf8)
        )
        let model = ExploreCategoryModel { _, _ in
            fetchCount += 1
            return .init(playlists: [sample], next: nil)
        }
        await model.refresh(category, force: true)
        #expect(fetchCount >= 1)
        #expect(model.items.map(\.id) == [101])
        #expect(model.errorMessage == nil)
    }
}

private final class LockBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func set(_ newValue: Value) { lock.lock(); value = newValue; lock.unlock() }
    func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
}
