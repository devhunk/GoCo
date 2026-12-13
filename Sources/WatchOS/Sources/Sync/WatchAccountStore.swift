import Combine
import ComusicMusicKit
import Foundation

/// Watch-side multi-platform account & credential store.
///
/// Hydrates 5-platform accounts from local Keychain, `CloudSyncEngine` (iCloud Keychain /
/// private CloudKit), and `WatchCompanionClient` (`WCSession`), then populates
/// `ComusicMusicKit` API clients, `UnblockSessionPool`, and `QishuiMusicAPI.shared.setWatchSignerURL`.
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
        if CloudSyncEngine.shared.isEnabled {
            Task {
                await syncFromCloud()
            }
        }
    }

    @discardableResult
    public func syncFromCloud() async -> Bool {
        guard CloudSyncEngine.shared.isEnabled else { return false }
        guard !isSyncing else { return false }
        isSyncing = true
        defer { isSyncing = false }

        do {
            if let remote = try await CloudSyncEngine.shared.pullAccounts(sanitizeForWatch: true),
               !remote.accounts.isEmpty,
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

    public func removeAllAccounts() throws {
        storage.removeObject(forKey: Self.bundleKeychainKey)
        storage.removeObject(forKey: Self.legacyTransferKeychainKey)
        if let status = storage.lastError {
            throw MusicProviderError.storage(status)
        }
        accounts = []
        qishuiSignerURL = nil
        QishuiMusicAPI.shared.setWatchSignerURL(nil)
        clearAllLiveSessions()
        statusMessage = nil
    }

    // MARK: - Private Hydration

    private func installRuntimeHooks() {
        UnblockSessionPool.shared.credentialsProvider = { [weak self] provider in
            self?.credentials(for: provider)
        }
        ComusicMusicKitHooks.platformOrderProvider = { [weak self] in
            self?.providerOrder ?? MusicProvider.allCases
        }
        ComusicMusicKitHooks.qishuiSignerURLProvider = {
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
        providerOrder = WatchAccountCloudPayload.normalizedOrder(safe.providerOrder)
        qishuiSignerURL = safe.qishuiSignerURL

        if let signer = safe.qishuiSignerURL {
            UserDefaults.standard.set(signer.absoluteString, forKey: "watch.qishuiSignerURL")
        } else {
            UserDefaults.standard.removeObject(forKey: "watch.qishuiSignerURL")
        }
        QishuiMusicAPI.shared.setWatchSignerURL(safe.qishuiSignerURL)

        let accountsByProvider = Dictionary(uniqueKeysWithValues: safe.accounts.map { ($0.provider, $0) })
        for provider in MusicProvider.allCases {
            if let account = accountsByProvider[provider] {
                restoreLiveSession(account)
            } else {
                clearLiveSession(provider)
            }
        }

        if let primary = signedInProviders.first {
            MusicProviderContext.shared.activate(primary)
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
        case .kugou:
            KugouMusicAuth.shared.restore(account.credentials)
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
        case .kugou:
            KugouMusicAuth.shared.logout()
        }
    }

    private func clearAllLiveSessions() {
        for provider in MusicProvider.allCases {
            clearLiveSession(provider)
        }
    }
}
