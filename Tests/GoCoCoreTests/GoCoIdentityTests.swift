import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite("GoCo product isolation")
struct GoCoIdentityTests {
    @Test func releasesAndDevelopmentHaveSeparateNamespaces() {
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco") == "com.iodevo.goco")
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco.watchkitapp") == "com.iodevo.goco")
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco.widgets") == "com.iodevo.goco")
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco.dev") == "com.iodevo.goco.dev")
        #expect(GoCoIdentity.namespace(for: "com.iodevo.goco.dev.watchkitapp.widgets") == "com.iodevo.goco.dev")
        #expect(GoCoIdentity.syncDirectoryName(for: "com.iodevo.goco") == "GoCo")
        #expect(GoCoIdentity.syncDirectoryName(for: "com.iodevo.goco.dev") == "GoCo Dev")
        // Fail-closed: a bundle identifier the product table does not know gets
        // its own namespace instead of being folded into the release one, and a
        // process with no identifier at all is never the release namespace.
        #expect(GoCoIdentity.namespace(for: "sb.moe.kumone.dev") == "sb.moe.kumone.dev")
        #expect(GoCoIdentity.namespace(for: nil) == "com.iodevo.goco.tests")
        #expect(GoCoPaths.applicationSupport.lastPathComponent == GoCoIdentity.namespace)
        #expect(GoCoPaths.imageCache.path.contains(GoCoIdentity.namespace + "/images"))
    }

    @Test func unreleasedRepositoryHasAnUnderstandableResponse() throws {
        let url = try #require(URL(string: "https://api.github.com/repos/iodevo/GoCo/releases/latest"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil))
        #expect(throws: ReleaseChecker.UpdateError.self) {
            try ReleaseChecker.parseLatest(data: Data(), response: response)
        }
    }

    @Test func newReleaseUsesGoCoAsset() throws {
        let url = try #require(URL(string: "https://api.github.com/repos/iodevo/GoCo/releases/latest"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let payload = Data(#"{"tag_name":"v0.1.1","html_url":"https://github.com/iodevo/GoCo/releases/tag/v0.1.1","assets":[{"name":"GoCo-iOS-0.1.1.ipa","browser_download_url":"https://github.com/iodevo/GoCo/releases/download/v0.1.1/GoCo-iOS-0.1.1.ipa"}]}"#.utf8)
        let release = try ReleaseChecker.parseLatest(data: payload, response: response)
        #expect(release.version == "0.1.1")
        #expect(release.ipaURL?.lastPathComponent == "GoCo-iOS-0.1.1.ipa")
    }
    @MainActor @Test func loginTransferRejectsOtherProductBeforeCredentialAccess() throws {
        let account = MusicAccount(id: "netease:42", provider: .netease, userID: "42",
                                   nickname: "Fixture", credentials: ["MUSIC_U": "synthetic"])
        let encoder = JSONEncoder()
        let old = MusicAccountManager.LoginTransfer(format: "kumone-login", version: 1, accounts: [account])
        let text = String(decoding: try encoder.encode(old), as: UTF8.self)
        #expect(throws: (any Error).self) { try MusicAccountManager.decodeLoginTransfer(text) }
        let current = MusicAccountManager.LoginTransfer(format: "comusic-login", version: 1, accounts: [account])
        let accepted = try MusicAccountManager.decodeLoginTransfer(String(decoding: try encoder.encode(current), as: UTF8.self))
        #expect(accepted.accounts.first?.id == "netease:42")
    }
    @Test func requestEncryptionRetainsUpstreamProtocolConstants() {
        let result = NeteaseCrypto.weapi(payload: Data("{}".utf8))
        #expect(result["params"] == "5mw8zRQyOCBTOQT0PwAPQxLmYc/qef/kC0BeaiRwIKA=")
        #expect(result["encSecKey"]?.count == 256)
    }
}
