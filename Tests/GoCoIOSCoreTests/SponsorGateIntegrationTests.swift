import CryptoKit
import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

private final class InMemorySponsorKeychain: SponsorKeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var local: [String: Data] = [:]
    private var sync: [String: Data] = [:]

    func readLocal(account: String) -> Data? {
        lock.withLock { local[account] }
    }

    @discardableResult
    func writeLocal(_ data: Data, account: String) -> OSStatus {
        lock.withLock { local[account] = data }
        return errSecSuccess
    }

    func deleteLocal(account: String) {
        lock.withLock { _ = local.removeValue(forKey: account) }
    }

    func readSynchronizable(account: String) -> Data? {
        lock.withLock { sync[account] }
    }

    @discardableResult
    func writeSynchronizable(_ data: Data, account: String) -> OSStatus {
        lock.withLock { sync[account] = data }
        return errSecSuccess
    }

    func deleteSynchronizable(account: String) {
        lock.withLock { _ = sync.removeValue(forKey: account) }
    }
}

private final class InMemorySponsorStateStore: SponsorStateStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var state: SponsorCachedState = .empty

    func load() -> SponsorCachedState {
        lock.withLock { state }
    }

    func save(_ state: SponsorCachedState) {
        lock.withLock { self.state = state }
    }
}

private final class StubSponsorAPIClient: SponsorAPIClientProtocol, @unchecked Sendable {
    var configResponse: SponsorConfigResponse

    init(configResponse: SponsorConfigResponse) {
        self.configResponse = configResponse
    }

    func fetchConfig(deviceID: String) async throws -> SponsorConfigResponse {
        configResponse
    }

    func redeem(
        code: String,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        replaceDeviceID: String?,
        sessionToken: String?
    ) async throws -> SponsorRedeemResponse {
        throw SponsorAPIError.server("unused")
    }

    func refresh(
        sessionToken: String,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        replaceDeviceID: String?
    ) async throws -> SponsorRefreshResponse {
        throw SponsorAPIError.server("unused")
    }

    func startTrial(
        sessionToken: String?,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String
    ) async throws -> SponsorRedeemResponse {
        throw SponsorAPIError.server("unused")
    }

    func claimLegacyGrace(
        sessionToken: String?,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        installedPluginCount: Int
    ) async throws -> SponsorRedeemResponse {
        throw SponsorAPIError.server("unused")
    }

    func fetchDevices(sessionToken: String, deviceID: String) async throws -> SponsorDevicesResponse {
        throw SponsorAPIError.server("unused")
    }

    func unbindDevice(targetDeviceID: String, sessionToken: String, deviceID: String) async throws -> SponsorDevicesResponse {
        throw SponsorAPIError.server("unused")
    }
}

private enum SponsorTestSigner {
    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func signConfigToken(
        config: SponsorRemoteConfig,
        version: Int,
        iat: Int64,
        key: Curve25519.Signing.PrivateKey
    ) throws -> String {
        let encoder = JSONEncoder()
        let payload = SponsorConfigPayload(
            ver: 1,
            kind: "config",
            configVersion: version,
            iat: iat,
            config: config
        )
        let payloadData = try encoder.encode(payload)
        let payloadB64 = base64URL(payloadData)
        let sig = try key.signature(for: Data(payloadB64.utf8))
        return "\(payloadB64).\(base64URL(sig))"
    }
}

@Suite("Sponsor gate integration tests")
struct SponsorGateIntegrationTests {
    @Test func playbackGateAlwaysAllowsLocalTracks() {
        #expect(
            SponsorPlaybackGate.decision(
                isLocal: true,
                isDownloadedOrOffline: false,
                canUsePlugins: false,
                canPlayDownloadedPluginTracks: false
            ) == nil
        )
        #expect(
            SponsorPlaybackGate.decision(
                isLocal: true,
                isDownloadedOrOffline: true,
                canUsePlugins: false,
                canPlayDownloadedPluginTracks: false
            ) == nil
        )
    }

    @Test func playbackGateChecksDownloadedAndOnlineSeparately() {
        #expect(
            SponsorPlaybackGate.decision(
                isLocal: false,
                isDownloadedOrOffline: true,
                canUsePlugins: true,
                canPlayDownloadedPluginTracks: false
            ) == .downloadedTrack
        )
        #expect(
            SponsorPlaybackGate.decision(
                isLocal: false,
                isDownloadedOrOffline: true,
                canUsePlugins: false,
                canPlayDownloadedPluginTracks: true
            ) == nil
        )
        #expect(
            SponsorPlaybackGate.decision(
                isLocal: false,
                isDownloadedOrOffline: false,
                canUsePlugins: false,
                canPlayDownloadedPluginTracks: true
            ) == .plugins
        )
        #expect(
            SponsorPlaybackGate.decision(
                isLocal: false,
                isDownloadedOrOffline: false,
                canUsePlugins: true,
                canPlayDownloadedPluginTracks: false
            ) == nil
        )
    }

    @Test func syncGateRespectsICloudEntitlementAndUserInitiation() {
        #expect(SponsorSyncGate.decision(canUseICloudSync: false) == .iCloudSync)
        #expect(SponsorSyncGate.decision(canUseICloudSync: true) == nil)
        #expect(SponsorSyncGate.shouldRequestGate(canUseICloudSync: false, userInitiated: true))
        #expect(!SponsorSyncGate.shouldRequestGate(canUseICloudSync: false, userInitiated: false))
        #expect(!SponsorSyncGate.shouldRequestGate(canUseICloudSync: true, userInitiated: true))
    }

    @Test func watchGateAllowsLocalByDefaultAndGatesNonLocalAndLocalOverride() {
        #expect(
            SponsorWatchGate.trackTransferDecision(
                isLocal: true,
                canTransferLocalToWatch: true,
                canUsePlugins: false,
                canSyncWatchOnlineAccounts: false
            ) == nil
        )
        #expect(
            SponsorWatchGate.trackTransferDecision(
                isLocal: true,
                canTransferLocalToWatch: false,
                canUsePlugins: true,
                canSyncWatchOnlineAccounts: true
            ) == .watchLocalTransfer
        )
        #expect(
            SponsorWatchGate.trackTransferDecision(
                isLocal: false,
                canTransferLocalToWatch: true,
                canUsePlugins: false,
                canSyncWatchOnlineAccounts: true
            ) == .plugins
        )
        #expect(
            SponsorWatchGate.trackTransferDecision(
                isLocal: false,
                canTransferLocalToWatch: true,
                canUsePlugins: true,
                canSyncWatchOnlineAccounts: false
            ) == .watchAccountSync
        )
        #expect(
            SponsorWatchGate.trackTransferDecision(
                isLocal: false,
                canTransferLocalToWatch: false,
                canUsePlugins: true,
                canSyncWatchOnlineAccounts: true
            ) == nil
        )
        #expect(!SponsorWatchGate.canSyncAccounts(canSyncWatchOnlineAccounts: false))
        #expect(SponsorWatchGate.canSyncAccounts(canSyncWatchOnlineAccounts: true))
        #expect(!SponsorWatchGate.canUseCloudKitSync(canUseICloudSync: false))
        #expect(SponsorWatchGate.canUseCloudKitSync(canUseICloudSync: true))
    }

    @Test @MainActor func configTogglesDriveAllGateDecisionsAndNotifications() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let pubKey = SponsorTestSigner.base64URL(key.publicKey.rawRepresentation)
        let nowDate = Date(timeIntervalSince1970: 1_767_300_000)
        let center = NotificationCenter()

        let defaultConfig = SponsorRemoteConfig.secureDefault
        let tokenV1 = try SponsorTestSigner.signConfigToken(
            config: defaultConfig,
            version: 1,
            iat: Int64(nowDate.timeIntervalSince1970),
            key: key
        )
        let api = StubSponsorAPIClient(
            configResponse: SponsorConfigResponse(ok: true, configToken: tokenV1, config: defaultConfig)
        )
        let manager = SponsorEntitlementManager(
            apiClient: api,
            identity: SponsorDeviceIdentity(storage: InMemorySponsorKeychain()),
            cacheStore: InMemorySponsorStateStore(),
            publicKeyProvider: { pubKey },
            now: { nowDate },
            notificationCenter: center
        )

        // Default secure config locks non-local features while allowing local Watch transfer.
        await manager.refreshNow()
        #expect(!manager.canUsePlugins)
        #expect(!manager.canUseICloudSync)
        #expect(!manager.canPlayDownloadedPluginTracks)
        #expect(!manager.canSyncWatchOnlineAccounts)
        #expect(manager.canTransferLocalToWatch)

        #expect(
            SponsorPlaybackGate.decision(
                isLocal: true,
                isDownloadedOrOffline: true,
                canUsePlugins: manager.canUsePlugins,
                canPlayDownloadedPluginTracks: manager.canPlayDownloadedPluginTracks
            ) == nil
        )
        #expect(
            SponsorPlaybackGate.decision(
                isLocal: false,
                isDownloadedOrOffline: true,
                canUsePlugins: manager.canUsePlugins,
                canPlayDownloadedPluginTracks: manager.canPlayDownloadedPluginTracks
            ) == .downloadedTrack
        )
        #expect(
            SponsorWatchGate.trackTransferDecision(
                isLocal: true,
                canTransferLocalToWatch: manager.canTransferLocalToWatch,
                canUsePlugins: manager.canUsePlugins,
                canSyncWatchOnlineAccounts: manager.canSyncWatchOnlineAccounts
            ) == nil
        )

        // Master gate_enabled = false unlocks everything even without entitlement.
        var allOpen = defaultConfig
        allOpen.gateEnabled = false
        let tokenV2 = try SponsorTestSigner.signConfigToken(
            config: allOpen,
            version: 2,
            iat: Int64(nowDate.timeIntervalSince1970) + 10,
            key: key
        )
        api.configResponse = SponsorConfigResponse(ok: true, configToken: tokenV2, config: allOpen)
        await manager.refreshNow()
        #expect(manager.canUsePlugins)
        #expect(manager.canUseICloudSync)
        #expect(manager.canPlayDownloadedPluginTracks)
        #expect(manager.canSyncWatchOnlineAccounts)
        #expect(manager.canTransferLocalToWatch)

        // Selective per-feature cloud switches gate only the enabled toggles.
        var selective = defaultConfig
        selective.gatePluginsEnabled = false
        selective.gateICloudSyncEnabled = true
        selective.gateDownloadedTracksEnabled = false
        selective.gateWatchAccountSyncEnabled = true
        selective.gateWatchLocalTransferEnabled = true
        let tokenV3 = try SponsorTestSigner.signConfigToken(
            config: selective,
            version: 3,
            iat: Int64(nowDate.timeIntervalSince1970) + 20,
            key: key
        )
        api.configResponse = SponsorConfigResponse(ok: true, configToken: tokenV3, config: selective)
        await manager.refreshNow()
        #expect(manager.canUsePlugins)
        #expect(!manager.canUseICloudSync)
        #expect(manager.canPlayDownloadedPluginTracks)
        #expect(!manager.canSyncWatchOnlineAccounts)
        #expect(!manager.canTransferLocalToWatch)

        #expect(
            SponsorWatchGate.trackTransferDecision(
                isLocal: true,
                canTransferLocalToWatch: manager.canTransferLocalToWatch,
                canUsePlugins: manager.canUsePlugins,
                canSyncWatchOnlineAccounts: manager.canSyncWatchOnlineAccounts
            ) == .watchLocalTransfer
        )
        #expect(
            SponsorWatchGate.trackTransferDecision(
                isLocal: false,
                canTransferLocalToWatch: manager.canTransferLocalToWatch,
                canUsePlugins: manager.canUsePlugins,
                canSyncWatchOnlineAccounts: manager.canSyncWatchOnlineAccounts
            ) == .watchAccountSync
        )

        var receivedReason: String?
        let observer = center.addObserver(
            forName: .gocoSponsorGateRequested,
            object: nil,
            queue: nil
        ) { note in
            receivedReason = note.object as? String
        }
        defer { center.removeObserver(observer) }
        manager.requestGateUI(.iCloudSync)
        #expect(receivedReason == SponsorGateReason.iCloudSync.rawValue)
    }

    @Test func localTrackDetectionMatchesGoCoLocalContract() {
        let localTrack = Track(
            id: -42,
            localTitle: "Local Song",
            artists: [ArtistRef(id: -1, name: "Artist")],
            album: AlbumRef(id: -2, name: "Album", picUrl: nil),
            duration: 180
        )
        let watchProjectedLocal = Track(
            id: -42,
            localTitle: "Local Song",
            artists: [ArtistRef(id: -1, name: "Artist")],
            album: AlbumRef(id: -2, name: "Album", picUrl: nil),
            duration: 180,
            watchIdentityKey: "local:deadbeef"
        )
        let remoteTrack = Track(
            id: 12345,
            localTitle: "Remote Song",
            artists: [ArtistRef(id: 1, name: "Artist")],
            album: AlbumRef(id: 2, name: "Album", picUrl: nil),
            duration: 180
        )
        #expect(localTrack.isGoCoLocal)
        #expect(watchProjectedLocal.isGoCoLocal)
        #expect(!remoteTrack.isGoCoLocal)
    }
}
