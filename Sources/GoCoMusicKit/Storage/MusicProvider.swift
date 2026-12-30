import Combine
import CryptoKit
import Foundation
import os
import Security

public struct MusicProvider: RawRepresentable, Hashable, Codable, CaseIterable, Identifiable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init?(rawValue: String) {
        guard Self.isValid(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    private init(known rawValue: String) { self.rawValue = rawValue }

    public static func isValid(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" || $0 == "."
        }
    }

    public static let netease = MusicProvider(known: "netease")
    public static let qq = MusicProvider(known: "qq")
    public static let kugou = MusicProvider(known: "kugou")
    public static let qishui = MusicProvider(known: "qishui")
    public static let bilibili = MusicProvider(known: "bilibili")
    /// Legacy built-in provider kept for backward decoding of persisted playlists and tracks.
    public static let bodian = MusicProvider(known: "bodian")

    public static let builtIn: [MusicProvider] = []
    public static let legacy: [MusicProvider] = [.netease, .qq, .kugou, .qishui, .bilibili, .bodian]

    public static let builtInSourcesDidChange = Notification.Name("goco.builtInSourcesDidChange")
    private static let removedBuiltInKey = "music.removedBuiltInProviders"
    private static let removedBuiltInLock = OSAllocatedUnfairLock()

    public static var removedBuiltIn: Set<MusicProvider> {
        removedBuiltIn(in: .standard)
    }

    public static func removedBuiltIn(in defaults: UserDefaults) -> Set<MusicProvider> {
        removedBuiltInLock.withLock {
            let raw = defaults.stringArray(forKey: removedBuiltInKey) ?? []
            return Set(raw.compactMap(MusicProvider.init(rawValue:))).intersection(builtIn)
        }
    }

    public static var activeBuiltIn: [MusicProvider] {
        activeBuiltIn(in: .standard)
    }

    public static func activeBuiltIn(in defaults: UserDefaults) -> [MusicProvider] {
        let removed = removedBuiltIn(in: defaults)
        return builtIn.filter { !removed.contains($0) }
    }

    public static func setBuiltInRemoved(_ provider: MusicProvider, removed: Bool, in defaults: UserDefaults = .standard) {
        guard builtIn.contains(provider) else { return }
        let changed = removedBuiltInLock.withLock { () -> Bool in
            var current = Set((defaults.stringArray(forKey: removedBuiltInKey) ?? [])
                .compactMap(MusicProvider.init(rawValue:))).intersection(builtIn)
            let updated: Bool
            if removed {
                updated = current.insert(provider).inserted
            } else {
                updated = current.remove(provider) != nil
            }
            if updated {
                defaults.set(current.map(\.rawValue).sorted(), forKey: removedBuiltInKey)
            }
            return updated
        }
        if changed && defaults === UserDefaults.standard {
            NotificationCenter.default.post(name: builtInSourcesDidChange, object: nil)
        }
    }

    /// Active built-in providers first, followed by installed plugin providers.
    public static var allCases: [MusicProvider] { activeBuiltIn + PluginSourceDirectory.shared.providers }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let value = MusicProvider(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid platform id \(raw)"))
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var id: String { rawValue }
    public var description: String { rawValue }
    public var isBuiltIn: Bool { Self.builtIn.contains(self) }
    public var isBuiltInNetease: Bool { isBuiltIn && self == .netease }
    public var usesNativeClient: Bool {
        #if os(watchOS)
        return Self.legacy.contains(self)
        #else
        return isBuiltIn
        #endif
    }
    public var usesNativeNetease: Bool { usesNativeClient && self == .netease }
    public var supportsFavoriteChanges: Bool { supports(.favoriteChanges) }
    /// NetEase's playlistChanges covers track edits only; renaming is wired per platform.
    public var supportsPlaylistRename: Bool {
        if usesNativeClient { return self != .netease && supports(.playlistChanges) }
        return PluginSourceDirectory.shared.descriptor(for: self)?.features.contains(.playlistChanges) == true
    }

    @MainActor
    public static func hasLiveSession(_ provider: MusicProvider) -> Bool {
#if canImport(JavaScriptCore)
        if !provider.isBuiltIn { return PluginManager.shared.adapter(for: provider)?.hasSession == true }
#else
        if !provider.usesNativeClient { return false }
#endif
        switch provider {
        case .netease: return NeteaseClient.shared.isLoggedIn
        case .qq: return QQMusicAuth.shared.isLoggedIn
        case .qishui: return QishuiMusicAPI.shared.isLoggedIn
        case .bilibili: return BilibiliMusicAPI.shared.isLoggedIn
        case .bodian: return BodianMusicAPI.shared.isLoggedIn
        case .kugou: return KugouMusicAuth.shared.isLoggedIn
        default: return false
        }
    }

    public var name: String {
        switch self {
        case .netease: return "网易云音乐"
        case .qq: return "QQ 音乐"
        case .kugou: return "酷狗音乐"
        case .qishui: return "汽水音乐"
        case .bilibili: return "哔哩哔哩"
        case .bodian: return "波点音乐"
        default: return PluginSourceDirectory.shared.descriptor(for: self)?.name ?? rawValue
        }
    }
}

/// Readable by networking code without depending on the UI's executor.
 public final class MusicProviderContext: @unchecked Sendable {
     public static let shared = MusicProviderContext()
    private struct State: Sendable {
        var provider: MusicProvider
        var revision = UUID()
        var fmSource: MusicProvider?
    }
    private let state: OSAllocatedUnfairLock<State>
    private let defaults: UserDefaults
     public init(provider: MusicProvider? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.string(forKey: "music.provider").flatMap(MusicProvider.init(rawValue:))
        let initial = provider ?? saved.flatMap { candidate in
            MusicProvider.activeBuiltIn.contains(candidate) || PluginSourceDirectory.shared.descriptor(for: candidate) != nil ? candidate : nil
        } ?? MusicProvider.activeBuiltIn.first ?? .netease
        self.state = OSAllocatedUnfairLock(initialState: State(provider: initial))
    }
    /// Aggregated loading talks to several platforms at once. Work inside a scope
    /// reads its own platform as `current`; everything else keeps the active one.
    @TaskLocal public static var scoped: MusicProvider?
     public var current: MusicProvider { Self.scoped ?? state.withLock { $0.provider } }

     public static func scope<T>(_ provider: MusicProvider, isolation: isolated (any Actor)? = #isolation,
                         _ operation: () async throws -> T) async rethrows -> T {
        try await $scoped.withValue(provider, operation: operation, isolation: isolation)
    }

    /// The platform whose personal FM is playing.
     public var fmProvider: MusicProvider? {
        get { state.withLock { $0.fmSource } }
        set { state.withLock { $0.fmSource = newValue } }
    }
    /// The platform a request for `id` must use, or nil when it is already current.
    public func route(for id: Int?) async -> MusicProvider? {
        guard let id,
              let owner = await PlatformMusicAPI.shared.provider(ofID: id), owner != current else { return nil }
        return owner
    }
     public var authenticationKey: String? {
        "\(current.rawValue):\(ticket):\(current.usesNativeNetease ? NeteaseClient.shared.authenticationFingerprint ?? "guest" : "platform")"
    }
     public var ticket: UUID { state.withLock { $0.revision } }
     public func activate(_ value: MusicProvider) {
        state.withLock { $0.provider = value; $0.revision = UUID() }
        defaults.set(value.rawValue, forKey: "music.provider")
    }
     public func requireNetease() throws {
        guard current.usesNativeNetease else { throw MusicProviderError.unsupported }
    }
     public func check(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard self.ticket == ticket else { throw CancellationError() }
    }
}

 public enum MusicAccountValidity: String {
    case checking = "验证中…"
    case valid = "有效"
    case invalid = "失效"
    case unknown = "暂无法验证"
}

 public enum MusicProviderError: LocalizedError {
    case unsupported, missingTrack, storage(OSStatus)
     public var errorDescription: String? {
        switch self {
        case .unsupported: return "当前音乐平台暂不支持此功能"
        case .missingTrack: return "歌曲来源信息已失效，请重新载入播放列表或搜索"
        case .storage(let code): return "无法保存账户凭据（\(code)）"
        }
    }
}

/// Adapter persistence and saved account sessions live in this app's keychain.
/// No cookies or tokens are written to UserDefaults or logs.
 public final class ProviderCredentialDefaults {
     public static let shared = ProviderCredentialDefaults()
    private let service = GoCoIdentity.keychainService("music-accounts")
    private var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] }
    private struct State: Sendable {
        var lastError: OSStatus?
        #if os(macOS)
        // Providers repeatedly read their defaults during request signing. Ask for
        // each credential once per process, including after cancelled authorization.
        // Successful writes replace this cache so a new login takes effect at once.
        var cachedCredentials: [String: Data] = [:]
        var attemptedReads: Set<String> = []
        #endif
    }
    private let state = OSAllocatedUnfairLock<State>(initialState: State())
     public var lastError: OSStatus? { state.withLock { $0.lastError } }

     public func data(forKey key: String) -> Data? {
        #if os(macOS)
        return state.withLock { s in
            if s.attemptedReads.contains(key) { return s.cachedCredentials[key] }
            var q = query
            q[kSecAttrAccount as String] = key
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &result)
            s.lastError = status == errSecSuccess ? nil : status
            let data = status == errSecSuccess ? result as? Data : nil
            // Only a definitive answer may be cached. A transient failure — a locked
            // or unresponsive keychain, user-denied access — says nothing about
            // whether the credential exists, so it must not be remembered as "no
            // credential" for the rest of the process (which would report every
            // account as signed out until something writes). Let the next read retry.
            if status == errSecSuccess || status == errSecItemNotFound {
                s.attemptedReads.insert(key)
                s.cachedCredentials[key] = data
            }
            return data
        }
        #else
        var q = query
        q[kSecAttrAccount as String] = key
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        state.withLock { $0.lastError = status == errSecSuccess ? nil : status }
        return status == errSecSuccess ? result as? Data : nil
        #endif
    }
     public func dictionary(forKey key: String) -> [String: Any]? {
        guard let data = data(forKey: key) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
     public func string(forKey key: String) -> String? { data(forKey: key).flatMap { String(data: $0, encoding: .utf8) } }
    @discardableResult public func set(_ value: Any, forKey key: String) -> Bool {
        let data: Data?
        if let bytes = value as? Data { data = bytes }
        else if let text = value as? String { data = Data(text.utf8) }
        else { data = try? JSONSerialization.data(withJSONObject: value) }
        guard let data else { return false }
        return state.withLock { s in
            var q = query
            q[kSecAttrAccount as String] = key
            let attributes = [kSecValueData as String: data]
            var status = SecItemUpdate(q as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                q[kSecValueData as String] = data
                q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                status = SecItemAdd(q as CFDictionary, nil)
            }
            s.lastError = status == errSecSuccess ? nil : status
            #if os(macOS)
            if status == errSecSuccess {
                s.attemptedReads.insert(key)
                s.cachedCredentials[key] = data
            }
            #endif
            return status == errSecSuccess
        }
    }
     public func removeObject(forKey key: String) {
        state.withLock { s in
            var q = query; q[kSecAttrAccount as String] = key
            let status = SecItemDelete(q as CFDictionary)
            s.lastError = status == errSecSuccess || status == errSecItemNotFound ? nil : status
            #if os(macOS)
            if status == errSecSuccess || status == errSecItemNotFound {
                s.attemptedReads.insert(key)
                s.cachedCredentials[key] = nil
            }
            #endif
        }
    }
}

extension Notification.Name {
     public static let qqLoginDidUpdate = Notification.Name("goco.qqLoginDidUpdate")
     public static let kugouLoginDidUpdate = Notification.Name("goco.kugouLoginDidUpdate")
}

extension Data {
     public func md5Hex() -> String { Insecure.MD5.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}
 public func providerLocalized(_ chinese: String, _ english: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? chinese : english
}
