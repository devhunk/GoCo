import CloudKit
import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Auth and security regressions")
struct AuthAndSecurityRegressionTests {
    // MARK: - GoCoIdentity.validatedFeedbackEndpointURL

    @Test func feedbackEndpointAcceptsValidHTTPSAndTrimsWhitespace() {
        let url = GoCoIdentity.validatedFeedbackEndpointURL("  https://feedback.goco.iodevo.com/v1/feedback \n")
        #expect(url?.absoluteString == "https://feedback.goco.iodevo.com/v1/feedback")
    }

    @Test func feedbackEndpointRejectsInsecureAndMalformedValues() {
        let rejected: [String?] = [
            nil,
            "",
            "   ",
            "$(GOCO_FEEDBACK_ENDPOINT)",
            "http://feedback.goco.iodevo.com/v1/feedback",
            "http://example.com/v1/feedback",
            "ftp://feedback.goco.iodevo.com/v1/feedback",
            "javascript:alert(1)",
            "https://user:pass@feedback.goco.iodevo.com/v1/feedback",
            "https://",
        ]
        for candidate in rejected {
            #expect(GoCoIdentity.validatedFeedbackEndpointURL(candidate) == nil, "Expected rejection for \(String(describing: candidate))")
        }
    }

    @Test func feedbackEndpointAllowsLoopbackHTTPOnyInDebug() {
        let localhost = GoCoIdentity.validatedFeedbackEndpointURL("http://localhost:8787/v1/feedback")
        let loopback = GoCoIdentity.validatedFeedbackEndpointURL("http://127.0.0.1:8787/v1/feedback")
        #if DEBUG
        #expect(localhost?.absoluteString == "http://localhost:8787/v1/feedback")
        #expect(loopback?.absoluteString == "http://127.0.0.1:8787/v1/feedback")
        #else
        #expect(localhost == nil)
        #expect(loopback == nil)
        #endif
    }

    // MARK: - KugouMusicAPI.validatedUploadBaseURL

    @Test func kugouUploadHostForcesHTTPSAndAllowlistsDomains() {
        #expect(KugouMusicAPI.validatedUploadBaseURL("bssulbig.kugou.com") == "https://bssulbig.kugou.com")
        #expect(KugouMusicAPI.validatedUploadBaseURL("http://bssul.kugou.com") == "https://bssul.kugou.com")
        #expect(KugouMusicAPI.validatedUploadBaseURL("https://upload.kugou.com/") == "https://upload.kugou.com")
        #expect(KugouMusicAPI.validatedUploadBaseURL("http://static.kgimg.com:80") == "https://static.kgimg.com")
        #expect(KugouMusicAPI.validatedUploadBaseURL("https://static.kgimg.com:443") == "https://static.kgimg.com")
        #expect(KugouMusicAPI.validatedUploadBaseURL("kugou.com") == "https://kugou.com")
        #expect(KugouMusicAPI.validatedUploadBaseURL("kgimg.com") == "https://kgimg.com")
    }

    @Test func kugouUploadHostRejectsUnsafeInputs() {
        let rejected = [
            "",
            "   ",
            "//upload.kugou.com",
            "ftp://upload.kugou.com",
            "https://evil.com",
            "evil-kugou.com",
            "kugou.com.evil.com",
            "notkgimg.com",
            "user@upload.kugou.com",
            "https://user:pass@upload.kugou.com",
            "upload.kugou.com?foo=bar",
            "upload.kugou.com#fragment",
            "upload.kugou.com/arbitrary/path",
            "https://..kugou.com",
        ]
        for candidate in rejected {
            #expect(KugouMusicAPI.validatedUploadBaseURL(candidate) == nil, "Expected rejection for \(candidate)")
        }
    }

    // MARK: - CloudSyncEngine encrypted payload compatibility

    @Test @MainActor func cloudSyncUsesDistinctEncryptedPayloadKeyAndClearsLegacyKey() {
        let record = CKRecord(recordType: CloudSyncEngine.RecordType.accountCredential)
        let legacy = Data("legacy-plaintext".utf8)
        let updated = Data("new-encrypted".utf8)

        record["payload"] = legacy as CKRecordValue
        #expect(CloudSyncEngine.readPayload(from: record) == legacy)

        CloudSyncEngine.writeEncryptedPayload(updated, to: record)
        #expect(record["payload"] == nil)
        #expect(record.encryptedValues["encryptedPayload"] as? Data == updated)
        #expect(CloudSyncEngine.readPayload(from: record) == updated)
    }

    @Test @MainActor func cloudSyncPrefersEncryptedPayloadOverLegacyFallback() {
        let record = CKRecord(recordType: CloudSyncEngine.RecordType.playbackCheckpoint)
        let legacy = Data("old".utf8)
        let encrypted = Data("new".utf8)
        record["payload"] = legacy as CKRecordValue
        record.encryptedValues["encryptedPayload"] = encrypted as CKRecordValue
        #expect(CloudSyncEngine.readPayload(from: record) == encrypted)
    }

    // MARK: - Auth thread safety

    @Test func kugouAuthHandlesConcurrentReadsAndWrites() async {
        let auth = KugouMusicAuth(credentials: ["userid": "1001", "token": "init"])
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<24 {
                group.addTask {
                    auth.prepareDevice()
                    auth.saveDeviceDFID("dfid-\(i)")
                    auth.restore(["userid": "\(1000 + i)", "token": "tok-\(i)", "vipType": "\(i % 2)"])
                    _ = auth.exportedCredentials
                    _ = auth.token
                    _ = auth.mid
                    _ = auth.dfid
                    _ = auth.guid
                    _ = auth.vipType
                    _ = auth.cookieHeader
                    if i % 5 == 0 { auth.logout() }
                }
            }
        }
        #expect(auth.exportedCredentials["token"] != nil || auth.token.isEmpty)
    }

    @Test func qqAuthHandlesConcurrentReadsAndWrites() async {
        let auth = QQMusicAuth(persistsSession: false)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<24 {
                group.addTask {
                    auth.importCookies([
                        "uin": "o\(10000 + i)",
                        "qqmusic_key": "key-\(i)",
                        "p_skey": "pskey-\(i)",
                    ], nickname: "User \(i)")
                    _ = auth.exportedCredentials
                    _ = auth.uin
                    _ = auth.playlistUin
                    _ = auth.playlistIdentityCandidates
                    _ = auth.gtk
                    _ = auth.loginKey
                    _ = auth.collectionCredential
                    _ = auth.cookieHeader
                    _ = auth.playlistCookieHeader
                    _ = auth.credentialExpiry
                    _ = auth.canRenewCredential
                    if i % 5 == 0 { auth.logout() }
                }
            }
        }
        #expect(auth.cookieHeader.isEmpty || auth.cookieHeader.contains("qqmusic_key="))
    }

    @Test func musicProviderContextHandlesConcurrentUpdates() async {
        let suiteName = "com.iodevo.goco.tests.provider-context.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let context = MusicProviderContext(provider: .netease, defaults: defaults)
        let providers: [MusicProvider] = [.netease, .qq, .kugou, .qishui, .bilibili]
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<40 {
                let target = providers[i % providers.count]
                group.addTask {
                    context.activate(target)
                    context.fmProvider = i.isMultiple(of: 2) ? target : nil
                    _ = context.current
                    _ = context.ticket
                    _ = context.fmProvider
                }
            }
        }
        #expect(providers.contains(context.current))
    }

    @Test func offMainAuthUpdatesAreImmediatelyVisibleWithoutMainSync() async {
        let qq = QQMusicAuth(persistsSession: false)
        let kugou = KugouMusicAuth(credentials: [:])
        let visible = await Task.detached { () -> (Bool, String, Bool, String) in
            qq.importCookies(["uin": "o99999", "qqmusic_key": "k"], nickname: "QQUser")
            kugou.restore(["userid": "42", "token": "t", "nickname": "KGUser"])
            return (qq.isLoggedIn, qq.nickname, kugou.isLoggedIn, kugou.userId)
        }.value
        #expect(visible.0 == true)
        #expect(visible.1 == "QQUser")
        #expect(visible.2 == true)
        #expect(visible.3 == "42")
    }
}
