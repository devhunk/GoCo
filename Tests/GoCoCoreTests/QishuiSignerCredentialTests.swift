import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

// The Qishui signer is a third-party service over plain HTTP. It only has to
// mint request signatures, and it used to receive the live account session in
// the Cookie header of the POST body. These tests pin the split: the outgoing
// request keeps the account cookie, the signer body can never hold it.

@Suite @MainActor struct QishuiSignerCredentialTests {
    private static let sentinel = "SENTINEL_SESSION_MUST_NOT_LEAK"

    /// A live-looking session: every cookie name `accountCookie` emits, each
    /// carrying the sentinel so any one of them reaching the signer is visible.
    private static func account() -> [String: String] {
        let names = ["sessionid", "sessionid_ss", "sid_guard", "sid_tt", "uid_tt", "uid_tt_ss",
                     "ssid_ucp_v1", "session_tlb_tag", "passport_csrf_token"]
        let cookies = names.map { "\($0)=\(sentinel)" }.joined(separator: "; ")
        return ["userid": "42", "sessionid": sentinel, "cookie": cookies]
    }

    @Test func signerBodyNeverCarriesTheAccountSession() throws {
        let account = Self.account()
        let body = Data(#"{"track_id":"7079108541549643812"}"#.utf8)
        let outgoing = QishuiMusicAPI.pcRequestHeaders(account: account, body: body)
        let signer = try QishuiMusicAPI.signerPayload(
            url: "https://api.qishui.com/luna/pc/track_v2?aid=386088", method: "POST",
            body: String(decoding: body, as: UTF8.self), headers: outgoing, timestamp: 1_800_000_000_000)
        let text = String(decoding: signer, as: UTF8.self)

        #expect(!text.contains(Self.sentinel))
        for name in ["sessionid_ss", "sid_guard", "sid_tt", "uid_tt", "uid_tt_ss",
                     "ssid_ucp_v1", "session_tlb_tag", "passport_csrf_token"] {
            #expect(!text.contains(name))
        }
        let json = try #require(try JSONSerialization.jsonObject(with: signer) as? [String: Any])
        let headers = try #require(json["headers"] as? [String: String])
        #expect(headers["Cookie"] == QishuiMusicAPI.signerPlaceholderCookie)
    }

    @Test func signerCookiesAreThePlaceholderWhateverTheCallerPasses() throws {
        // Even a caller that hands the signer the outgoing headers cannot leak:
        // the Cookie key is the one thing `signerPayload` refuses to copy.
        let leaked = ["Cookie": "sessionid=" + Self.sentinel, "X-SS-STUB": "ABC"]
        let signer = try QishuiMusicAPI.signerPayload(
            url: "https://api.qishui.com/luna/pc/me", method: "GET", body: "",
            headers: leaked, timestamp: 1_800_000_000_000)
        let text = String(decoding: signer, as: UTF8.self)
        let json = try #require(try JSONSerialization.jsonObject(with: signer) as? [String: Any])
        let headers = try #require(json["headers"] as? [String: String])

        #expect(!text.contains(Self.sentinel))
        #expect(headers["Cookie"] == QishuiMusicAPI.signerPlaceholderCookie)
        #expect(headers["X-SS-STUB"] == "ABC")
        #expect(QishuiMusicAPI.signerPlaceholderCookie.contains(Self.sentinel) == false)
    }

    @Test func outgoingRequestStillCarriesTheAccountCookie() throws {
        let account = Self.account()
        let anonymous = QishuiMusicAPI.pcRequestHeaders(account: [:], body: nil)
        #expect(anonymous["Cookie"] == nil)

        // A JSON body adds the stub Qishui checks; the cookie rides along either way.
        let body = try JSONSerialization.data(withJSONObject: ["track_id": "1"])
        let signedHeaders = QishuiMusicAPI.pcRequestHeaders(account: account, body: body)
        let cookie = try #require(signedHeaders["Cookie"])
        #expect(cookie.contains("sessionid=" + Self.sentinel))
        #expect(cookie.contains("sid_tt=" + Self.sentinel))
        #expect(signedHeaders["X-SS-STUB"] == body.md5Hex().uppercased())

        let getHeaders = QishuiMusicAPI.pcRequestHeaders(account: account, body: nil)
        #expect(getHeaders["Cookie"] == cookie)
        #expect(getHeaders["X-SS-STUB"] == nil)
    }

    @Test func configuredSignerEndpointHonoursOverrideAndRejectsGarbage() throws {
        #expect(QishuiMusicAPI.signerEndpoint("")?.absoluteString == QishuiMusicAPI.defaultSignerURL)
        #expect(QishuiMusicAPI.signerEndpoint("   ")?.absoluteString == QishuiMusicAPI.defaultSignerURL)
        let https = "https://signer.example.com/sign"
        #expect(QishuiMusicAPI.signerEndpoint(https)?.absoluteString == https)
        #expect(QishuiMusicAPI.signerEndpoint("  " + https + "\n")?.absoluteString == https)

        // A malformed value must resolve to nil — signing then reports
        // `QishuiError.signerFailed` — and must never trap.
        for garbage in ["not a url", "signer.example.com/sign", "https:///sign", "ftp://signer.example.com/sign"] {
            #expect(QishuiMusicAPI.signerEndpoint(garbage) == nil)
        }
        let settings = SettingsManager.shared
        let saved = settings.qishuiSignerURL
        defer { settings.qishuiSignerURL = saved }
        settings.qishuiSignerURL = "not a url"
        #expect(UserDefaults.standard.string(forKey: SettingsManager.Keys.qishuiSignerURL) == "not a url")
        #expect(QishuiMusicAPI.signerEndpoint(settings.qishuiSignerURL) == nil)
        settings.qishuiSignerURL = https
        #expect(QishuiMusicAPI.signerEndpoint(settings.qishuiSignerURL)?.absoluteString == https)
    }
}
