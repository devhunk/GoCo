#if os(iOS)
import Foundation
import WatchConnectivity

/// Thin compatibility shim forwarding to `WatchCompanionBridge.shared`.
@MainActor
final class WatchAccountSender {
    enum SyncError: LocalizedError {
        case unavailable, connecting, unreachable, rejected, empty

        var errorDescription: String? {
            let appName = GoCoIdentity.displayName
            switch self {
            case .unavailable: return "请配对 Apple Watch 并安装手表版 \(appName)。"
            case .connecting: return "正在连接 Apple Watch，请稍后重试。"
            case .unreachable: return "请在附近已解锁的 Apple Watch 上打开 \(appName)，然后重试。"
            case .rejected: return "手表未能保存账号。请在手表的账号页面查看原因。"
            case .empty: return "请先登录要同步到手表的音乐账号。"
            }
        }
    }
}

extension MusicAccountManager {
    func watchAccountTransfer(allowEmpty: Bool = false) throws -> WatchAccountTransfer {
        guard !isSwitching else { throw MusicProviderError.unsupported }
        try rememberCurrent()
        for provider in MusicProvider.allCases where provider.isBuiltIn { syncLiveSession(of: provider) }
        var orderedProviders: [MusicProvider] = []
        for provider in AggregateMode.shared.order where !orderedProviders.contains(provider) {
            orderedProviders.append(provider)
        }
        for provider in accounts.map(\.provider) where !orderedProviders.contains(provider) {
            orderedProviders.append(provider)
        }
        let selected = orderedProviders.compactMap { provider -> WatchAccount? in
            let candidates = accounts.filter { $0.provider == provider && !$0.credentials.isEmpty }
            let liveUser = liveUserID(of: provider)
            guard let account = candidates.first(where: { $0.userID == liveUser }) ?? candidates.last else {
                return nil
            }
            var credentials = account.credentials
            if provider == .qq {
                credentials.removeValue(forKey: "refresh_key")
                credentials.removeValue(forKey: "refresh_token")
            }
            return WatchAccount(provider: provider, userID: account.userID,
                                nickname: account.nickname, credentials: credentials)
        }
        guard allowEmpty || !selected.isEmpty else { throw WatchAccountSender.SyncError.empty }
        let settings = SettingsManager.shared.qishuiSignerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let signer = selected.contains { $0.provider == .qishui } && settings != QishuiMusicAPI.defaultSignerURL
            ? try WatchAccountTransfer.customSignerURL(settings) : nil
        return WatchAccountTransfer(accounts: selected, qishuiSignerURL: signer)
    }
}
#endif
