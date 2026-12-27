// Adapted from XIaodou0416/Beans-Music (MIT); see ThirdPartyNotices/Beans-Music.md.
import Foundation
import Combine
import CommonCrypto
import os

 public final class KugouMusicAuth: ObservableObject {
     public static let shared = KugouMusicAuth()

    public var isLoggedIn: Bool { state.withLock { $0.isLoggedIn } }
    public var userId: String { state.withLock { $0.userId } }
    public var nickname: String { state.withLock { $0.nickname } }
    public var avatarURL: URL? { state.withLock { $0.avatarURL } }
    public var vipBadge: String? { state.withLock { $0.vipBadge } }

    private struct State: Sendable {
        var auth: [String: String] = [:]
        var isLoggedIn = false
        var userId = ""
        var nickname = ""
        var avatarURL: URL?
        var vipBadge: String?
        #if DEBUG
        var persistenceDisabled = false
        #endif
    }

    private let defaults = ProviderCredentialDefaults.shared
    private let key = "beans.kugou.auth.v2"
    private let state = OSAllocatedUnfairLock<State>(initialState: State())
    private let persistsSession: Bool

     public init(credentials: [String: String]? = nil) {
        persistsSession = credentials == nil
        if let saved = credentials ?? (defaults.dictionary(forKey: key) as? [String: String]) {
            state.withLock { s in
                s.auth = saved
                Self.applySnapshot(saved, to: &s)
            }
        }
    }

     public var exportedCredentials: [String: String] { state.withLock { $0.auth } }
     public func restore(_ value: [String: String]) { save(value) }

     public var token: String { state.withLock { $0.auth["token"] ?? "" } }
     public var mid: String { state.withLock { $0.auth["KUGOU_API_MID"] ?? $0.auth["mid"] ?? Self.defaultMid } }
     public var dfid: String { state.withLock { $0.auth["dfid"] ?? $0.auth["DFID"] ?? "-" } }
     public var guid: String { state.withLock { $0.auth["KUGOU_API_GUID"] ?? "" } }
     public var vipType: Int { state.withLock { Int($0.auth["vipType"] ?? $0.auth["vip_type"] ?? "0") ?? 0 } }

     public var cookieHeader: String {
        let current = state.withLock { $0.auth }
        let uid = (current["userid"] ?? current["user_id"] ?? "").filter(\.isNumber)
        let currentToken = current["token"] ?? ""
        let currentMid = current["KUGOU_API_MID"] ?? current["mid"] ?? Self.defaultMid
        let currentDFID = current["dfid"] ?? current["DFID"] ?? "-"
        let currentVIP = Int(current["vipType"] ?? current["vip_type"] ?? "0") ?? 0
        var items = [
            ("userid", uid),
            ("token", currentToken),
            ("KUGOU_API_MID", currentMid),
            ("dfid", currentDFID),
        ]
        if currentVIP > 0 {
            items.append(("vipType", "\(currentVIP)"))
            items.append(("viptype", "\(currentVIP)"))
        }
        return items
            .filter { !$0.1.isEmpty }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "; ")
    }

     public func prepareDevice() {
        let update: (auth: [String: String], shouldPersist: Bool)? = state.withLock { s in
            var next = s.auth
            _ = Self.ensureDevice(&next)
            guard next != s.auth else { return nil }
            s.auth = next
            return (next, shouldPersistLocked(s))
        }
        guard let update else { return }
        persistAndNotify(update.auth, shouldPersist: update.shouldPersist)
    }

     public func saveDeviceDFID(_ dfid: String) {
        guard !dfid.isEmpty else { return }
        let update: (auth: [String: String], shouldPersist: Bool)? = state.withLock { s in
            guard s.auth["dfid"] != dfid else { return nil }
            s.auth["dfid"] = dfid
            return (s.auth, shouldPersistLocked(s))
        }
        guard let update else { return }
        persistAndNotify(update.auth, shouldPersist: update.shouldPersist)
    }

     public func logout() {
        if Thread.isMainThread { objectWillChange.send() }
        state.withLock { s in
            s.auth = [:]
            s.isLoggedIn = false
            s.userId = ""
            s.nickname = ""
            s.avatarURL = nil
            s.vipBadge = nil
        }
        if persistsSession { defaults.removeObject(forKey: key) }
        notifyMain(postUpdate: persistsSession)
    }

    #if DEBUG
    /// 仅供联网测试：在内存中使用给定账号，之后的任何更新都不写入钥匙串。
     public func useInMemoryForTesting(_ value: [String: String]) {
        if Thread.isMainThread { objectWillChange.send() }
        state.withLock { s in
            s.persistenceDisabled = true
            s.auth = value
            Self.applySnapshot(value, to: &s)
        }
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
        }
    }
    #endif

    private func shouldPersistLocked(_ s: State) -> Bool {
        #if DEBUG
        return persistsSession && !s.persistenceDisabled
        #else
        return persistsSession
        #endif
    }

    private func save(_ value: [String: String]) {
        if Thread.isMainThread { objectWillChange.send() }
        let shouldPersist = state.withLock { s -> Bool in
            s.auth = value
            Self.applySnapshot(value, to: &s)
            return shouldPersistLocked(s)
        }
        persistAndNotify(value, shouldPersist: shouldPersist)
    }

    private func persistAndNotify(_ value: [String: String], shouldPersist: Bool) {
        if shouldPersist { defaults.set(value, forKey: key) }
        notifyMain(postUpdate: persistsSession)
    }

    private func notifyMain(postUpdate: Bool) {
        if Thread.isMainThread {
            if postUpdate { NotificationCenter.default.post(name: .kugouLoginDidUpdate, object: nil) }
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.objectWillChange.send()
                if postUpdate { NotificationCenter.default.post(name: .kugouLoginDidUpdate, object: nil) }
            }
        }
    }

    private static func applySnapshot(_ value: [String: String], to s: inout State) {
        let nextUserId = (value["userid"] ?? value["user_id"] ?? "").filter(\.isNumber)
        let token = value["token"] ?? ""
        let nextIsLoggedIn = !nextUserId.isEmpty && !token.isEmpty
        let nextNickname = value["nickname"]?.removingPercentEncoding ?? value["nickname"] ?? ""
        let nextAvatarURL = URL(string: value["avatar"] ?? "")
        let vip = Int(value["vipType"] ?? value["vip_type"] ?? "0") ?? 0

        if s.userId != nextUserId { s.userId = nextUserId }
        if s.isLoggedIn != nextIsLoggedIn { s.isLoggedIn = nextIsLoggedIn }
        if s.nickname != nextNickname { s.nickname = nextNickname }
        if s.avatarURL != nextAvatarURL { s.avatarURL = nextAvatarURL }
        let nextBadge = vip > 0 ? "VIP" : nil
        if s.vipBadge != nextBadge { s.vipBadge = nextBadge }
    }

    @discardableResult
     public static func ensureDevice(_ obj: inout [String: String]) -> [String: String] {
        let guid = obj["KUGOU_API_GUID"] ?? UUID().uuidString
        obj["KUGOU_API_GUID"] = guid
        obj["KUGOU_API_MID"] = obj["KUGOU_API_MID"] ?? calculateMid(seed: guid)
        obj["KUGOU_API_MAC"] = obj["KUGOU_API_MAC"] ?? randomString(12)
        obj["KUGOU_API_DEV"] = obj["KUGOU_API_DEV"] ?? randomString(16)
        return obj
    }

    private static var defaultMid: String {
        calculateMid(seed: "comusic-kugou")
    }

    private static func calculateMid(seed: String) -> String {
        let hex = Data(seed.utf8).md5Hex()
        let prefix = String(hex.prefix(15))
        if let value = UInt64(prefix, radix: 16) { return "\(value)" }
        return hex
    }

    private static func randomString(_ length: Int) -> String {
        let chars = Array("1234567890ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return String((0..<length).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }
}
