import CryptoKit
import Foundation
import Security
import Testing
@testable import GoCoMusicKit

private final class InMemorySponsorKeychain: SponsorKeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    var local: [String: Data] = [:]
    var sync: [String: Data] = [:]
    var statusOverride: OSStatus?

    func readLocal(account: String) -> Data? {
        lock.withLock { local[account] }
    }

    @discardableResult
    func writeLocal(_ data: Data, account: String) -> OSStatus {
        lock.withLock {
            if let statusOverride { return statusOverride }
            local[account] = data
            return errSecSuccess
        }
    }

    func deleteLocal(account: String) {
        lock.withLock { local[account] = nil }
    }

    func readSynchronizable(account: String) -> Data? {
        lock.withLock { sync[account] }
    }

    @discardableResult
    func writeSynchronizable(_ data: Data, account: String) -> OSStatus {
        lock.withLock {
            if let statusOverride { return statusOverride }
            sync[account] = data
            return errSecSuccess
        }
    }

    func deleteSynchronizable(account: String) {
        lock.withLock { sync[account] = nil }
    }
}

private final class InMemorySponsorStateStore: SponsorStateStoring, @unchecked Sendable {
    private let lock = NSLock()
    var state: SponsorCachedState

    init(_ state: SponsorCachedState = .empty) {
        self.state = state
    }

    func load() -> SponsorCachedState {
        lock.withLock { state }
    }

    func save(_ state: SponsorCachedState) {
        lock.withLock { self.state = state }
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    var date: Date

    init(_ date: Date) {
        self.date = date
    }

    func now() -> Date {
        lock.withLock { date }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { date = date.addingTimeInterval(seconds) }
    }

    func set(_ date: Date) {
        lock.withLock { self.date = date }
    }
}

private final class MockSponsorAPIClient: SponsorAPIClientProtocol, @unchecked Sendable {
    var configHandler: ((String) async throws -> SponsorConfigResponse)?
    var redeemHandler: ((String, String, String?) async throws -> SponsorRedeemResponse)?
    var refreshHandler: ((String, String, String?) async throws -> SponsorRefreshResponse)?
    var startTrialHandler: ((String?, String) async throws -> SponsorRedeemResponse)?
    var legacyGraceHandler: ((String?, String, Int) async throws -> SponsorRedeemResponse)?
    var fetchDevicesHandler: ((String, String) async throws -> SponsorDevicesResponse)?
    var unbindHandler: ((String, String, String) async throws -> SponsorDevicesResponse)?

    var legacyGraceCalls = 0
    var startTrialCalls = 0
    var refreshCalls = 0
    var capturedRedeemSessionTokens: [String?] = []

    func fetchConfig(deviceID: String) async throws -> SponsorConfigResponse {
        guard let configHandler else { throw SponsorAPIError.network("unconfigured") }
        return try await configHandler(deviceID)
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
        capturedRedeemSessionTokens.append(sessionToken)
        guard let redeemHandler else { throw SponsorAPIError.network("unconfigured") }
        return try await redeemHandler(code, deviceID, replaceDeviceID)
    }

    func refresh(
        sessionToken: String,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        replaceDeviceID: String?
    ) async throws -> SponsorRefreshResponse {
        refreshCalls += 1
        guard let refreshHandler else { throw SponsorAPIError.network("unconfigured") }
        return try await refreshHandler(sessionToken, deviceID, replaceDeviceID)
    }

    func startTrial(
        sessionToken: String?,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String
    ) async throws -> SponsorRedeemResponse {
        startTrialCalls += 1
        guard let startTrialHandler else { throw SponsorAPIError.network("unconfigured") }
        return try await startTrialHandler(sessionToken, deviceID)
    }

    func claimLegacyGrace(
        sessionToken: String?,
        deviceID: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        installedPluginCount: Int
    ) async throws -> SponsorRedeemResponse {
        legacyGraceCalls += 1
        guard let legacyGraceHandler else { throw SponsorAPIError.network("unconfigured") }
        return try await legacyGraceHandler(sessionToken, deviceID, installedPluginCount)
    }

    func fetchDevices(sessionToken: String, deviceID: String) async throws -> SponsorDevicesResponse {
        guard let fetchDevicesHandler else { throw SponsorAPIError.network("unconfigured") }
        return try await fetchDevicesHandler(sessionToken, deviceID)
    }

    func unbindDevice(
        targetDeviceID: String,
        sessionToken: String,
        deviceID: String
    ) async throws -> SponsorDevicesResponse {
        guard let unbindHandler else { throw SponsorAPIError.network("unconfigured") }
        return try await unbindHandler(targetDeviceID, sessionToken, deviceID)
    }
}

private enum SponsorTestSigner {
    // Deterministic 32-byte Ed25519 seed: 0x00..0x1f
    static let seed = Data(0..<32)

    static var privateKey: Curve25519.Signing.PrivateKey {
        try! Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    }

    static var publicKeyRaw: Data {
        privateKey.publicKey.rawRepresentation
    }

    static var publicKeyHex: String {
        SponsorHex.encode(publicKeyRaw)
    }

    static var publicKeyBase64URL: String {
        SponsorTokenVerifier.encodeBase64URL(publicKeyRaw)
    }

    static var publicKeyBase64: String {
        publicKeyRaw.base64EncodedString()
    }

    static func signJSONObject(_ object: [String: Any]) throws -> String {
        let payloadData = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let payloadB64 = SponsorTokenVerifier.encodeBase64URL(payloadData)
        let signature = try privateKey.signature(for: Data(payloadB64.utf8))
        return "\(payloadB64).\(SponsorTokenVerifier.encodeBase64URL(signature))"
    }

    static func makeLeaseToken(
        sub: String = "GC-8F3K2A",
        dev: String,
        plan: String = "subscription",
        iat: Int64,
        exp: Int64,
        leaseExp: Int64
    ) throws -> String {
        try signJSONObject([
            "ver": 1,
            "kind": "lease",
            "sub": sub,
            "dev": dev,
            "plan": plan,
            "iat": iat,
            "exp": exp,
            "lease_exp": leaseExp,
        ])
    }

    static func makeConfigToken(
        version: Int,
        iat: Int64,
        config: SponsorRemoteConfig
    ) throws -> String {
        let configData = try JSONEncoder().encode(config)
        let configObject = try JSONSerialization.jsonObject(with: configData)
        return try signJSONObject([
            "ver": 1,
            "kind": "config",
            "config_version": version,
            "iat": iat,
            "config": configObject,
        ])
    }
}

@Suite("Sponsor entitlement core")
struct SponsorEntitlementTests {
    @Test func backendCrossLanguageEd25519VectorsVerifyIdentically() throws {
        // Exact RFC 8032 TV1 vectors generated by backend-sponsor (Node WebCrypto Ed25519, board #4).
        let seedHex = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
        let pubHex = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
        let pubB64URL = "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo"
        let leaseToken = "eyJ2ZXIiOjEsImtpbmQiOiJsZWFzZSIsInN1YiI6IkdDLThGM0syQSIsImRldiI6ImFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWEiLCJwbGFuIjoic3Vic2NyaXB0aW9uIiwiaWF0IjoxNzY3MjI1NjAwLCJleHAiOjE3NzUwMDE2MDAsImxlYXNlX2V4cCI6MTc2NzgzMDQwMH0.BfZFbQ493gZyEJ7SJG8zt1243P0q2_MCdQ5yis3RwMsgXGG0W8Y-bA3l72hhgKmW8TTIejeZ031iQ8pKqTO2Aw"
        let configToken = "eyJ2ZXIiOjEsImtpbmQiOiJjb25maWciLCJjb25maWdfdmVyc2lvbiI6MiwiaWF0IjoxNzY3MjI1NjAwLCJjb25maWciOnsiZ2F0ZV9lbmFibGVkIjp0cnVlLCJnYXRlX3BsdWdpbnNfZW5hYmxlZCI6dHJ1ZSwiZ2F0ZV9pY2xvdWRfc3luY19lbmFibGVkIjp0cnVlLCJnYXRlX2Rvd25sb2FkZWRfdHJhY2tzX2VuYWJsZWQiOnRydWUsImdhdGVfd2F0Y2hfYWNjb3VudF9zeW5jX2VuYWJsZWQiOnRydWUsImdhdGVfd2F0Y2hfbG9jYWxfdHJhbnNmZXJfZW5hYmxlZCI6ZmFsc2UsIm5ld191c2VyX3RyaWFsX2VuYWJsZWQiOnRydWUsIm5ld191c2VyX3RyaWFsX2RheXMiOjMsIm5ld191c2VyX3RyaWFsX2F1dG9fc3RhcnQiOmZhbHNlLCJsZWdhY3lfZ3JhY2VfZW5hYmxlZCI6dHJ1ZSwibGVnYWN5X2dyYWNlX2RheXMiOjcsImxlZ2FjeV9ncmFjZV9jdXRvZmZfYXQiOm51bGwsImRlZmF1bHRfbWF4X2RldmljZXMiOjMsIm9mZmxpbmVfZ3JhY2VfZGF5cyI6NywibGVhc2VfcmVmcmVzaF9pbnRlcnZhbF9ob3VycyI6NiwiZXhwaXJ5X3JlbWluZGVyX2RheXMiOjMsInNob3dfYWJvdXRfc3BvbnNvcl9lbnRyeSI6ZmFsc2UsInNob3dfdW5sb2NrX2NvbW11bml0eV9oaW50Ijp0cnVlLCJjb21tdW5pdHlfcXFfZ3JvdXAiOiIxMTM2MTg3MzUxIiwidW5sb2NrX25vdGljZV90aXRsZSI6IiIsInVubG9ja19ub3RpY2VfYm9keSI6IiIsImRlZmF1bHRfZnJlZV90YWJfbGlicmFyeSI6dHJ1ZSwicGx1Z2luX2ZlZWRfcmVxdWlyZV90b2tlbiI6ZmFsc2V9fQ.xynmHCUu6X4osGc4004iwa1Vfzy7rjP_cBmJfHhAgPtMHEunM2bkkkDnONRo7kI8v1Rsnxstj-WpNa2FKKgZBw"

        let seed = try #require(SponsorHex.decode(seedHex))
        let derivedPriv = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        #expect(SponsorHex.encode(derivedPriv.publicKey.rawRepresentation) == pubHex)
        #expect(SponsorTokenVerifier.encodeBase64URL(derivedPriv.publicKey.rawRepresentation) == pubB64URL)

        let dev = String(repeating: "a", count: 64)
        let leaseFromHex = try SponsorTokenVerifier.verifyLease(leaseToken, publicKey: pubHex, expectedDeviceID: dev)
        let leaseFromB64URL = try SponsorTokenVerifier.verifyLease(leaseToken, publicKey: pubB64URL, expectedDeviceID: dev)
        #expect(leaseFromHex == leaseFromB64URL)
        #expect(leaseFromHex.sub == "GC-8F3K2A")
        #expect(leaseFromHex.dev == dev)
        #expect(leaseFromHex.plan == .subscription)
        #expect(leaseFromHex.iat == 1_767_225_600)
        #expect(leaseFromHex.exp == 1_775_001_600)
        #expect(leaseFromHex.leaseExp == 1_767_830_400)

        let cfgFromHex = try SponsorTokenVerifier.verifyConfig(configToken, publicKey: pubHex, minConfigVersion: 2)
        let cfgFromB64URL = try SponsorTokenVerifier.verifyConfig(configToken, publicKey: pubB64URL, minConfigVersion: 1)
        #expect(cfgFromHex == cfgFromB64URL)
        #expect(cfgFromHex.configVersion == 2)
        #expect(cfgFromHex.iat == 1_767_225_600)
        #expect(cfgFromHex.config == .secureDefault)
    }

    @Test func publicKeyParsingSupportsHexBase64URLAndBase64() throws {
        let fromHex = try SponsorTokenVerifier.parseEd25519PublicKey(SponsorTestSigner.publicKeyHex)
        let fromB64URL = try SponsorTokenVerifier.parseEd25519PublicKey(SponsorTestSigner.publicKeyBase64URL)
        let fromB64 = try SponsorTokenVerifier.parseEd25519PublicKey(SponsorTestSigner.publicKeyBase64)
        #expect(fromHex.rawRepresentation == SponsorTestSigner.publicKeyRaw)
        #expect(fromB64URL.rawRepresentation == SponsorTestSigner.publicKeyRaw)
        #expect(fromB64.rawRepresentation == SponsorTestSigner.publicKeyRaw)
        #expect(throws: SponsorTokenError.invalidPublicKey) {
            _ = try SponsorTokenVerifier.parseEd25519PublicKey("not-a-valid-key")
        }
    }

    @Test func leaseAndConfigTokenVerificationAndTamperRejection() throws {
        let dev = String(repeating: "a", count: 64)
        let now: Int64 = 1_767_360_000
        let leaseToken = try SponsorTestSigner.makeLeaseToken(
            dev: dev,
            plan: "subscription",
            iat: now,
            exp: now + 30 * 86_400,
            leaseExp: now + 7 * 86_400
        )

        let lease = try SponsorTokenVerifier.verifyLease(
            leaseToken,
            publicKey: SponsorTestSigner.publicKeyBase64URL,
            expectedDeviceID: dev
        )
        #expect(lease.ver == 1)
        #expect(lease.kind == "lease")
        #expect(lease.sub == "GC-8F3K2A")
        #expect(lease.plan == .subscription)

        // Wrong device rejected
        #expect(throws: SponsorTokenError.deviceMismatch) {
            _ = try SponsorTokenVerifier.verifyLease(
                leaseToken,
                publicKey: SponsorTestSigner.publicKeyHex,
                expectedDeviceID: String(repeating: "b", count: 64)
            )
        }

        // Tampered payload rejected
        let parts = leaseToken.split(separator: ".")
        let tamperedPayload = SponsorTokenVerifier.encodeBase64URL(
            Data(#"{"ver":1,"kind":"lease","sub":"GC-HACKED","dev":"\#(dev)","plan":"subscription","iat":\#(now),"exp":\#(now + 9999999),"lease_exp":\#(now + 9999999)}"#.utf8)
        )
        #expect(throws: SponsorTokenError.invalidSignature) {
            _ = try SponsorTokenVerifier.verifyLease(
                "\(tamperedPayload).\(parts[1])",
                publicKey: SponsorTestSigner.publicKeyHex,
                expectedDeviceID: dev
            )
        }

        // Tampered signature rejected (mutate a character inside the decoded 64-byte signature)
        let firstSigChar = parts[1].first == "A" ? "B" : "A"
        let tamperedSig = firstSigChar + String(parts[1].dropFirst())
        #expect(throws: SponsorTokenError.invalidSignature) {
            _ = try SponsorTokenVerifier.verifyLease(
                "\(parts[0]).\(tamperedSig)",
                publicKey: SponsorTestSigner.publicKeyHex,
                expectedDeviceID: dev
            )
        }

        // Non-canonical trailing padding bits rejected (86-char Ed25519 sig has 4 unused bits; 3-char value has 2)
        let b64urlAlphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        let lastSigChar = try #require(parts[1].last)
        let lastSigIndex = try #require(b64urlAlphabet.firstIndex(of: lastSigChar))
        #expect((lastSigIndex & 0x0F) == 0)
        let nonCanonicalSig = String(parts[1].dropLast()) + String(b64urlAlphabet[lastSigIndex | 0x01])
        #expect(SponsorTokenVerifier.decodeBase64URL(nonCanonicalSig) == nil)
        #expect(throws: SponsorTokenError.invalidBase64URL) {
            _ = try SponsorTokenVerifier.verifyLease(
                "\(parts[0]).\(nonCanonicalSig)",
                publicKey: SponsorTestSigner.publicKeyHex,
                expectedDeviceID: dev
            )
        }
        let twoByteEncoded = SponsorTokenVerifier.encodeBase64URL(Data([0x01, 0x02]))
        let lastTwoByteChar = try #require(twoByteEncoded.last)
        let lastTwoByteIndex = try #require(b64urlAlphabet.firstIndex(of: lastTwoByteChar))
        #expect((lastTwoByteIndex & 0x03) == 0)
        let nonCanonicalTwoByte = String(twoByteEncoded.dropLast()) + String(b64urlAlphabet[lastTwoByteIndex | 0x01])
        #expect(SponsorTokenVerifier.decodeBase64URL(nonCanonicalTwoByte) == nil)

        // Missing key & malformed tokens rejected
        #expect(throws: SponsorTokenError.missingPublicKey) {
            _ = try SponsorTokenVerifier.verifyLease(leaseToken, publicKey: nil, expectedDeviceID: dev)
        }
        #expect(throws: SponsorTokenError.malformedToken) {
            _ = try SponsorTokenVerifier.verifyLease("only-one-part", publicKey: SponsorTestSigner.publicKeyHex, expectedDeviceID: dev)
        }
        #expect(throws: SponsorTokenError.invalidBase64URL) {
            _ = try SponsorTokenVerifier.verifyLease("\(parts[0]).\(parts[1])=", publicKey: SponsorTestSigner.publicKeyHex, expectedDeviceID: dev)
        }

        // Config verification & rollback protection
        var customConfig = SponsorRemoteConfig.secureDefault
        customConfig.gatePluginsEnabled = false
        customConfig.communityQQGroup = "999999999"
        let v5 = try SponsorTestSigner.makeConfigToken(version: 5, iat: now, config: customConfig)
        let decodedV5 = try SponsorTokenVerifier.verifyConfig(
            v5,
            publicKey: SponsorTestSigner.publicKeyBase64,
            minConfigVersion: 4
        )
        #expect(decodedV5.configVersion == 5)
        #expect(decodedV5.config.gatePluginsEnabled == false)
        #expect(decodedV5.config.communityQQGroup == "999999999")

        #expect(throws: SponsorTokenError.configVersionRollback(current: 5, received: 4)) {
            let v4 = try SponsorTestSigner.makeConfigToken(version: 4, iat: now, config: .secureDefault)
            _ = try SponsorTokenVerifier.verifyConfig(v4, publicKey: SponsorTestSigner.publicKeyHex, minConfigVersion: 5)
        }
    }

    @Test func secureDefaultHasExactContractValuesAndFlexibleDecoding() throws {
        let d = SponsorRemoteConfig.secureDefault
        #expect(d.gateEnabled == true)
        #expect(d.gatePluginsEnabled == true)
        #expect(d.gateICloudSyncEnabled == true)
        #expect(d.gateDownloadedTracksEnabled == true)
        #expect(d.gateWatchAccountSyncEnabled == true)
        #expect(d.gateWatchLocalTransferEnabled == false)
        #expect(d.newUserTrialEnabled == true)
        #expect(d.newUserTrialDays == 3)
        #expect(d.newUserTrialAutoStart == false)
        #expect(d.legacyGraceEnabled == true)
        #expect(d.legacyGraceDays == 7)
        #expect(d.legacyGraceCutoffAt == nil)
        #expect(d.defaultMaxDevices == 3)
        #expect(d.offlineGraceDays == 7)
        #expect(d.leaseRefreshIntervalHours == 6)
        #expect(d.expiryReminderDays == 3)
        #expect(d.showAboutSponsorEntry == false)
        #expect(d.showUnlockCommunityHint == true)
        #expect(d.communityQQGroup == "1136187351")
        #expect(d.unlockNoticeTitle == "")
        #expect(d.unlockNoticeBody == "")
        #expect(d.defaultFreeTabLibrary == true)
        #expect(d.pluginFeedRequireToken == false)

        // Round-trip via snake_case JSON
        let encoded = try JSONEncoder().encode(d)
        let dict = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(dict.count == 23)
        #expect(dict["gate_watch_local_transfer_enabled"] as? Bool == false)
        #expect(dict["community_qq_group"] as? String == "1136187351")

        // Partial JSON + ISO8601 cutoff falls back safely to secure defaults
        let partial = Data(#"{"gate_plugins_enabled":false,"legacy_grace_cutoff_at":"2027-02-01T00:00:00Z"}"#.utf8)
        let decoded = try JSONDecoder().decode(SponsorRemoteConfig.self, from: partial)
        #expect(decoded.gatePluginsEnabled == false)
        #expect(decoded.gateEnabled == true)
        #expect(decoded.defaultMaxDevices == 3)
        #expect(decoded.legacyGraceCutoffAt == 1_801_440_000)

        // Integer unix seconds and explicit null both decode cleanly
        let unixCutoff = Data(#"{"legacy_grace_cutoff_at":1801440000}"#.utf8)
        #expect(try JSONDecoder().decode(SponsorRemoteConfig.self, from: unixCutoff).legacyGraceCutoffAt == 1_801_440_000)
        let nullCutoff = Data(#"{"legacy_grace_cutoff_at":null}"#.utf8)
        #expect(try JSONDecoder().decode(SponsorRemoteConfig.self, from: nullCutoff).legacyGraceCutoffAt == nil)
    }

    @Test func deviceIdentityPersistsAndHandlesMissingEntitlement() {
        let keychain = InMemorySponsorKeychain()
        let first = SponsorDeviceIdentity(storage: keychain)
        let id1 = first.deviceID()
        #expect(id1.count == 64)
        #expect(id1.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) })

        // Reinstall with same local Keychain retains identical device ID
        let second = SponsorDeviceIdentity(storage: keychain)
        #expect(second.deviceID() == id1)

        // Session & trial flag persist via synchronizable Keychain
        let session = SponsorSession(subscriberID: "GC-112233", sessionToken: "tok_abc")
        first.saveSession(session)
        first.markTrialClaimed()
        #expect(second.loadSession() == session)
        #expect(second.hasClaimedTrial() == true)

        // Unsigned CLI Keychain (-34018) does not crash and stays stable in-process
        let unsigned = InMemorySponsorKeychain()
        unsigned.statusOverride = errSecMissingEntitlement
        let fallbackIdentity = SponsorDeviceIdentity(storage: unsigned)
        let fallbackID = fallbackIdentity.deviceID()
        #expect(fallbackID.count == 64)
        #expect(fallbackIdentity.deviceID() == fallbackID)
        fallbackIdentity.saveSession(session)
        #expect(fallbackIdentity.loadSession() == session)
    }

    @Test func apiErrorDecodingCoversDeviceLimitAndTrialErrors() {
        let deviceLimitBody = Data(#"""
        {
          "ok": false,
          "error_code": "device_limit_reached",
          "error": "设备数已达上限",
          "max_devices": 3,
          "devices": [
            {
              "device_id": "1111111111111111111111111111111111111111111111111111111111111111",
              "device_name": "iPhone 15",
              "os_version": "iOS 18.0",
              "app_version": "1.0.0",
              "bound_at": 1767360000,
              "last_seen_at": "2027-01-02T15:00:00Z",
              "is_current": false
            }
          ]
        }
        """#.utf8)
        let limitError = SponsorAPIClient.decodeError(statusCode: 409, headers: [:], data: deviceLimitBody)
        guard case .deviceLimitReached(let max, let devices, let msg) = limitError else {
            Issue.record("Expected deviceLimitReached, got \(limitError)")
            return
        }
        #expect(max == 3)
        #expect(devices.count == 1)
        #expect(devices[0].deviceName == "iPhone 15")
        #expect(msg == "设备数已达上限")

        #expect(SponsorAPIClient.decodeError(
            statusCode: 409,
            headers: [:],
            data: Data(#"{"error_code":"trial_already_claimed"}"#.utf8)
        ) == .trialAlreadyClaimed)

        #expect(SponsorAPIClient.decodeError(
            statusCode: 403,
            headers: [:],
            data: Data(#"{"error_code":"trial_disabled"}"#.utf8)
        ) == .trialDisabled)

        #expect(SponsorAPIClient.decodeError(
            statusCode: 400,
            headers: [:],
            data: Data(#"{"error_code":"invalid_code"}"#.utf8)
        ) == .invalidCode)

        #expect(SponsorAPIClient.decodeError(
            statusCode: 429,
            headers: ["Retry-After": "900"],
            data: Data(#"{"error":"too many"}"#.utf8)
        ) == .rateLimited(retryAfter: 900))
    }

    @Test @MainActor func offlineGraceClockRollbackAndCloudSwitchOverrides() async throws {
        let baseDate = Date(timeIntervalSince1970: 1_767_360_000)
        let clock = MutableClock(baseDate)
        let keychain = InMemorySponsorKeychain()
        let identity = SponsorDeviceIdentity(storage: keychain)
        let devID = identity.deviceID()
        let store = InMemorySponsorStateStore()
        let api = MockSponsorAPIClient()

        let iat = Int64(baseDate.timeIntervalSince1970)
        let leaseToken = try SponsorTestSigner.makeLeaseToken(
            dev: devID,
            plan: "subscription",
            iat: iat,
            exp: iat + 30 * 86_400,
            leaseExp: iat + 7 * 86_400
        )
        let configToken = try SponsorTestSigner.makeConfigToken(version: 1, iat: iat, config: .secureDefault)

        api.redeemHandler = { code, deviceID, _ in
            #expect(code == "GOCO-ABCD-EFGH-JKMN")
            #expect(deviceID == devID)
            return SponsorRedeemResponse(
                ok: true,
                subscriberID: "GC-8F3K2A",
                sessionToken: "sess_1",
                planType: "subscription",
                expiresAt: Date(timeIntervalSince1970: TimeInterval(iat + 30 * 86_400)),
                maxDevices: 3,
                revoked: false,
                leaseToken: leaseToken,
                devices: [],
                configToken: configToken
            )
        }

        let nc = NotificationCenter()
        var gateEvents: [String] = []
        let observer = nc.addObserver(forName: .gocoSponsorGateRequested, object: nil, queue: nil) { note in
            if let reason = note.object as? String { gateEvents.append(reason) }
        }
        defer { nc.removeObserver(observer) }

        let manager = SponsorEntitlementManager(
            apiClient: api,
            identity: identity,
            cacheStore: store,
            publicKeyProvider: { SponsorTestSigner.publicKeyHex },
            now: { clock.now() },
            notificationCenter: nc
        )

        // Default free state locks gated capabilities (watch local transfer defaults to unlocked)
        #expect(manager.status == .free)
        #expect(!manager.hasActiveEntitlement)
        #expect(!manager.canUsePlugins)
        #expect(!manager.canUseICloudSync)
        #expect(!manager.canPlayDownloadedPluginTracks)
        #expect(!manager.canSyncWatchOnlineAccounts)
        #expect(manager.canTransferLocalToWatch)
        #expect(manager.shouldDefaultToLibraryTab)
        #expect(!manager.shouldShowAboutSponsorEntry)
        #expect(manager.currentLeaseToken == nil)
        manager.requestGateUI(.plugins)
        #expect(gateEvents == [SponsorGateReason.plugins.rawValue])

        // Redeem activates entitlement & attaches Bearer header for built-in plugin feed host
        try await manager.redeem(code: "GOCO-ABCD-EFGH-JKMN")
        #expect(manager.status == .active)
        #expect(manager.hasActiveEntitlement)
        #expect(manager.canUsePlugins)
        #expect(manager.canUseICloudSync)
        #expect(manager.daysRemaining == 30)
        #expect(manager.reminderMessage == nil)
        #expect(!manager.shouldDefaultToLibraryTab)

        let builtInFeedURL = URL(string: "https://plugins.iodevo.com/index.json")!
        let thirdPartyURL = URL(string: "https://example.com/index.json")!
        #expect(manager.authorizationHeaderForPluginFeed(builtInFeedURL) == "Bearer \(leaseToken)")
        #expect(manager.authorizationHeaderForPluginFeed(thirdPartyURL) == nil)
        #expect(manager.canAccessBuiltInPluginFeedHost(builtInFeedURL))

        // Within 7-day offline grace -> still active (and reminder triggers within 3 days of exp)
        clock.advance(by: 6 * 86_400)
        api.refreshHandler = { _, _, _ in throw SponsorAPIError.network("offline") }
        await manager.handleForeground()
        #expect(manager.status == .active)
        #expect(!manager.clockTampered)

        // Advance past 7-day offline grace -> offlineExpired
        clock.advance(by: 2 * 86_400)
        await manager.handleForeground()
        #expect(manager.status == .offlineExpired)
        #expect(!manager.hasActiveEntitlement)
        #expect(!manager.canUsePlugins)
        #expect(manager.currentLeaseToken == nil)
        #expect(manager.reminderMessage != nil)

        // Clock rollback beyond 600s sets clockTampered = true and rejects offline trust
        let restoredStore = InMemorySponsorStateStore(store.state)
        let rollbackClock = MutableClock(baseDate.addingTimeInterval(-900))
        let rolledBack = SponsorEntitlementManager(
            apiClient: api,
            identity: identity,
            cacheStore: restoredStore,
            publicKeyProvider: { SponsorTestSigner.publicKeyHex },
            now: { rollbackClock.now() }
        )
        #expect(rolledBack.clockTampered)
        #expect(rolledBack.status == .offlineExpired)
        #expect(!rolledBack.hasActiveEntitlement)

        // Online refresh clears clockTampered
        let freshIat = iat + 8 * 86_400
        let freshLease = try SponsorTestSigner.makeLeaseToken(
            dev: devID,
            plan: "subscription",
            iat: freshIat,
            exp: freshIat + 2 * 86_400,
            leaseExp: freshIat + 2 * 86_400
        )
        api.refreshHandler = { _, _, _ in
            SponsorRefreshResponse(
                ok: true,
                subscriberID: "GC-8F3K2A",
                planType: "subscription",
                expiresAt: Date(timeIntervalSince1970: TimeInterval(freshIat + 2 * 86_400)),
                maxDevices: 3,
                revoked: false,
                leaseToken: freshLease,
                devices: [],
                configToken: nil
            )
        }
        await rolledBack.refreshNow()
        #expect(!rolledBack.clockTampered)
        #expect(rolledBack.status == .active)
        #expect(rolledBack.daysRemaining == 2)
        #expect(rolledBack.reminderMessage == "赞助权益还剩 2 天到期")

        // Cloud switch override: gate_enabled = false unlocks everything even when free
        var openConfig = SponsorRemoteConfig.secureDefault
        openConfig.gateEnabled = false
        openConfig.gateWatchLocalTransferEnabled = true
        openConfig.pluginFeedRequireToken = true
        openConfig.showAboutSponsorEntry = true
        let openConfigToken = try SponsorTestSigner.makeConfigToken(version: 2, iat: freshIat + 10, config: openConfig)
        let freeAPI = MockSponsorAPIClient()
        freeAPI.configHandler = { _ in SponsorConfigResponse(ok: true, configToken: openConfigToken, config: openConfig) }
        let freeManager = SponsorEntitlementManager(
            apiClient: freeAPI,
            identity: SponsorDeviceIdentity(storage: InMemorySponsorKeychain()),
            cacheStore: InMemorySponsorStateStore(),
            publicKeyProvider: { SponsorTestSigner.publicKeyHex },
            now: { Date(timeIntervalSince1970: TimeInterval(freshIat + 10)) }
        )
        await freeManager.bootstrap()
        #expect(freeManager.status == .free)
        #expect(freeManager.canUsePlugins)
        #expect(freeManager.canUseICloudSync)
        #expect(freeManager.canPlayDownloadedPluginTracks)
        #expect(freeManager.canSyncWatchOnlineAccounts)
        #expect(freeManager.canTransferLocalToWatch)
        #expect(freeManager.shouldShowAboutSponsorEntry)
        #expect(!freeManager.shouldDefaultToLibraryTab)
        #expect(freeManager.canAccessBuiltInPluginFeedHost(builtInFeedURL))
    }

    @Test @MainActor func feedTokenGateTrialLegacyGraceAndUnbindFlows() async throws {
        let nowDate = Date(timeIntervalSince1970: 1_767_360_000)
        let iat = Int64(nowDate.timeIntervalSince1970)
        let keychain = InMemorySponsorKeychain()
        let identity = SponsorDeviceIdentity(storage: keychain)
        let devID = identity.deviceID()
        let api = MockSponsorAPIClient()

        var strictConfig = SponsorRemoteConfig.secureDefault
        strictConfig.pluginFeedRequireToken = true
        strictConfig.newUserTrialAutoStart = true
        let strictConfigToken = try SponsorTestSigner.makeConfigToken(version: 3, iat: iat, config: strictConfig)
        let legacyLease = try SponsorTestSigner.makeLeaseToken(
            dev: devID,
            plan: "legacy_grace",
            iat: iat,
            exp: iat + 7 * 86_400,
            leaseExp: iat + 7 * 86_400
        )

        api.configHandler = { _ in SponsorConfigResponse(ok: true, configToken: strictConfigToken, config: strictConfig) }
        api.legacyGraceHandler = { _, _, count in
            #expect(count >= 1)
            return SponsorRedeemResponse(
                ok: true,
                subscriberID: "GC-LEGACY",
                sessionToken: "sess_legacy",
                planType: "legacy_grace",
                expiresAt: Date(timeIntervalSince1970: TimeInterval(iat + 7 * 86_400)),
                maxDevices: 3,
                revoked: false,
                leaseToken: legacyLease,
                devices: [
                    SponsorBoundDevice(
                        deviceID: devID,
                        deviceName: "Test",
                        osVersion: "iOS 18",
                        appVersion: "1.0",
                        boundAt: nowDate,
                        lastSeenAt: nowDate,
                        isCurrent: true
                    )
                ],
                configToken: strictConfigToken
            )
        }
        api.unbindHandler = { target, _, _ in
            #expect(target == devID)
            return SponsorDevicesResponse(ok: true, maxDevices: 3, devices: [])
        }

        let manager = SponsorEntitlementManager(
            apiClient: api,
            identity: identity,
            cacheStore: InMemorySponsorStateStore(),
            publicKeyProvider: { SponsorTestSigner.publicKeyHex },
            now: { nowDate }
        )

        // Pre-existing plugins claim legacy grace instead of auto-starting new user trial
        await manager.bootstrap(hasPreExistingPlugins: true)
        #expect(api.legacyGraceCalls == 1)
        #expect(api.startTrialCalls == 0)
        #expect(manager.status == .legacyGrace)
        #expect(manager.hasClaimedTrialLocally)
        #expect(manager.canAccessBuiltInPluginFeedHost(URL(string: "https://plugins.iodevo.com/index.json")!))

        // Unbinding current device immediately locks local access
        try await manager.unbindDevice(devID)
        #expect(manager.status == .free)
        #expect(!manager.canUsePlugins)
        #expect(!manager.canAccessBuiltInPluginFeedHost(URL(string: "https://plugins.iodevo.com/index.json")!))
    }

    @Test @MainActor func cloudSyncAndPluginGatesRespectSponsorEntitlement() async throws {
        let engine = CloudSyncEngine(
            containerIdentifier: "iCloud.com.iodevo.goco.test",
            cloudKitEnabled: true,
            useKVS: false,
            keychainService: "com.iodevo.goco.test.\(UUID().uuidString)",
            isEnabled: true,
            sponsorGate: { false }
        )
        #expect(await engine.checkAvailability() == false)
        #expect(try await engine.pullAccounts() == nil)
        #expect(try await engine.pullPlaybackCheckpoint() == nil)
        #expect(try await engine.pullPinList() == nil)
        #expect(try await engine.pullOfflineSyncConfig() == nil)
        await #expect(throws: CloudSyncEngine.CloudSyncError.self) {
            try await engine.pushAccounts(WatchAccountCloudPayload(accounts: [], updatedAt: Date()))
        }

        let identity = GoCoIdentity.derivedSponsorEndpointURL(from: URL(string: "https://feedback.goco.iodevo.com/v1/feedback")!)
        #expect(identity.absoluteString == "https://feedback.goco.iodevo.com/v1/sponsor")

        #if canImport(JavaScriptCore)
        let manager = PluginManager.shared
        #expect(manager.start("nonexistent") == nil)
        await manager.refreshIndexes()
        #expect(manager.indexError != nil)
        await #expect(throws: PluginManager.InstallError.self) {
            _ = try await manager.installFromBuiltInFeed(pluginID: "demo")
        }
        #endif
    }

    @Test @MainActor func redeemSendsStoredSessionTokenForRenewalStacking() async throws {
        let baseDate = Date(timeIntervalSince1970: 1_767_360_000)
        let iat = Int64(baseDate.timeIntervalSince1970)
        let keychain = InMemorySponsorKeychain()
        let identity = SponsorDeviceIdentity(storage: keychain)
        let devID = identity.deviceID()
        let existingSession = SponsorSession(subscriberID: "GC-ACTIVE", sessionToken: "sess_existing_123")
        identity.saveSession(existingSession)

        let api = MockSponsorAPIClient()
        let stackedLease = try SponsorTestSigner.makeLeaseToken(
            sub: "GC-ACTIVE",
            dev: devID,
            plan: "subscription",
            iat: iat,
            exp: iat + 60 * 86_400,
            leaseExp: iat + 7 * 86_400
        )
        api.redeemHandler = { _, _, _ in
            SponsorRedeemResponse(
                ok: true,
                subscriberID: "GC-ACTIVE",
                sessionToken: "sess_existing_123",
                planType: "subscription",
                expiresAt: Date(timeIntervalSince1970: TimeInterval(iat + 60 * 86_400)),
                maxDevices: 3,
                revoked: false,
                leaseToken: stackedLease,
                devices: [],
                configToken: nil
            )
        }

        let manager = SponsorEntitlementManager(
            apiClient: api,
            identity: identity,
            cacheStore: InMemorySponsorStateStore(),
            publicKeyProvider: { SponsorTestSigner.publicKeyHex },
            now: { baseDate }
        )

        try await manager.redeem(code: "GOCO-RENE-WALL-2345")
        #expect(api.capturedRedeemSessionTokens == ["sess_existing_123"])

        // Verify SponsorAPIClient sends Authorization: Bearer <session_token> on the wire
        final class RedeemStubURLProtocol: URLProtocol {
            private static let lock = NSLock()
            nonisolated(unsafe) private static var handlers: [String: (URLRequest) -> (HTTPURLResponse, Data)] = [:]

            static func register(prefix: String, handler: @escaping (URLRequest) -> (HTTPURLResponse, Data)) {
                lock.withLock { handlers[prefix] = handler }
            }

            static func unregister(prefix: String) {
                _ = lock.withLock { handlers.removeValue(forKey: prefix) }
            }

            override class func canInit(with request: URLRequest) -> Bool {
                guard let url = request.url else { return false }
                return lock.withLock { handlers.keys.contains(where: { url.absoluteString.hasPrefix($0) }) }
            }

            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                guard let url = request.url,
                      let handler = Self.lock.withLock({
                          Self.handlers.first(where: { url.absoluteString.hasPrefix($0.key) })?.value
                      })
                else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
                let (response, data) = handler(request)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        let baseURL = URL(string: "https://sponsor.test/\(UUID().uuidString)/v1/sponsor")!
        let prefix = baseURL.absoluteString
        let authLock = NSLock()
        var capturedAuthHeaders: [String?] = []
        let responseBody = try JSONSerialization.data(withJSONObject: [
            "ok": true,
            "subscriber_id": "GC-ACTIVE",
            "session_token": "sess_existing_123",
            "plan_type": "subscription",
            "expires_at": iat + 60 * 86_400,
            "max_devices": 3,
            "revoked": false,
            "lease_token": stackedLease,
            "devices": [],
        ])
        RedeemStubURLProtocol.register(prefix: prefix) { request in
            authLock.withLock {
                capturedAuthHeaders.append(request.value(forHTTPHeaderField: "Authorization"))
            }
            let http = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (http, responseBody)
        }
        defer { RedeemStubURLProtocol.unregister(prefix: prefix) }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [RedeemStubURLProtocol.self]
        let urlSession = URLSession(configuration: sessionConfig)
        defer { urlSession.finishTasksAndInvalidate() }
        let client = SponsorAPIClient(baseURLProvider: { baseURL }, session: urlSession)

        _ = try await client.redeem(
            code: "GOCO-RENE-WALL-2345",
            deviceID: devID,
            deviceName: "Test",
            osVersion: "iOS 18",
            appVersion: "1.0",
            replaceDeviceID: nil,
            sessionToken: "sess_existing_123"
        )
        _ = try await client.redeem(
            code: "GOCO-FRSH-CODE-2345",
            deviceID: devID,
            deviceName: "Test",
            osVersion: "iOS 18",
            appVersion: "1.0",
            replaceDeviceID: nil
        )
        let headers = authLock.withLock { capturedAuthHeaders }
        #expect(headers == ["Bearer sess_existing_123", nil])
    }
}
