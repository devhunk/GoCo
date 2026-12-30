import Foundation

 public typealias WatchProvider = MusicProvider

extension MusicProvider {
     public var displayName: String { name }
}

 public struct WatchAccount: Codable, Equatable, Identifiable, Sendable {
     public let provider: WatchProvider
     public let userID: String
     public let nickname: String
     public let credentials: [String: String]

     public var id: WatchProvider { provider }

     public init(provider: WatchProvider, userID: String, nickname: String, credentials: [String: String]) {
        self.provider = provider
        self.userID = userID
        self.nickname = nickname
        self.credentials = credentials
    }
}

 public struct WatchAccountTransfer: Codable, Equatable, Sendable {
    private static let version = 1
    private static let maxBytes = 60_000

     public let version: Int
     public let accounts: [WatchAccount]
     public let qishuiSignerURL: URL?

     public init(accounts: [WatchAccount], qishuiSignerURL: URL?) {
        version = Self.version
        self.accounts = accounts
        self.qishuiSignerURL = qishuiSignerURL
    }

     public func encoded() throws -> Data {
        try validate()
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.maxBytes else { throw TransferError.invalid }
        return data
    }

     public static func decode(_ data: Data) throws -> Self {
        guard data.count <= maxBytes, let transfer = try? JSONDecoder().decode(Self.self, from: data) else {
            throw TransferError.invalid
        }
        try transfer.validate()
        return transfer
    }

     public static func customSignerURL(_ value: String) throws -> URL? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        guard let url = URL(string: value), isAllowedSigner(url) else { throw TransferError.signer }
        return url
    }

    private static func isAllowedSigner(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false
            && url.user == nil && url.password == nil && url.fragment == nil
    }

    private func validate() throws {
        guard version == Self.version,
              !accounts.isEmpty, accounts.count <= max(WatchProvider.allCases.count, WatchProvider.legacy.count, 32),
              Set(accounts.map(\.provider)).count == accounts.count,
              accounts.allSatisfy({ !$0.userID.isEmpty && $0.userID != "0" && !$0.credentials.isEmpty }) else {
            throw TransferError.invalid
        }
        guard qishuiSignerURL.map(Self.isAllowedSigner) ?? true else { throw TransferError.signer }
    }

     public enum TransferError: LocalizedError {
        case invalid, signer

         public var errorDescription: String? {
            switch self {
            case .invalid: return "Apple Watch 账户数据无效，请在 iPhone 的“账户”中重新同步。"
            case .signer: return "请将自定义汽水音乐签名服务设为 HTTPS，再同步至 Apple Watch。"
            }
        }
    }
}

 public struct WatchAccountTransferReply: Codable, Sendable {
     public let accountCount: Int
     public let saved: Bool

     public init(accountCount: Int, saved: Bool) {
        self.accountCount = accountCount
        self.saved = saved
    }
}
