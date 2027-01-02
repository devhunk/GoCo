import Combine
import Foundation
import GoCoMusicKit

#if os(iOS)
    import UIKit
#elseif os(watchOS)
    import WatchKit
#endif

/// Pure gate policy for iCloud Drive sync.
enum SponsorSyncGate {
    static func decision(canUseICloudSync: Bool) -> SponsorGateReason? {
        canUseICloudSync ? nil : .iCloudSync
    }

    static func shouldRequestGate(canUseICloudSync: Bool, userInitiated: Bool) -> Bool {
        !canUseICloudSync && userInitiated
    }
}

@MainActor
final class SyncService: ObservableObject {
    static let shared = SyncService(defaults: .standard)

    @Published private(set) var enabled: Bool
    @Published private(set) var sessions: [SyncRecord<PlaybackCheckpoint>] = []
    @Published private(set) var logins: [SyncRecord<SyncedLogin>] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var connected = false
    @Published private(set) var importingLogin = false
    @Published private(set) var resumingDeviceID: UUID?

    private let repository = SyncRepository()
    private let defaults: UserDefaults
    // Exists only after the persistent device identity has been loaded.
    private var revisionClock: SyncRevisionClock?
    private let deviceIdentity: @Sendable () async throws -> UUID
    private let playbackContext: @MainActor () -> (session: PlaybackSession?, accountID: Int?)
    private let periodicRefreshSleep: @Sendable () async throws -> Void
    private let deviceName: String
    private let preferencesSync: PreferencesSync
    private let loginSync: LoginSync
    private var lastPublishedPlayback: PlaybackSession?
    private var hasPublishedPlayback = false
    private var subscriptions: Set<AnyCancellable> = []
    private var periodicRefreshTask: Task<Void, Never>?
    private var coalescingTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var connectionID = UUID()
    private var resumeRequestID = UUID()
    private var started = false
    private var foreground = true
    // The connected repository root, so credentials can be withdrawn from disk
    // while the folder authorization is still held (see `disable()`).
    private var connectedRoot: URL?
    // The exact URL the user granted (a picked folder or a resolved bookmark).
    // Its security scope is what the withdrawal needs after the repository has
    // released its own; `connectedRoot` may be a child of it.
    private var connectedScopeURL: URL?
    private struct SyncRequest {
        var refreshDomains: Set<SyncRepository.Domain> = []
        var publicationDomains: Set<SyncRepository.Domain> = []
        var isEmpty: Bool { refreshDomains.isEmpty && publicationDomains.isEmpty }

        mutating func formUnion(_ other: Self) {
            refreshDomains.formUnion(other.refreshDomains)
            publicationDomains.formUnion(other.publicationDomains)
        }
    }
    private var pendingSyncRequest = SyncRequest()

    private enum Keys {
        static let enabled = "sync.enabled"
        static let bookmark = "sync.directoryBookmark"
        static let identity = "sync.iCloudIdentity"
    }

    init(
        defaults: UserDefaults,
        deviceIdentity: @escaping @Sendable () async throws -> UUID = {
            try await SyncDeviceIdentity.load()
        },
        playbackContext: @escaping @MainActor () -> (session: PlaybackSession?, accountID: Int?) = {
            #if os(iOS)
            (PlayerService.shared.playbackSession, AccountStore.shared.authenticatedAccountID)
            #else
            (nil, AccountStore.shared.authenticatedAccountID)
            #endif
        },
        periodicRefreshSleep: @escaping @Sendable () async throws -> Void = {
            try await Task.sleep(for: .seconds(20))
        }) {
        self.defaults = defaults
        loginSync = LoginSync()
        self.deviceIdentity = deviceIdentity
        self.playbackContext = playbackContext
        self.periodicRefreshSleep = periodicRefreshSleep
        enabled = defaults.bool(forKey: Keys.enabled)
        #if os(iOS)
            deviceName = UIDevice.current.name
        #elseif os(watchOS)
            deviceName = WKInterfaceDevice.current().name
        #else
            deviceName = ProcessInfo.processInfo.hostName
        #endif
        preferencesSync = PreferencesSync(defaults: defaults, settings: .shared)
        do {
            try preferencesSync.restore()
        } catch { errorMessage = error.localizedDescription }
    }

    deinit {
        periodicRefreshTask?.cancel()
        coalescingTask?.cancel()
        syncTask?.cancel()
    }

    func start() async {
        guard !started else { return }
        started = true
        NotificationCenter.default.publisher(for: .NSUbiquityIdentityDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { await self?.disconnectChangedIdentity() }
            }.store(in: &subscriptions)
        #if os(iOS)
        let player = PlayerService.shared
        let playbackChanges = [
            player.$currentTrack.map { _ in () }.eraseToAnyPublisher(),
            player.$queue.map { _ in () }.eraseToAnyPublisher(),
            player.$shuffledQueue.map { _ in () }.eraseToAnyPublisher(),
            player.$playNextList.map { _ in () }.eraseToAnyPublisher(),
            player.$currentIndex.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            player.$source.map { _ in () }.eraseToAnyPublisher(),
            player.$repeatMode.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            player.$isFMMode.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            player.$shuffleEnabled.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(playbackChanges).sink { [weak self] in
            self?.scheduleSync(SyncRequest(publicationDomains: [.playback]))
        }.store(in: &subscriptions)
        player.$isPlaying.removeDuplicates().sink { [weak self] isPlaying in
            self?.updatePeriodicRefreshTask(isPlaying: isPlaying)
            self?.scheduleSync(SyncRequest(publicationDomains: [.playback]))
        }.store(in: &subscriptions)
        #endif
        let account = AccountStore.shared
        SettingsManager.shared.syncPreferenceChanges.sink { [weak self] in
            self?.scheduleSync(SyncRequest(publicationDomains: [.preferences]))
        }.store(in: &subscriptions)
        Publishers.MergeMany([
            account.$profile.map { _ in () }.eraseToAnyPublisher(),
            account.$isBootstrapped.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
        ]).sink { [weak self] in
            self?.scheduleSync(SyncRequest(publicationDomains: [.login, .playback]))
        }.store(in: &subscriptions)
        // Sign-out also deletes this device's published record directly. The
        // tombstone the publication path writes covers the same case, but only if
        // the folder happens to be reachable at that moment; a credential must not
        // survive a failed write. See `withdrawPublishedLoginAfterSignOut`.
        account.$profile.removeDuplicates { $0?.userId == $1?.userId }
            .sink { [weak self] profile in
                guard profile == nil else { return }
                Task { await self?.withdrawPublishedLoginAfterSignOut() }
            }.store(in: &subscriptions)
        guard enabled else { return }
        guard SponsorEntitlementManager.shared.canUseICloudSync else {
            GoCoRunLog.info(.sync, "赞助权益未解锁，跳过启动时 iCloud Drive 同步")
            return
        }
        if await disconnectChangedIdentity() { return }
        do { _ = try await enable(userInitiated: false) } catch is CancellationError { return } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Returns false when directory authorization is needed. The caller presents
    /// the platform picker directly, without a second confirmation screen.
    func enable(userInitiated: Bool = true) async throws -> Bool {
        guard SponsorEntitlementManager.shared.canUseICloudSync else {
            errorMessage = String(localized: "赞助权益未解锁，暂无法使用 iCloud Drive 同步")
            if SponsorSyncGate.shouldRequestGate(canUseICloudSync: false, userInitiated: userInitiated) {
                SponsorEntitlementManager.shared.requestGateUI(.iCloudSync)
            }
            GoCoRunLog.info(.sync, "赞助权益未解锁，已阻止启用 iCloud 同步")
            throw SyncError.unavailable
        }
        let previousConnectionID = invalidateConnection()
        let activeConnectionID = connectionID
        do {
            await repository.disconnect(connectionID: previousConnectionID)
            guard connectionID == activeConnectionID else { throw CancellationError() }
            let identity = try await deviceIdentity()
            guard connectionID == activeConnectionID else { throw CancellationError() }
            revisionClock = SyncRevisionClock(defaults: defaults, deviceID: identity, deviceName: deviceName)
            if let bookmark = defaults.data(forKey: Keys.bookmark) {
                let root = Self.resolveBookmarkedDirectory(bookmark)
                let refreshed = try await repository.restore(bookmark: bookmark, connectionID: activeConnectionID)
                guard connectionID == activeConnectionID else { throw CancellationError() }
                defaults.set(refreshed, forKey: Keys.bookmark)
                connectedRoot = root
                connectedScopeURL = root
            } else {
                // Sideloaded builds carry no iCloud entitlement, so the user picks a folder.
                return false
            }
            try await activateConnection(activeConnectionID)
            GoCoRunLog.info(.sync, "已启用 iCloud 同步")
            return true
        } catch {
            guard connectionID == activeConnectionID else { throw CancellationError() }
            connected = false
            if !(error is CancellationError) {
                GoCoRunLog.warning(.sync, "启用 iCloud 同步失败 reason=\(GoCoRunLog.describe(error))")
            }
            throw error
        }
    }

    func connect(to directory: URL) async {
        guard SponsorEntitlementManager.shared.canUseICloudSync else {
            errorMessage = String(localized: "赞助权益未解锁，暂无法使用 iCloud Drive 同步")
            SponsorEntitlementManager.shared.requestGateUI(.iCloudSync)
            GoCoRunLog.info(.sync, "赞助权益未解锁，已阻止连接同步目录")
            return
        }
        let previousConnectionID = invalidateConnection()
        let activeConnectionID = connectionID
        do {
            await repository.disconnect(connectionID: previousConnectionID)
            guard connectionID == activeConnectionID else { return }
            let identity = try await deviceIdentity()
            guard connectionID == activeConnectionID else { return }
            revisionClock = SyncRevisionClock(defaults: defaults, deviceID: identity, deviceName: deviceName)
            let bookmark = try await repository.connect(to: directory, connectionID: activeConnectionID)
            guard connectionID == activeConnectionID else { return }
            defaults.set(bookmark, forKey: Keys.bookmark)
            connectedRoot = Self.repositoryRoot(for: directory)
            connectedScopeURL = directory
            try await activateConnection(activeConnectionID)
            GoCoRunLog.info(.sync, "已连接同步目录")
        } catch {
            guard connectionID == activeConnectionID else { return }
            connected = false
            errorMessage = error.localizedDescription
            GoCoRunLog.warning(.sync, "连接同步目录失败 reason=\(GoCoRunLog.describe(error))")
        }
    }

    @discardableResult
    func disable() async -> Bool {
        // Read the root before invalidating: the purge needs the folder, and the
        // repository drops its authorization when it disconnects below.
        let root = connectedRoot ?? defaults.data(forKey: Keys.bookmark).flatMap(Self.resolveBookmarkedDirectory)
        let scopeURL = connectedScopeURL ?? root
        let previousConnectionID = invalidateConnection()
        let disabledConnectionID = connectionID
        enabled = false
        defaults.set(false, forKey: Keys.enabled)
        // Turning sync off must not leave a live session in the folder. The
        // folder is not necessarily iCloud Drive (a sideloaded build accepts any
        // directory, including a shared or network drive), and the app will
        // never look at it again once disabled, so the published `login.json`
        // files are deleted here rather than orphaned. Only the credential files
        // are removed — preferences, playback and queue files stay. Safe even
        // when no credential was ever published.
        //
        // Order matters. Our own claim on the granted folder is taken first: both
        // the `repository.json` check below and the withdrawal itself need real
        // access, and the repository releases its own scope inside `disconnect`.
        // The repository is then closed before the delete, so a write still in
        // flight on the old connection cannot recreate a record behind the purge.
        let scoped = scopeURL?.startAccessingSecurityScopedResource() ?? false
        // Only withdraw from a folder that is actually a GoCo sync repository. A
        // connect that failed validation, or a stale bookmark left pointing at
        // some other folder, must never make us delete files we do not own.
        let owned = root.map(Self.isRepositoryRoot) ?? false
        await repository.disconnect(connectionID: previousConnectionID)
        if let root, owned { await loginSync.purgePublishedLogins(in: root) }
        if scoped { scopeURL?.stopAccessingSecurityScopedResource() }
        connectedRoot = nil
        connectedScopeURL = nil
        GoCoRunLog.info(.sync, "已停用 iCloud 同步 owned=\(owned)")
        return connectionID == disabledConnectionID
    }

    /// `repository.json` at the root is the marker `SyncRepository` itself uses
    /// to recognise a repository, so it is the honest test of "ours to delete in".
    private static func isRepositoryRoot(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent("repository.json").path)
    }

    /// Mirrors the root selection in `SyncRepository.connect(to:)`; the two must
    /// stay in step. Needed because the repository keeps its root private while
    /// `disable()` has to name the folder to withdraw credentials from.
    private static func repositoryRoot(for selectedURL: URL) -> URL {
        let containsRepository = FileManager.default.fileExists(
            atPath: selectedURL.appendingPathComponent("repository.json").path)
        if containsRepository || selectedURL.lastPathComponent == GoCoIdentity.syncDirectoryName {
            return selectedURL
        }
        return selectedURL.appendingPathComponent(GoCoIdentity.syncDirectoryName, isDirectory: true)
    }

    /// Reads the saved grant without entering its scope; the withdrawal enters
    /// the scope itself, so this cannot leak an unbalanced `startAccessing`.
    private static func resolveBookmarkedDirectory(_ bookmark: Data) -> URL? {
        #if os(macOS)
            let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
        #else
            let options: URL.BookmarkResolutionOptions = [.withoutUI]
        #endif
        var stale = false
        return try? URL(resolvingBookmarkData: bookmark, options: options, bookmarkDataIsStale: &stale)
    }

    /// Withdraw this device's published login record once no NetEase session is
    /// left locally. The record carries only NetEase cookies, so the test is the
    /// cookie itself — `provider`/`hasAuthCookie` describe the *current* provider
    /// and would misfire while the user switches platforms. The tombstone the
    /// next publication writes covers the same case, but needs a reachable folder
    /// at that moment; this does not.
    private func withdrawPublishedLoginAfterSignOut() async {
        guard !NeteaseClient.shared.isLoggedIn,
              AccountStore.shared.authenticatedAccountID == nil,
              enabled, connected, let root = connectedRoot, let clock = revisionClock
        else { return }
        await loginSync.purgePublishedLogin(for: clock.deviceID, in: root)
    }

    /// Invalidates results before awaiting repository teardown. Old tasks cannot
    /// clear a replacement connection's work when they eventually return.
    private func invalidateConnection() -> UUID {
        let previousConnectionID = connectionID
        connectionID = UUID()
        connected = false
        periodicRefreshTask?.cancel()
        periodicRefreshTask = nil
        coalescingTask?.cancel()
        coalescingTask = nil
        syncTask?.cancel()
        syncTask = nil
        pendingSyncRequest = SyncRequest()
        resumeRequestID = UUID()
        resumingDeviceID = nil
        sessions = []
        logins = []
        revisionClock = nil
        connectedRoot = nil
        connectedScopeURL = nil
        preferencesSync.resetConnection()
        loginSync.resetConnection()
        lastPublishedPlayback = nil
        hasPublishedPlayback = false
        errorMessage = nil
        return previousConnectionID
    }

    /// A connection owns its observers and publication checkpoints. Both restored
    /// authorization and a newly selected folder enter through this same boundary.
    private func activateConnection(_ connectionID: UUID) async throws {
        guard self.connectionID == connectionID else { throw CancellationError() }
        try rememberIdentity()
        connected = true
        enabled = true
        defaults.set(true, forKey: Keys.enabled)
        #if os(iOS)
        updatePeriodicRefreshTask(isPlaying: PlayerService.shared.isPlaying)
        #else
        updatePeriodicRefreshTask(isPlaying: false)
        #endif
        await observeDirectory()
        guard self.connectionID == connectionID, enabled else { throw CancellationError() }
        await synchronizeNow()
        guard self.connectionID == connectionID, enabled else { throw CancellationError() }
    }

    func setForeground(_ active: Bool) async {
        foreground = active
        #if os(iOS)
        updatePeriodicRefreshTask(isPlaying: PlayerService.shared.isPlaying)
        #else
        updatePeriodicRefreshTask(isPlaying: false)
        #endif
        guard enabled, connected else { return }
        await synchronizeNow()
    }

    /// Revoke unless another device still offers this account: its session
    /// may be in use there. The last device out revokes.
    func shouldRevokeLoginSession(accountID: Int?) -> Bool {
        guard enabled, let accountID, let revisionClock else { return true }
        return !loginSync.isAccountSharedElsewhere(accountID: accountID, deviceID: revisionClock.deviceID)
    }

    func resume(_ record: SyncRecord<PlaybackCheckpoint>) async throws {
        guard SponsorEntitlementManager.shared.canUseICloudSync else {
            errorMessage = String(localized: "赞助权益未解锁，暂无法使用 iCloud Drive 同步")
            SponsorEntitlementManager.shared.requestGateUI(.iCloudSync)
            throw SyncError.unavailable
        }
        guard enabled, connected else { throw SyncError.unavailable }
        guard let checkpoint = record.payload else { throw SyncError.invalidRecord }
        guard let accountID = AccountStore.shared.authenticatedAccountID,
            checkpoint.accountID == accountID
        else { throw SyncError.accountMismatch }
        guard resumingDeviceID != record.id else { return }
        let connection = connectionID
        let request = UUID()
        resumeRequestID = request
        resumingDeviceID = record.id
        defer { if resumeRequestID == request { resumingDeviceID = nil } }
        let session: PlaybackSession
        do { session = try await repository.loadPlayback(record, connectionID: connection) } catch {
            guard enabled, connected, connection == connectionID, resumeRequestID == request else {
                throw CancellationError()
            }
            GoCoRunLog.warning(.sync, "恢复同步目录失败 reason=\(GoCoRunLog.describe(error))")
            throw error
        }
        try Task.checkCancellation()
        guard enabled, connected, connection == connectionID, resumeRequestID == request,
            AccountStore.shared.authenticatedAccountID == accountID,
            sessions.contains(where: { $0.id == record.id && $0.payload?.accountID == accountID })
        else { throw CancellationError() }
        #if os(iOS)
        try PlayerService.shared.resume(session)
        GoCoRunLog.debug(.sync, "已恢复同步目录")
        #else
        throw SyncError.unavailable
        #endif
    }

    @discardableResult
    func importLogin(_ record: SyncRecord<SyncedLogin>) async throws -> Bool {
        guard !importingLogin else { return false }
        let connection = connectionID
        importingLogin = true
        defer { importingLogin = false }
        guard let login = record.payload else { throw SyncError.invalidRecord }
        // A withdrawn or disconnected offer is stale, not locked.
        guard enabled, connected, connectionID == connection,
              logins.contains(where: { $0.revision == record.revision }) else { throw CancellationError() }
        try login.validate()
        try await AccountStore.shared.importLogin(
            accountID: login.accountID, cookies: login.cookies,
            authorization: {
                self.enabled && self.connected && self.connectionID == connection
                    && AccountStore.shared.isBootstrapped && AccountStore.shared.authenticatedAccountID == nil
                    && self.logins.contains { $0.revision == record.revision }
            })
        try Task.checkCancellation()
        guard enabled, connected, connection == connectionID,
            AccountStore.shared.authenticatedAccountID == login.accountID
        else { throw CancellationError() }
        await synchronizeNow(refreshing: [.login], publishing: [.login, .playback])
        await AccountStore.shared.refreshLibrary()
        let imported = AccountStore.shared.authenticatedAccountID == login.accountID
        GoCoRunLog.info(.sync, "已导入同步登录状态 completed=\(imported)")
        return imported
    }

    /// Refreshes may merge and publish domain state. Bypasses the coalescing window
    /// and waits for the shared sync task to finish.
    func synchronizeNow(
        refreshing: Set<SyncRepository.Domain> = Set(SyncRepository.Domain.allCases),
        publishing: Set<SyncRepository.Domain> = Set(SyncRepository.Domain.allCases)
    ) async {
        guard SponsorEntitlementManager.shared.canUseICloudSync else { return }
        guard enabled, connected else { return }
        pendingSyncRequest.formUnion(SyncRequest(refreshDomains: refreshing, publicationDomains: publishing))
        coalescingTask?.cancel()
        coalescingTask = nil
        await ensureSyncTask()?.value
    }

    private func scheduleSync(_ request: SyncRequest) {
        guard SponsorEntitlementManager.shared.canUseICloudSync else { return }
        guard enabled, connected else { return }
        pendingSyncRequest.formUnion(request)
        guard syncTask == nil, coalescingTask == nil else { return }
        let scheduledConnectionID = connectionID
        // A bounded window coalesces bursts without starving continuous changes.
        coalescingTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            guard let self, self.connectionID == scheduledConnectionID else { return }
            self.coalescingTask = nil
            self.ensureSyncTask()
        }
    }

    /// Reuses the active task, or starts one when the connection has pending work.
    @discardableResult
    private func ensureSyncTask() -> Task<Void, Never>? {
        guard SponsorEntitlementManager.shared.canUseICloudSync else { return nil }
        guard enabled, connected, let revisionClock else { return nil }
        if let syncTask { return syncTask }
        guard !pendingSyncRequest.isEmpty else { return nil }
        let activeConnectionID = connectionID
        syncTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.connectionID == activeConnectionID {
                    self.syncTask = nil
                }
            }
            while self.enabled, self.connected, self.connectionID == activeConnectionID,
                  SponsorEntitlementManager.shared.canUseICloudSync, !Task.isCancelled {
                let currentRequest = self.pendingSyncRequest
                self.pendingSyncRequest = SyncRequest()
                let retryRequest = await self.synchronizeDomains(
                    currentRequest, connectionID: activeConnectionID, clock: revisionClock)
                guard self.connectionID == activeConnectionID, !Task.isCancelled else { return }
                let hasNewRequests = !self.pendingSyncRequest.isEmpty
                self.pendingSyncRequest.formUnion(retryRequest)
                // Failures wait for another event or the periodic refresh; do not
                // spin on a missing cloud file. Changes received during I/O drain now.
                if !hasNewRequests { return }
            }
        }
        return syncTask
    }

    private func synchronizeDomains(
        _ request: SyncRequest, connectionID: UUID, clock: SyncRevisionClock
    ) async -> SyncRequest {
        let startedAt = Date()
        let refreshList = request.refreshDomains.map(\.rawValue).sorted().joined(separator: ",")
        let publishList = request.publicationDomains.map(\.rawValue).sorted().joined(separator: ",")
        var retryRequest = SyncRequest()
        var failures: [Error] = []
        for domain in SyncRepository.Domain.allCases
        where request.refreshDomains.contains(domain) || request.publicationDomains.contains(domain) {
            guard enabled, connected, self.connectionID == connectionID, !Task.isCancelled else { return SyncRequest() }
            do {
                switch domain {
                case .preferences:
                    try await preferencesSync.synchronize(
                        reading: request.refreshDomains.contains(domain),
                        repository: repository, connectionID: connectionID, clock: clock)
                case .playback:
                    try await synchronizePlayback(
                        refreshing: request.refreshDomains.contains(domain),
                        publishing: request.publicationDomains.contains(domain), connectionID: connectionID, clock: clock)
                case .login:
                    if request.refreshDomains.contains(domain) {
                        try await loginSync.read(
                            repository: repository, connectionID: connectionID, clock: clock,
                            directory: connectedRoot)
                        try Task.checkCancellation()
                    }
                    let incomingLogins = try await loginSync.publish(
                        repository: repository, connectionID: connectionID, clock: clock,
                        directory: connectedRoot)
                    try Task.checkCancellation()
                    if !logins.elementsEqual(incomingLogins, by: { $0.revision == $1.revision }) { logins = incomingLogins }
                }
            } catch {
                guard enabled, connectionID == self.connectionID else { return SyncRequest() }
                if !(error is CancellationError) {
                    GoCoRunLog.warning(.sync, "同步域失败 domain=\(domain.rawValue) reason=\(GoCoRunLog.describe(error))")
                }
                retryRequest.refreshDomains.insert(domain)
                retryRequest.publicationDomains.insert(domain)
                if domain == .login, !logins.isEmpty { logins = [] }
                failures.append(error)
            }
        }
        guard enabled, connected, self.connectionID == connectionID, !Task.isCancelled else { return SyncRequest() }
        let elapsedMS = GoCoRunLog.elapsedMS(since: startedAt)
        GoCoRunLog.debug(.sync, "同步域完成 refresh=[\(refreshList)] publish=[\(publishList)] failures=\(failures.count) elapsedMs=\(elapsedMS)")
        let nonCancelledFailures = failures.filter { !($0 is CancellationError) }
        let syncedDomainCount = request.refreshDomains.union(request.publicationDomains).count
        if failures.isEmpty || !nonCancelledFailures.isEmpty {
            var properties: [String: TelemetryValue] = [
                "sync_type": .string("folder_sync"),
                "direction": .string("bidirectional"),
                "outcome": .string(nonCancelledFailures.isEmpty ? "success" : "failed"),
                "item_count_bucket": .string(TelemetryBuckets.count(syncedDomainCount)),
            ]
            if let firstError = nonCancelledFailures.first {
                properties["error_category"] = .string(TelemetryErrorClassifier.classifyNetwork(firstError))
            }
            TelemetryManager.shared.track(.syncResult, properties: properties)
        }
        let message =
            failures.isEmpty ? nil : Set(failures.map(\.localizedDescription)).sorted().joined(separator: "\n")
        if failures.contains(where: {
            if case SyncError.unavailable = $0 { return true }
            return false
        }) {
            let previousConnectionID = invalidateConnection()
            errorMessage = message
            GoCoRunLog.error(.sync, "同步已断开（目录不可用）")
            await repository.disconnect(connectionID: previousConnectionID)
            return SyncRequest()
        }
        if errorMessage != message { errorMessage = message }
        return retryRequest
    }

    private func synchronizePlayback(
        refreshing shouldRefreshPlayback: Bool, publishing shouldPublishPlayback: Bool,
        connectionID: UUID, clock: SyncRevisionClock
    ) async throws {
        try Task.checkCancellation()
        if shouldRefreshPlayback {
            let receivedPlayback = try await repository.readPlayback(connectionID: connectionID)
            try Task.checkCancellation()
            let records = receivedPlayback.records
            clock.observe(receivedPlayback.counter)
            clock.persistCounter()
            hasPublishedPlayback = records.contains { $0.id == clock.deviceID && $0.payload != nil }
            let incomingSessions = records.filter { $0.id != clock.deviceID && $0.payload != nil }
                .sorted { $0.updatedAt > $1.updatedAt }
            if !sessions.elementsEqual(incomingSessions, by: { $0.revision == $1.revision }) { sessions = incomingSessions }
        }
        if shouldPublishPlayback {
            let currentPlayback = playbackContext()
            if let session = currentPlayback.session,
                let accountID = currentPlayback.accountID, accountID > 0, session.accountID == accountID
            {
                if !hasPublishedPlayback || session.progress != lastPublishedPlayback?.progress || session != lastPublishedPlayback {
                    let record = try clock.makeRecord(session)
                    try await repository.writePlayback(record, connectionID: connectionID)
                    try Task.checkCancellation()
                    lastPublishedPlayback = session
                    hasPublishedPlayback = true
                }
            } else if hasPublishedPlayback {
                let tombstone: SyncRecord<PlaybackSession> = try clock.makeRecord(nil)
                try await repository.writePlayback(tombstone, connectionID: connectionID)
                try Task.checkCancellation()
                lastPublishedPlayback = nil
                hasPublishedPlayback = false
            }
        }
    }

    // The event value is used directly: @Published emits before isPlaying changes.
    func updatePeriodicRefreshTask(isPlaying: Bool) {
        guard foreground || isPlaying, enabled, connected else {
            periodicRefreshTask?.cancel()
            periodicRefreshTask = nil
            return
        }
        guard periodicRefreshTask == nil else { return }
        let activeConnectionID = connectionID
        let sleep = periodicRefreshSleep
        periodicRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep() } catch { return }
                guard !Task.isCancelled, let self, self.enabled, self.connected,
                    self.connectionID == activeConnectionID
                else { return }
                await self.synchronizeNow()
                guard self.connectionID == activeConnectionID else { return }
            }
        }
    }

    private func observeDirectory() async {
        let activeConnectionID = connectionID
        await repository.observeChanges { [weak self] url in
            Task { @MainActor in
                #if os(iOS)
                let isPlaying = PlayerService.shared.isPlaying
                #else
                let isPlaying = false
                #endif
                guard let self, self.enabled, self.connected, self.connectionID == activeConnectionID,
                    self.foreground || isPlaying
                else { return }
                let affectedDomains: Set<SyncRepository.Domain>
                if url.lastPathComponent == "Queues" || url.deletingLastPathComponent().lastPathComponent == "Queues" {
                    affectedDomains = [.playback]
                } else if let domain = SyncRepository.Domain(rawValue: url.deletingPathExtension().lastPathComponent) {
                    affectedDomains = [domain]
                } else {
                    affectedDomains = Set(SyncRepository.Domain.allCases)
                }
                self.scheduleSync(SyncRequest(refreshDomains: affectedDomains))
            }
        }
    }

    private func rememberIdentity() throws {
        if let token = FileManager.default.ubiquityIdentityToken {
            defaults.set(
                try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false),
                forKey: Keys.identity)
        } else {
            defaults.removeObject(forKey: Keys.identity)
        }
    }

    @discardableResult
    private func disconnectChangedIdentity() async -> Bool {
        guard let saved = defaults.data(forKey: Keys.identity) else { return false }
        do {
            // Apple's opaque identity token promises NSCoding, not NSSecureCoding.
            // Only decode this app's locally archived token, never repository data.
            let unarchiver = try NSKeyedUnarchiver(forReadingFrom: saved)
            unarchiver.requiresSecureCoding = false
            defer { unarchiver.finishDecoding() }
            guard let previous = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? NSObjectProtocol
            else {
                throw SyncError.invalidRecord
            }
            if let current = FileManager.default.ubiquityIdentityToken, previous.isEqual(current) { return false }
            GoCoRunLog.warning(.sync, "同步已断开（账户已更改）")
            guard await disable() else { return false }
            defaults.removeObject(forKey: Keys.bookmark)
            defaults.removeObject(forKey: Keys.identity)
            errorMessage = SyncError.identityChanged.localizedDescription
            return true
        } catch {
            GoCoRunLog.warning(.sync, "校验同步账户身份失败 reason=\(GoCoRunLog.describe(error))")
            guard await disable() else { return false }
            errorMessage = error.localizedDescription
            return true
        }
    }
}
