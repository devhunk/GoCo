import Combine
import GoCoMusicKit
import Foundation

/// Watch-side multi-platform account & credential store.
///
/// Hydrates 5-platform accounts from local Keychain, `CloudSyncEngine` (iCloud Keychain /
/// private CloudKit), and `WatchCompanionClient` (`WCSession`), then populates
/// `GoCoMusicKit` API clients, `UnblockSessionPool`, and `QishuiMusicAPI.shared.setWatchSignerURL`.
///
/// Security invariant: ALWAYS strips QQ Music `refresh_token` and `refresh_key` before saving
/// or restoring credentials so Apple Watch never rotates and invalidates iPhone's QQ session.
@MainActor
public final class WatchAccountStore: ObservableObject {
    public static let shared = WatchAccountStore()

    private static let bundleKeychainKey = "watch-account-bundle.v2"
    private static let legacyTransferKeychainKey = "watch-paired-music-accounts"

    @Published public private(set) var accounts: [WatchAccount] = []
    @Published public private(set) var providerOrder: [MusicProvider] = MusicProvider.allCases
    @Published public private(set) var qishuiSignerURL: URL?
    @Published public private(set) var statusMessage: String?
    @Published public private(set) var isSyncing = false

    private let storage = ProviderCredentialDefaults.shared
    private var hasActivated = false
    private var lastAppliedDate: Date = .distantPast

    public var signedInProviders: [MusicProvider] {
        let available = Set(accounts.map(\.provider))
        return providerOrder.filter { available.contains($0) }
    }

    public var accountsBadgeText: String {
        guard !providerOrder.isEmpty else { return "暂无" }
        return "\(signedInProviders.count)/\(providerOrder.count)"
    }

    public var canSyncViaCloud: Bool {
        CloudSyncEngine.shared.isEnabled && WatchOfflineManager.shared.config.iCloudAutoSyncEnabled
    }

    private init() {}

    // MARK: - Lifecycle & Sync

    public func activate() {
        installRuntimeHooks()
        if !hasActivated {
            hasActivated = true
            loadPersistedBundle()
            WatchCompanionClient.shared.activate()
            if CloudSyncEngine.shared.isEnabled {
                CloudSyncEngine.shared.onRemoteChange = { [weak self] in
                    Task { await self?.syncFromCloud() }
                }
            }
        }
        if canSyncViaCloud {
            Task {
                await syncFromCloud()
            }
        }
    }

    @discardableResult
    public func syncFromCloud() async -> Bool {
        guard canSyncViaCloud else { return false }
        guard !isSyncing else { return false }
        isSyncing = true
        defer { isSyncing = false }

        do {
            if let remote = try await CloudSyncEngine.shared.pullAccounts(sanitizeForWatch: true),
               remote.updatedAt >= lastAppliedDate {
                try applyAccountBundle(remote)
                return true
            }
        } catch {
            // Cloud sync is best-effort; Watch continues working with local Keychain / WCSession accounts.
        }
        return false
    }

    // MARK: - Apply & Persist (QQ Refresh-Token Stripping Enforced)

    public func applyAccountBundle(_ bundle: WatchAccountCloudPayload) throws {
        let sanitized = bundle.sanitizedForWatch()
        guard sanitized.updatedAt > lastAppliedDate else { return }
        let data = try JSONEncoder().encode(sanitized)
        guard storage.set(data, forKey: Self.bundleKeychainKey) else {
            throw MusicProviderError.storage(storage.lastError ?? -1)
        }
        lastAppliedDate = sanitized.updatedAt
        hydrate(sanitized)
        statusMessage = nil
    }

    public func applyLegacyTransfer(_ transfer: WatchAccountTransfer) throws {
        let bundle = WatchAccountCloudPayload(
            accounts: transfer.accounts,
            providerOrder: providerOrder,
            qishuiSignerURL: transfer.qishuiSignerURL,
            updatedAt: Date()
        )
        try applyAccountBundle(bundle)
    }

    public func credentials(for provider: MusicProvider) -> [String: String]? {
        guard let creds = accounts.first(where: { $0.provider == provider })?.credentials, !creds.isEmpty else {
            return nil
        }
        if provider == .qq {
            var safe = creds
            safe.removeValue(forKey: "refresh_token")
            safe.removeValue(forKey: "refresh_key")
            return safe
        }
        return creds
    }

    /// Dynamic plugin providers become decodable after their phone catalog
    /// arrives. Re-run the saved order so an earlier account bundle can pick
    /// them up without waiting for another manual account sync.
    func refreshProviderOrder() {
        let normalized = WatchAccountCloudPayload.normalizedOrder(
            providerOrder,
            preservingAccountProviders: Set(accounts.map(\.provider))
        )
        if normalized != providerOrder {
            providerOrder = normalized
        }
    }

    public func removeAccount(for provider: MusicProvider) throws {
        let remaining = accounts.filter { $0.provider != provider }
        try applyAccountBundle(.init(
            accounts: remaining,
            providerOrder: providerOrder,
            qishuiSignerURL: qishuiSignerURL,
            updatedAt: nextMutationDate()
        ))
    }

    public func removeAllAccounts() throws {
        // Persist an empty bundle so an older queued transfer cannot restore
        // the removed accounts after the app relaunches.
        try applyAccountBundle(.init(
            accounts: [],
            providerOrder: providerOrder,
            updatedAt: nextMutationDate()
        ))
        storage.removeObject(forKey: Self.legacyTransferKeychainKey)
    }

    private func nextMutationDate() -> Date {
        max(Date(), lastAppliedDate.addingTimeInterval(0.001))
    }

    // MARK: - Private Hydration

    private func installRuntimeHooks() {
        UnblockSessionPool.shared.credentialsProvider = { [weak self] provider in
            self?.credentials(for: provider)
        }
        GoCoMusicKitHooks.platformOrderProvider = { [weak self] in
            self?.providerOrder ?? MusicProvider.allCases
        }
        GoCoMusicKitHooks.qishuiSignerURLProvider = {
            UserDefaults.standard.string(forKey: "watch.qishuiSignerURL") ?? ""
        }
    }

    private func loadPersistedBundle() {
        if let data = storage.data(forKey: Self.bundleKeychainKey),
           let decoded = try? JSONDecoder().decode(WatchAccountCloudPayload.self, from: data) {
            let safe = decoded.sanitizedForWatch()
            lastAppliedDate = safe.updatedAt
            hydrate(safe)
            return
        }
        // Upgrade fallback from legacy v1 WatchMusicAPI Keychain entry.
        if let legacyData = storage.data(forKey: Self.legacyTransferKeychainKey),
           let legacy = try? WatchAccountTransfer.decode(legacyData) {
            let upgraded = WatchAccountCloudPayload(
                accounts: legacy.accounts,
                providerOrder: MusicProvider.allCases,
                qishuiSignerURL: legacy.qishuiSignerURL,
                updatedAt: .distantPast
            ).sanitizedForWatch()
            hydrate(upgraded)
        }
    }

    private func hydrate(_ bundle: WatchAccountCloudPayload) {
        let safe = bundle.sanitizedForWatch()
        accounts = safe.accounts
        providerOrder = WatchAccountCloudPayload.normalizedOrder(
            safe.providerOrder,
            preservingAccountProviders: Set(safe.accounts.map(\.provider))
        )
        qishuiSignerURL = safe.qishuiSignerURL

        if let signer = safe.qishuiSignerURL {
            UserDefaults.standard.set(signer.absoluteString, forKey: "watch.qishuiSignerURL")
        } else {
            UserDefaults.standard.removeObject(forKey: "watch.qishuiSignerURL")
        }
        QishuiMusicAPI.shared.setWatchSignerURL(safe.qishuiSignerURL)

        let accountsByProvider = Dictionary(safe.accounts.map { ($0.provider, $0) }, uniquingKeysWith: { first, _ in first })
        for provider in Set(MusicProvider.allCases).union(MusicProvider.legacy) {
            if let account = accountsByProvider[provider] {
                restoreLiveSession(account)
            } else {
                clearLiveSession(provider)
            }
        }

        if let primary = signedInProviders.first {
            MusicProviderContext.shared.activate(primary)
        } else {
            MusicProviderContext.shared.activate(.netease)
        }
    }

    private func restoreLiveSession(_ account: WatchAccount) {
        switch account.provider {
        case .netease:
            try? NeteaseClient.shared.replaceAuthentication(with: account.credentials)
        case .qq:
            // Defense in depth: guarantee refresh keys are stripped before restoring QQ auth.
            var safeCreds = account.credentials
            safeCreds.removeValue(forKey: "refresh_token")
            safeCreds.removeValue(forKey: "refresh_key")
            QQMusicAuth.shared.importCookies(safeCreds, nickname: account.nickname)
        case .qishui:
            try? QishuiMusicAPI.shared.restore(account.credentials)
        case .bodian:
            try? BodianMusicAPI.shared.restore(account.credentials)
        case .bilibili:
            try? BilibiliMusicAPI.shared.restore(account.credentials)
        case .kugou:
            KugouMusicAuth.shared.restore(account.credentials)
        default:
            break
        }
    }

    private func clearLiveSession(_ provider: MusicProvider) {
        switch provider {
        case .netease:
            try? NeteaseClient.shared.clearAuthCookies()
        case .qq:
            QQMusicAuth.shared.logout()
        case .qishui:
            try? QishuiMusicAPI.shared.logout()
        case .bodian:
            try? BodianMusicAPI.shared.logout()
        case .bilibili:
            try? BilibiliMusicAPI.shared.logout()
        case .kugou:
            KugouMusicAuth.shared.logout()
        default:
            break
        }
    }

}
