import Foundation
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

private final class NeteasePhoneLoginProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        let status: Int
        let headers: [String: String]
        let body: [String: Any]

        init(status: Int = 200, headers: [String: String] = [:], body: [String: Any]) {
            self.status = status
            self.headers = headers
            self.body = body
        }
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var replies: [Reply]
        var requests: [URLRequest] = []

        init(replies: [Reply]) {
            self.replies = replies
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State(replies: [])

    static func prepare(_ replies: [Reply]) -> NeteaseClient {
        lock.withLock { state = State(replies: replies) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Self.self]
        return NeteaseClient(configuration: configuration, persistsCookies: false)
    }

    static var requests: [URLRequest] {
        lock.withLock { state.requests }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply: Reply = {
            Self.lock.lock()
            defer { Self.lock.unlock() }
            Self.state.requests.append(request)
            return Self.state.replies.isEmpty
                ? Reply(body: ["code": 500, "message": "missing fixture"])
                : Self.state.replies.removeFirst()
        }()
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: reply.status,
            httpVersion: nil,
            headerFields: reply.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(
            self,
            didLoad: try! JSONSerialization.data(withJSONObject: reply.body)
        )
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("NetEase phone login", .serialized)
struct NeteasePhoneLoginTests {
    @Test func normalizesMainlandPhoneNumbersAndCodes() {
        #expect(NeteaseAPI.mainlandPhone("138 0013 8000") == "13800138000")
        #expect(NeteaseAPI.mainlandPhone("+86 13800138000") == "13800138000")
        #expect(NeteaseAPI.mainlandPhone("008613800138000") == "13800138000")
        #expect(NeteaseAPI.mainlandPhone("23800138000") == nil)
        #expect(NeteaseAPI.mainlandPhone("1380013800") == nil)
        #expect(NeteaseAPI.smsCode(" 123 456 ") == "123456")
        #expect(NeteaseAPI.smsCode("123") == nil)
        #expect(NeteaseAPI.smsCode("123456789") == nil)
    }

    @Test func buildsTheSmsAndLoginPayloadsExpectedByNetEase() {
        let sms = NeteaseAPI.smsCodePayload(phone: "13800138000", countryCode: "86")
        #expect(sms["ctcode"] == "86")
        #expect(sms["cellphone"] == "13800138000")
        #expect(sms["secrete"] == "music_middleuser_pclogin")

        let login = NeteaseAPI.cellphoneLoginPayload(
            phone: "13800138000",
            captcha: "123456",
            countryCode: "86"
        )
        #expect(login["type"] == "1")
        #expect(login["https"] == "true")
        #expect(login["phone"] == "13800138000")
        #expect(login["countrycode"] == "86")
        #expect(login["captcha"] == "123456")
        #expect(login["remember"] == "true")
        #expect(login["secureCaptcha"] == "")
    }

    @Test func sendsTheCodeThroughWeapiAndStartsTheCooldown() async throws {
        let client = NeteasePhoneLoginProtocol.prepare([
            .init(body: ["code": 200])
        ])
        let cooldown = try await NeteaseAPI.sendSMSCode(
            phone: "13800138000",
            using: client
        )
        #expect(cooldown == 60)
        let request = try #require(NeteasePhoneLoginProtocol.requests.first)
        #expect(request.url?.path == "/weapi/sms/captcha/sent")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
    }

    @Test func isolatedLoginCapturesItsOwnCookieWithoutTouchingTheActiveClient() async throws {
        let active = NeteaseClient(configuration: .ephemeral, persistsCookies: false)
        active.setCookies(["MUSIC_U": "synthetic-active-session"])
        let isolated = NeteasePhoneLoginProtocol.prepare([
            .init(
                headers: ["Set-Cookie": "MUSIC_U=synthetic-sms-session; Path=/; Secure"],
                body: ["code": 200]
            )
        ])
        try await NeteaseAPI.loginCellphone(
            phone: "+86 13800138000",
            captcha: "123456",
            using: isolated
        )
        #expect(isolated.cookie(named: "MUSIC_U") == "synthetic-sms-session")
        #expect(active.cookie(named: "MUSIC_U") == "synthetic-active-session")
        let request = try #require(NeteasePhoneLoginProtocol.requests.first)
        #expect(request.url?.path == "/api/w/login/cellphone")
        #expect(request.httpMethod == "POST")
    }

    @Test func loginWithoutAnAuthCookieFailsExplicitly() async {
        let client = NeteasePhoneLoginProtocol.prepare([
            .init(body: ["code": 200])
        ])
        do {
            try await NeteaseAPI.loginCellphone(
                phone: "13800138000",
                captcha: "123456",
                using: client
            )
            Issue.record("expected a missing-credential error")
        } catch {
            #expect(error.localizedDescription == "登录成功但未取得账号凭证，请重试")
        }
    }

    @Test func rejectedSmsLoginSurfacesTheServerMessage() async {
        let client = NeteasePhoneLoginProtocol.prepare([
            .init(body: ["code": 503, "message": "验证码错误"])
        ])
        do {
            try await NeteaseAPI.loginCellphone(
                phone: "13800138000",
                captcha: "000000",
                using: client
            )
            Issue.record("expected the server to reject the code")
        } catch {
            #expect(error.localizedDescription == "验证码错误")
        }
    }
}
