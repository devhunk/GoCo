import Combine
import Foundation

 public struct MusicAccount: Codable, Identifiable {
     public let id: String
     public let provider: MusicProvider
     public let userID: String
     public var nickname: String
     public var credentials: [String: String]
     public var membership: MusicMembershipSnapshot? = nil
     public var avatarURL: String? = nil
     var pluginID: String?
     var pluginIdentity: String?

     public init(id: String, provider: MusicProvider, userID: String, nickname: String, credentials: [String: String], membership: MusicMembershipSnapshot? = nil, avatarURL: String? = nil) {
        self.id = id
        self.provider = provider
        self.userID = userID
        self.nickname = nickname
        self.credentials = credentials
        self.membership = membership
        self.avatarURL = avatarURL
    }
}

#if canImport(JavaScriptCore)
extension MusicAccount {
    mutating func bind(to plugin: InstalledPlugin) {
        pluginID = plugin.id
        pluginIdentity = plugin.pinnedKey.map { "key:" + $0 } ?? "digest:" + plugin.digest
    }

    func belongs(to plugin: InstalledPlugin) -> Bool {
        guard !provider.isBuiltIn, plugin.isApproved, pluginID == plugin.id,
              plugin.manifest.sources.contains(where: { $0.id == provider.rawValue }) else { return false }
        return pluginIdentity == (plugin.pinnedKey.map { "key:" + $0 } ?? "digest:" + plugin.digest)
    }

    @MainActor var pluginAdapter: PluginPlatformAdapter? {
        guard let plugin = PluginManager.shared.owner(ofSource: provider.rawValue), belongs(to: plugin),
              let adapter = PluginManager.shared.adapter(for: provider), adapter.pluginID == plugin.id else { return nil }
        return adapter
    }
}
#endif

@MainActor
 public final class MusicAccountManager: ObservableObject {
     public static let shared = MusicAccountManager()
    @Published public private(set) var accounts: [MusicAccount] = []
    @Published public private(set) var isSwitching = false
    @Published public private(set) var refreshingMembershipIDs: Set<String> = []
    @Published public private(set) var failedMembershipIDs: Set<String> = []
    @Published private var validityResults: [String: (credentials: [String: String], status: MusicAccountValidity)] = [:]
    /// Checks in flight, keyed by account. `.checking` is reported only while
    /// one runs: a stored `.checking` marker left by a cancelled check kept the
    /// sidebar badge's 30 Hz pulse (and a window layout per frame) running forever.
    @Published private var validityChecks: [String: UUID] = [:]
    #if canImport(JavaScriptCore)
    private var pluginRenewalTasks: [MusicProvider: Task<Void, Never>] = [:]
    #endif

     public func validity(for item: MusicAccount) -> MusicAccountValidity {
        if let result = validityResults[item.id], result.credentials == item.credentials { return result.status }
        return validityChecks[item.id] == nil ? .unknown : .checking
    }

    private func checkValidity(_ item: MusicAccount) async {
        let check = UUID()
        validityChecks[item.id] = check
        defer { if validityChecks[item.id] == check { validityChecks[item.id] = nil } }
        let status: MusicAccountValidity
        do {
            if !item.provider.isBuiltIn {
#if canImport(JavaScriptCore)
                if let adapter = item.pluginAdapter {
                    status = await adapter.validate(item.credentials)
                    guard item.pluginAdapter === adapter else { return }
                } else {
                    status = .unknown
                }
#else
                status = .unknown
#endif
            } else {
            switch item.provider {
            case .netease:
                let client = NeteaseClient(configuration: .ephemeral, persistsCookies: false)
                client.setCookies(item.credentials)
                let data = try await client.eapi("/nuser/account/get")
                let response = try client.decoded(NeteaseAPI.AccountResponse.self, from: data)
                if response.code == 200 {
                    status = response.profile.map { String($0.userId) == item.userID ? .valid : .invalid } ?? .invalid
                } else { status = .unknown }
            case .qq:
                let auth = QQMusicAuth(persistsSession: false)
                auth.importCookies(item.credentials, nickname: item.nickname)
                status = await QQMusicAPI.shared.sessionValidity(credential: auth.collectionCredential)
            case .qishui:
                let profile = try await QishuiMusicAPI.shared.profile(credentials: item.credentials)
                status = QishuiMusicAPI.string(profile["id"]) == item.userID ? .valid : .invalid
            case .kugou:
                status = try await KugouMusicAPI.shared.loginValidity(credentials: item.credentials)
            case .bodian:
                status = item.credentials["userid"] == item.userID
                    ? try await BodianMusicAPI.shared.validity(credentials: item.credentials) : .invalid
            case .bilibili:
                status = item.credentials["userid"] == item.userID
                    ? try await BilibiliMusicAPI.shared.validity(credentials: item.credentials) : .invalid
            default:
                status = .unknown
            }
            }
        } catch QishuiError.expiredLogin { status = .invalid }
        catch NeteaseAPIError.needLogin { status = .invalid }
        catch is CancellationError { return }
        catch let error as URLError where error.code == .cancelled { return }
        catch { status = .unknown }
        // A finished answer stays valid for these credentials even if the
        // caller was cancelled meanwhile; only a changed account discards it.
        guard accounts.contains(where: { $0.id == item.id && $0.credentials == item.credentials }) else { return }
        validityResults[item.id] = (item.credentials, status)
    }

    private let key = "music.savedAccounts.v1"
    private init() {
        if let data = ProviderCredentialDefaults.shared.data(forKey: key), let saved = try? JSONDecoder().decode([MusicAccount].self, from: data) { accounts = saved }
    }
     public var currentID: String? {
        guard let account = GoCoMusicKitHooks.accountBridge, account.isLoggedIn else { return nil }
        let uid: String
        if !account.provider.isBuiltIn {
#if canImport(JavaScriptCore)
            guard let userID = liveUserID(of: account.provider) else { return nil }
            uid = userID
#else
            return nil
#endif
        } else {
            switch account.provider {
            case .netease: uid = String(account.profile?.userId ?? 0)
            case .qq: uid = QQMusicAuth.shared.uin
            case .qishui: uid = QishuiMusicAPI.shared.userID
            case .bodian: uid = BodianMusicAPI.shared.userID
            case .bilibili: uid = BilibiliMusicAPI.shared.userID
            case .kugou: uid = KugouMusicAuth.shared.userId
            default: return nil
            }
        }
        return "\(account.provider.rawValue):\(uid)"
    }
     public func rememberCurrent() throws {
        guard let account = GoCoMusicKitHooks.accountBridge, let id = currentID, let profile = account.profile else { return }
        guard account.provider.isBuiltIn else { return }
        let credentials: [String: String]
        switch account.provider {
        case .netease: credentials = NeteaseClient.shared.authenticationCookies()
        case .qq: credentials = QQMusicAuth.shared.exportedCredentials
        case .qishui: credentials = QishuiMusicAPI.shared.credentials
        case .bodian: credentials = BodianMusicAPI.shared.credentials
        case .bilibili: credentials = BilibiliMusicAPI.shared.credentials
        case .kugou: credentials = KugouMusicAuth.shared.exportedCredentials
        default: return
        }
        var item = MusicAccount(id: id, provider: account.provider, userID: String(id.dropFirst(account.provider.rawValue.count + 1)), nickname: profile.nickname, credentials: credentials)
        let existing = accounts.first { $0.id == id }
        item.membership = existing?.membership
        item.avatarURL = profile.avatarUrl.flatMap { $0.isEmpty ? nil : $0 } ?? existing?.avatarURL
        var next = accounts.filter { $0.id != id }; next.append(item)
        try persist(next)
    }
     public struct LoginTransfer: Codable {
         public let format: String
         public let version: Int
         public let accounts: [MusicAccount]
    }

    private enum TransferError: LocalizedError {
        case empty, invalid
        var errorDescription: String? {
            switch self {
            case .empty: return "没有可导出的登录数据，请先登录账号。"
            case .invalid: return "剪贴板中没有有效的 \(GoCoIdentity.displayName) 登录数据，或数据版本不受支持。"
            }
        }
    }

     public func exportLoginData() throws -> String {
        try rememberCurrent()
        guard !accounts.isEmpty else { throw TransferError.empty }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(LoginTransfer(format: "comusic-login", version: 1, accounts: accounts))
        return String(decoding: data, as: UTF8.self)
    }

    /// Product/version validation happens before accessing or writing credentials.
     public static func decodeLoginTransfer(_ text: String) throws -> LoginTransfer {
        guard text.utf8.count <= 5_000_000,
              let transfer = try? JSONDecoder().decode(LoginTransfer.self, from: Data(text.utf8)),
              transfer.format == "comusic-login", transfer.version == 1,
              !transfer.accounts.isEmpty, transfer.accounts.count <= 100 else { throw TransferError.invalid }
        return transfer
    }

    /// Validate the entire payload before writing; importing never replaces the active session.
     public func importLoginData(_ text: String) throws -> Int {
        guard !isSwitching else { throw MusicProviderError.unsupported }
        let transfer = try Self.decodeLoginTransfer(text)
        var seen = Set<String>()
        for item in transfer.accounts {
            guard !item.userID.isEmpty, item.userID != "0",
                  item.id == "\(item.provider.rawValue):\(item.userID)",
                  seen.insert(item.id).inserted else { throw TransferError.invalid }
            if !item.provider.isBuiltIn {
#if canImport(JavaScriptCore)
                guard !item.credentials.isEmpty, item.pluginAdapter != nil else { throw TransferError.invalid }
#else
                throw TransferError.invalid
#endif
            } else {
                switch item.provider {
                case .netease:
                    guard Int(item.userID).map({ $0 > 0 }) == true,
                          item.credentials["MUSIC_U"]?.isEmpty == false else { throw TransferError.invalid }
                case .qq:
                    let candidate = QQMusicAuth(persistsSession: false)
                    candidate.importCookies(item.credentials, nickname: item.nickname)
                    guard candidate.uin == item.userID, !item.credentials.isEmpty else { throw TransferError.invalid }
                case .qishui:
                    guard item.credentials["userid"] == item.userID, QishuiMusicAPI.validSessionID(item.credentials["sessionid"] ?? "") else { throw TransferError.invalid }
                case .bodian:
                    guard item.credentials["userid"] == item.userID, BodianMusicAPI.validSession(item.credentials) else { throw TransferError.invalid }
                case .bilibili:
                    guard item.credentials["userid"] == item.userID, BilibiliMusicAPI.validSession(item.credentials) else { throw TransferError.invalid }
                case .kugou:
                    let uid = (item.credentials["userid"] ?? item.credentials["user_id"] ?? "").filter(\.isNumber)
                    guard uid == item.userID, item.credentials["token"]?.isEmpty == false else { throw TransferError.invalid }
                default:
                    throw TransferError.invalid
                }
            }
        }
        // Capture current credentials in the same write so a storage failure is atomic.
        let activeID = currentID
        let imported = transfer.accounts.filter { $0.id != activeID }
        let importedIDs = Set(imported.map(\.id))
        try persist(accounts.filter { !importedIDs.contains($0.id) } + imported)
        return imported.count
    }

    private func persist(_ next: [MusicAccount]) throws {
        let data = try JSONEncoder().encode(next)
        guard ProviderCredentialDefaults.shared.set(data, forKey: key) else { throw MusicProviderError.storage(ProviderCredentialDefaults.shared.lastError ?? -1) }
        accounts = next
    }

    func removePluginAccounts(pluginID: String, keepingSources: Set<String> = []) throws {
        let removedAccounts = accounts.filter {
            !$0.provider.isBuiltIn && $0.pluginID == pluginID && !keepingSources.contains($0.provider.rawValue)
        }
        let removed = Set(removedAccounts.map(\.id))
        guard !removed.isEmpty else { return }
        #if canImport(JavaScriptCore)
        for account in removedAccounts {
            pluginRenewalTasks.removeValue(forKey: account.provider)?.cancel()
        }
        #endif
        try persist(accounts.filter { !removed.contains($0.id) })
        for id in removed {
            validityResults[id] = nil
            validityChecks[id] = nil
            failedMembershipIDs.remove(id)
        }
    }

     public func refreshMemberships() async {
        for item in accounts {
            guard !Task.isCancelled else { return }
            await refreshStatus(of: item)
        }
    }

    /// Refreshes one saved account's login validity and membership.
     public func refreshStatus(of item: MusicAccount) async {
        guard refreshingMembershipIDs.insert(item.id).inserted else { return }
        defer { refreshingMembershipIDs.remove(item.id) }
        await checkValidity(item)
        guard !Task.isCancelled else { return }
        do {
            let membership: MusicMembership
            if !item.provider.isBuiltIn {
                #if canImport(JavaScriptCore)
                guard let adapter = item.pluginAdapter, adapter.has("auth@1", "getMembership") else { return }
                let result = try await adapter.membership(item.credentials, userID: item.userID)
                guard item.pluginAdapter === adapter else { return }
                membership = result.membership
                if result.nickname != nil || result.avatar != nil {
                    await updateProfile(of: item, from: (result.nickname, result.avatar))
                }
                #else
                return
                #endif
            } else {
                switch item.provider {
                case .netease:
                    let client = NeteaseClient(configuration: .ephemeral, persistsCookies: false)
                    client.setCookies(item.credentials)
                    let data = try await client.eapi("/music-vip-membership/client/vip/info", ["userId": item.userID])
                    let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                    membership = MusicMembership.netease(json)
                case .qq:
                    let auth = QQMusicAuth(persistsSession: false)
                    auth.importCookies(item.credentials, nickname: item.nickname)
                    membership = try await auth.membershipStatus()
                    // Accounts added before the profile was read on login still show the placeholder name.
                    if item.avatarURL == nil || QQMusicAuth.isPlaceholderNickname(item.nickname) {
                        await updateProfile(of: item, from: Self.qqProfile(auth))
                    }
                case .qishui:
                    membership = try await QishuiMusicAPI.shared.membership(credentials: item.credentials)
                case .kugou:
                    membership = try await KugouMusicAPI.shared.membershipStatus(credentials: item.credentials)
                case .bodian:
                    membership = try await BodianMusicAPI.shared.membership(credentials: item.credentials)
                case .bilibili:
                    membership = try await BilibiliMusicAPI.shared.membership(credentials: item.credentials)
                default:
                    return
                }
            }
            guard !Task.isCancelled,
                  let index = accounts.firstIndex(where: { $0.id == item.id && $0.credentials == item.credentials }) else { return }
            guard membership != .unknown else { failedMembershipIDs.insert(item.id); return }
            var next = accounts
            next[index].membership = .init(membership: membership, checkedAt: Date())
            try persist(next)
            failedMembershipIDs.remove(item.id)
        } catch is CancellationError { return }
        catch {
            guard !Task.isCancelled else { return }
            if accounts.contains(where: { $0.id == item.id && $0.credentials == item.credentials }) {
                failedMembershipIDs.insert(item.id)
            }
        }
    }

    /// Nickname and avatar of a QQ login, read with that login's own credentials.
    private static func qqProfile(_ auth: QQMusicAuth) async -> (nickname: String?, avatar: String?) {
        await auth.fetchProfile()
        let nick = auth.nickname
        let logo = auth.exportedCredentials["logo"]
        return (QQMusicAuth.isPlaceholderNickname(nick) ? nil : nick, logo?.isEmpty == false ? logo : nil)
    }

    private func updateProfile(of item: MusicAccount, from profile: (nickname: String?, avatar: String?)) async {
        guard let index = accounts.firstIndex(where: { $0.id == item.id && $0.credentials == item.credentials }) else { return }
        var next = accounts
        var changed = false
        if let nick = profile.nickname, nick != next[index].nickname { next[index].nickname = nick; changed = true }
        if let avatar = profile.avatar, avatar != next[index].avatarURL { next[index].avatarURL = avatar; changed = true }
        if changed { try? persist(next) }
    }

    /// Membership line shown under an account in settings and the sidebar.
     public func membershipTitle(for item: MusicAccount) -> String {
        if refreshingMembershipIDs.contains(item.id), item.membership == nil { return "查询中…" }
        let title = item.membership?.membership.rawValue ?? MusicMembership.unknown.rawValue
        return failedMembershipIDs.contains(item.id) && item.membership != nil ? title + "（待更新）" : title
    }
    /// Makes a saved account the base one: the account behind single-account pages.
    /// Songs of every platform stay playable, so the queue is left alone.
     public func makeBase(_ item: MusicAccount) async throws {
        guard !isSwitching, item.id != currentID else { return }
        try rememberCurrent()
        isSwitching = true
        defer { isSwitching = false }
        // Persist before replacing a session; keychain failure leaves the current login intact.
        try await useSession(of: item)
        await activate(item.provider)
    }

    /// Puts an account's session in use on its platform, keeping the replaced one switchable.
     public func useSession(of item: MusicAccount) async throws {
#if canImport(JavaScriptCore)
        if !item.provider.isBuiltIn, item.pluginAdapter == nil { throw MusicProviderError.unsupported }
#endif
        // A session in use may be newer than the saved copy.
        guard liveUserID(of: item.provider) != item.userID else { return }
        syncLiveSession(of: item.provider)
        try await restoreSession(of: item)
    }

    private func restoreSession(of item: MusicAccount) async throws {
        if !item.provider.isBuiltIn {
#if canImport(JavaScriptCore)
            guard let adapter = item.pluginAdapter else {
                throw MusicProviderError.unsupported
            }
            try await adapter.activateSession(item.credentials, nickname: item.nickname, userID: item.userID)
            guard item.pluginAdapter === adapter else { throw CancellationError() }
            schedulePluginSessionRenewal(for: item)
            return
#else
            throw MusicProviderError.unsupported
#endif
        }
        switch item.provider {
        case .netease: try NeteaseClient.shared.replaceAuthentication(with: item.credentials)
        case .qq: QQMusicAuth.shared.importCookies(item.credentials, nickname: item.nickname)
        case .qishui: try QishuiMusicAPI.shared.restore(item.credentials)
        case .bodian: try BodianMusicAPI.shared.restore(item.credentials)
        case .bilibili: try BilibiliMusicAPI.shared.restore(item.credentials)
        case .kugou: KugouMusicAuth.shared.restore(item.credentials)
        default: throw MusicProviderError.unsupported
        }
    }

#if canImport(JavaScriptCore)
    private func schedulePluginSessionRenewal(for item: MusicAccount) {
        pluginRenewalTasks.removeValue(forKey: item.provider)?.cancel()
        guard let adapter = item.pluginAdapter, adapter.has("auth@1", "refreshSession") else { return }
        pluginRenewalTasks[item.provider] = Task { [weak self] in
            while !Task.isCancelled, let self {
                guard let current = self.accounts.first(where: { $0.id == item.id }),
                      current.pluginAdapter === adapter,
                      self.liveUserID(of: item.provider) == item.userID,
                      let delay = await self.refreshPluginSession(of: current) else { return }
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch {
                    return
                }
            }
        }
    }

    @discardableResult
    public func refreshPluginSession(of item: MusicAccount) async -> Double? {
        guard let current = accounts.first(where: { $0.id == item.id }),
              let adapter = current.pluginAdapter,
              adapter.has("auth@1", "refreshSession") else { return nil }
        guard let refreshed = try? await adapter.refreshSession(current.credentials) else { return nil }
        guard let index = accounts.firstIndex(where: { $0.id == current.id && $0.credentials == current.credentials }),
              accounts[index].pluginAdapter === adapter else { return nil }
        if let updated = refreshed.credentials {
            var next = accounts
            next[index].credentials = updated
            try? persist(next)
            if liveUserID(of: current.provider) == current.userID {
                try? await adapter.restoreSession(updated)
            }
        }
        return refreshed.nextCheckSeconds
    }
#endif

    /// The account each platform's own session belongs to, whether or not it is active.
     public func liveUserID(of provider: MusicProvider) -> String? {
        if !provider.isBuiltIn {
#if canImport(JavaScriptCore)
            guard let adapter = PluginManager.shared.adapter(for: provider), adapter.hasSession else { return nil }
            return adapter.sessionUserID
#else
            return nil
#endif
        }
        guard MusicProvider.hasLiveSession(provider) else { return nil }
        let userID: String
        switch provider {
        case .netease:
            // NetEase sessions carry no user ID; the saved account with this token is the owner.
            let token = NeteaseClient.shared.authenticationCookies()["MUSIC_U"]
            userID = accounts.first { $0.provider == .netease && $0.credentials["MUSIC_U"] == token }?.userID ?? ""
        case .qq: userID = QQMusicAuth.shared.uin
        case .qishui: userID = QishuiMusicAPI.shared.userID
        case .bodian: userID = BodianMusicAPI.shared.userID
        case .bilibili: userID = BilibiliMusicAPI.shared.userID
        case .kugou: userID = KugouMusicAuth.shared.userId
        default: return nil
        }
        return userID.isEmpty ? nil : userID
    }

    /// Aggregation uses every saved platform, so each needs a live session.
     public func restoreInactiveSessions() async {
        let activeProvider = GoCoMusicKitHooks.accountBridge?.provider ?? MusicProviderContext.shared.current
        for provider in MusicProvider.allCases where provider != activeProvider || !provider.isBuiltIn {
            let saved = accounts.filter { $0.provider == provider }
            guard let last = saved.last else { continue }
            if let live = liveUserID(of: provider), saved.contains(where: { $0.userID == live }) { continue }
            try? await restoreSession(of: last)
        }
    }

    /// Keeps a renewed session in the saved list while its platform is not active.
     public func syncLiveSession(of provider: MusicProvider) {
        guard provider.isBuiltIn else { return }
        guard let live = liveUserID(of: provider),
              let index = accounts.firstIndex(where: { $0.provider == provider && $0.userID == live }) else { return }
        let credentials: [String: String]
        switch provider {
        case .netease: credentials = NeteaseClient.shared.authenticationCookies()
        case .qq: credentials = QQMusicAuth.shared.exportedCredentials
        case .qishui: credentials = QishuiMusicAPI.shared.credentials
        case .bodian: credentials = BodianMusicAPI.shared.credentials
        case .bilibili: credentials = BilibiliMusicAPI.shared.credentials
        case .kugou: credentials = KugouMusicAuth.shared.exportedCredentials
        default: return
        }
        guard accounts[index].credentials != credentials else { return }
        var next = accounts
        next[index].credentials = credentials
        try? persist(next)
    }
     public func saveAndActivate(provider: MusicProvider, credentials: [String: String], nickname: String) async throws {
        guard !provider.isBuiltInNetease, !isSwitching else { throw MusicProviderError.unsupported }
        if !provider.isBuiltIn {
            let item = try await addAccount(provider: provider, credentials: credentials, nickname: nickname)
            try await makeBase(item)
            return
        }
        isSwitching = true
        defer { isSwitching = false }
        if provider == .qishui {
            let verified = try await QishuiMusicAPI.shared.profile(credentials: credentials)
            guard QishuiMusicAPI.string(verified["id"]) == credentials["userid"] else { throw QishuiError.expiredLogin }
        } else if provider == .bodian {
            guard try await BodianMusicAPI.shared.validity(credentials: credentials) == .valid else { throw BodianError.authRequired }
        } else if provider == .bilibili {
            guard try await BilibiliMusicAPI.shared.validity(credentials: credentials) == .valid else { throw BilibiliError.authRequired }
        }
        try Task.checkCancellation()
        try rememberCurrent()
        let userID: String
        if provider == .qq {
            let candidate = QQMusicAuth(persistsSession: false)
            candidate.importCookies(credentials, nickname: nickname)
            userID = candidate.uin
        } else { userID = credentials["userid"] ?? "" }
        guard !userID.isEmpty else { throw MusicProviderError.missingTrack }
        let id = "\(provider.rawValue):\(userID)"
        let item = MusicAccount(id: id, provider: provider, userID: userID, nickname: nickname, credentials: credentials)
        var next = accounts.filter { $0.id != id }; next.append(item)
        try persist(next)
        if provider == .qq { QQMusicAuth.shared.importCookies(credentials, nickname: nickname) }
        else if provider == .qishui { try QishuiMusicAPI.shared.restore(credentials) }
        else if provider == .bodian { try BodianMusicAPI.shared.restore(credentials) }
        else if provider == .bilibili { try BilibiliMusicAPI.shared.restore(credentials) }
        else { KugouMusicAuth.shared.restore(credentials) }
        GoCoMusicKitHooks.accountBridge?.setProviderEnabled(true, provider: provider)
        await activate(provider)
    }

    /// Saves a QR-scanned account to the list without switching platform or replacing the active session.
    /// When nobody is signed in, the new account becomes active and its platform is selected.
    @discardableResult
     public func addAccount(provider: MusicProvider, credentials: [String: String], nickname: String) async throws -> MusicAccount {
        guard !isSwitching else { throw MusicProviderError.unsupported }
        var name = nickname
        var avatar: String?
        let userID: String
        if !provider.isBuiltIn {
#if canImport(JavaScriptCore)
            guard !credentials.isEmpty, let adapter = PluginManager.shared.adapter(for: provider) else {
                throw MusicProviderError.unsupported
            }
            if await adapter.validate(credentials) == .invalid {
                throw PluginError(code: "auth-required", message: "插件登录已失效")
            }
            let fetched = await adapter.profile(credentials)
            guard PluginManager.shared.adapter(for: provider) === adapter else { throw CancellationError() }
            userID = fetched?.userID
                ?? credentials["userid"] ?? credentials["uid"] ?? credentials["userId"] ?? credentials["id"]
                ?? accounts.first { $0.provider == provider && $0.credentials == credentials }?.userID
                ?? UUID().uuidString
            if let value = fetched?.nickname, !value.isEmpty { name = value }
            avatar = fetched?.avatar
#else
            throw MusicProviderError.unsupported
#endif
        } else {
            switch provider {
            case .netease:
                let client = NeteaseClient(configuration: .ephemeral, persistsCookies: false)
                client.setCookies(credentials)
                let data = try await client.eapi("/nuser/account/get")
                guard let profile = try client.decoded(NeteaseAPI.AccountResponse.self, from: data).profile else { throw NeteaseAPIError.needLogin }
                userID = String(profile.userId)
                if !profile.nickname.isEmpty { name = profile.nickname }
                avatar = profile.avatarUrl
            case .qq:
                let candidate = QQMusicAuth(persistsSession: false)
                candidate.importCookies(credentials, nickname: nickname)
                userID = candidate.uin
                // The QR answer only carries the account ID; read the nickname and avatar like NetEase does.
                let profile = await Self.qqProfile(candidate)
                name = profile.nickname ?? name
                avatar = profile.avatar
            case .qishui:
                let verified = try await QishuiMusicAPI.shared.profile(credentials: credentials)
                guard QishuiMusicAPI.string(verified["id"]) == credentials["userid"] else { throw QishuiError.expiredLogin }
                userID = credentials["userid"] ?? ""
            case .kugou:
                userID = credentials["userid"] ?? ""
            case .bodian:
                guard try await BodianMusicAPI.shared.validity(credentials: credentials) == .valid else { throw BodianError.authRequired }
                userID = credentials["userid"] ?? ""
                avatar = credentials["avatar"]
            case .bilibili:
                guard try await BilibiliMusicAPI.shared.validity(credentials: credentials) == .valid else { throw BilibiliError.authRequired }
                userID = credentials["userid"] ?? ""
                avatar = credentials["avatar"]
            default:
                throw MusicProviderError.unsupported
            }
        }
        try Task.checkCancellation()
        guard !userID.isEmpty, userID != "0" else { throw MusicProviderError.missingTrack }
        try rememberCurrent()
        let id = "\(provider.rawValue):\(userID)"
        var item = MusicAccount(id: id, provider: provider, userID: userID, nickname: name, credentials: credentials)
#if canImport(JavaScriptCore)
        if !provider.isBuiltIn {
            guard let owner = PluginManager.shared.owner(ofSource: provider.rawValue) else { throw CancellationError() }
            item.bind(to: owner)
            guard item.pluginAdapter != nil else { throw CancellationError() }
        }
#endif
        let existing = accounts.first { $0.id == id }
        item.membership = existing?.membership
        item.avatarURL = avatar.flatMap { $0.isEmpty ? nil : $0 } ?? existing?.avatarURL
        var next = accounts.filter { $0.id != id }; next.append(item)
        try persist(next)
        let bridge = GoCoMusicKitHooks.accountBridge
        // A platform's first account is used right away; with no base session it also becomes the base.
        if !next.contains(where: { $0.provider == provider && $0.id != id }) {
            bridge?.setProviderEnabled(true, provider: provider)
        }
        if bridge?.hasAuthCookie == false { await bridge?.adoptAggregateBase() }
        await bridge?.refreshAggregate(force: true)
        return item
    }

     public func addedMessage(for item: MusicAccount) -> String {
        (GoCoMusicKitHooks.accountBridge?.isUsingAccount(item) ?? false) ? "已启用\(item.nickname)" : "已添加\(item.nickname)，可在账号列表中启用"
    }

    private func activate(_ provider: MusicProvider) async {
        MusicProviderContext.shared.activate(provider)
        await GoCoMusicKitHooks.accountBridge?.changeProvider(provider)
    }
     public func forgetCurrent() throws {
        guard let id = currentID else { return }
        try persist(accounts.filter { $0.id != id })
    }
     public func remove(_ item: MusicAccount) async throws {
        guard !isSwitching else { return }
        if currentID == item.id {
            try await GoCoMusicKitHooks.accountBridge?.logout()
        } else {
            #if canImport(JavaScriptCore)
            let adapter = item.provider.isBuiltIn ? nil : item.pluginAdapter
            #endif
            let wasLive = liveUserID(of: item.provider) == item.userID
            try persist(accounts.filter { $0.id != item.id })
            // Another saved account of the platform takes over in refresh.
            if wasLive, !item.provider.isBuiltIn || !accounts.contains(where: { $0.provider == item.provider }) {
                try await clearSession(of: item.provider)
            }
            #if canImport(JavaScriptCore)
            if let adapter {
                try? await adapter.revokeSession(item.credentials)
            }
            #endif
            await GoCoMusicKitHooks.accountBridge?.refreshAggregate(force: true)
        }
    }

    private func clearSession(of provider: MusicProvider) async throws {
        if !provider.isBuiltIn {
#if canImport(JavaScriptCore)
            pluginRenewalTasks.removeValue(forKey: provider)?.cancel()
            await PluginManager.shared.adapter(for: provider)?.logout()
#endif
            return
        }
        switch provider {
        case .netease: try NeteaseClient.shared.clearAuthCookies()
        case .qq: QQMusicAuth.shared.logout()
        case .qishui: try QishuiMusicAPI.shared.logout()
        case .bodian: try BodianMusicAPI.shared.logout()
        case .bilibili: try BilibiliMusicAPI.shared.logout()
        case .kugou: KugouMusicAuth.shared.logout()
        default: break
        }
    }
}
