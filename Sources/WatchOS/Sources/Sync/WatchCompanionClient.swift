import Combine
import GoCoMusicKit
import Foundation
import WatchConnectivity
import WatchKit

/// Thread-safe counter for inbound work whose completion must be awaited
/// before a watchOS background task is allowed to finish.
final class WatchPendingWorkTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func begin() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    func end() {
        lock.lock()
        count = max(0, count - 1)
        lock.unlock()
    }

    var isIdle: Bool {
        lock.lock()
        defer { lock.unlock() }
        return count == 0
    }
}

/// Watch-side `WCSessionDelegate` handling bidirectional RPC (`sendMessageData`),
/// `applicationContext`, `userInfo`, and incoming offline file transfers (`didReceiveFile`).
@MainActor
public final class WatchCompanionClient: NSObject, ObservableObject {
    public static let shared = WatchCompanionClient()

    nonisolated private static let accountsContextKey = "watch_accounts_envelope"
    nonisolated private static let configContextKey = "watch_config_envelope"
    nonisolated private static let legacyEnvelopeKey = "watch_envelope_data"
    nonisolated private static let pluginCatalogContextKey = "watch_plugin_catalog"
    nonisolated private static let pluginCatalogDefaultsKey = "watch.pluginCatalog.v1"
    nonisolated private static let builtInPluginFeedDefaultsKey = "watch.pluginFeed.builtIn.v1"
    nonisolated private static let feedbackContextKey = "watch_feedback_snapshot"
    nonisolated private static let transferStateContextKey = "watch_transfer_state_envelope"
    // Register plugin descriptors before account bundles. Account ordering keeps
    // dynamic providers only when their descriptor is already present.
    nonisolated private static let allEnvelopeKeys = [
        pluginCatalogContextKey,
        feedbackContextKey,
        accountsContextKey,
        configContextKey,
        legacyEnvelopeKey,
        playlistContextKey,
        transferStateContextKey,
    ]
    /// The iPhone reads this same key from queued `userInfo` deliveries.
    nonisolated private static let envelopeUserInfoKey = "watch_envelope_data"
    /// Ordered playlist manifests from GoCo (mirrored in the application context).
    nonisolated private static let playlistContextKey = "watch_playlist_envelope"
    private static let activationTimeoutSeconds: TimeInterval = 6

    public enum CompanionError: LocalizedError, Equatable {
        case unsupported
        case notActivated
        case activationTimedOut
        case unreachable
        case companionAppNotInstalled
        case invalidReply
        case emptyIPhoneAccounts
        case transport(String)

        public var errorDescription: String? {
            switch self {
            case .unsupported: return "当前设备不支持与 iPhone 通信。"
            case .notActivated: return "正在连接 iPhone，请稍后重试。"
            case .activationTimedOut: return "与 iPhone 的连接超时，请重新打开 Apple Watch 上的 GoCo 后重试。"
            case .unreachable: return "请确保 iPhone 在附近并已打开 GoCo。"
            case .companionAppNotInstalled: return "未检测到配对 iPhone 上的 GoCo。请确认已安装并打开 GoCo，然后重试。"
            case .invalidReply: return "收到无效的 iPhone 响应数据。"
            case .emptyIPhoneAccounts: return "iPhone 上无已登录账户，请先在 iPhone 上登录。"
            case .transport(let message): return message
            }
        }
    }

    @Published public private(set) var isActivated = false
    @Published public private(set) var isReachable = false
    @Published public private(set) var isCompanionAppInstalled = false
    @Published public private(set) var remotePlaybackState: WatchRemotePlaybackState?
    @Published public private(set) var pluginCatalog = WatchPluginCatalog(updatedAt: .distantPast)
    @Published public private(set) var builtInPluginFeed: PluginIndex = {
        if let data = UserDefaults.standard.data(forKey: builtInPluginFeedDefaultsKey),
           let decoded = try? JSONDecoder().decode(PluginIndex.self, from: data),
           decoded.url == PluginIndex.builtInURLString {
            return decoded
        }
        return .builtInPlaceholder
    }()
    @Published public private(set) var isRefreshingPluginFeed = false
    @Published public private(set) var pluginFeedError: String?
    @Published public private(set) var lastAccountSyncError: String?

    public var onRemoteStateUpdate: (@MainActor (WatchRemotePlaybackState) -> Void)?

    private let remoteStateSubject = PassthroughSubject<WatchRemotePlaybackState, Never>()
    public var remoteStatePublisher: AnyPublisher<WatchRemotePlaybackState, Never> {
        remoteStateSubject.eraseToAnyPublisher()
    }

    private var isActivationInFlight = false
    private var activationStartedAt: Date?
    private var activationTimeoutTask: Task<Void, Never>?
    private var pendingBackgroundTasks: [WKWatchConnectivityRefreshBackgroundTask] = []
    nonisolated private let inboundWorkTracker = WatchPendingWorkTracker()
    private var contentPendingObservation: NSKeyValueObservation?
    private var hasContentPending = false
    private struct PendingOutgoingMessage {
        let data: Data
        let contextKey: String?
    }

    private var pendingOutgoing: [PendingOutgoingMessage] = []
    private var pendingContextSnapshots: [String: Data] = [:]
    private var latestInventoryDate: Date?
    private var pendingInventory: WatchOfflineInventorySummary?
    private var preparingInventory = false
    private var inventoryFileInFlight: (name: String, canRetry: Bool)?
    private static let inventoryDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("goco-watch-inventory", isDirectory: true)

    /// Initializes the shared companion client early enough to register cached
    /// iPhone-hosted plugin descriptors before `WatchAccountStore` normalizes
    /// persisted `providerOrder`, without activating `WCSession` prematurely.
    public static func preloadCachedPluginDescriptors() {
        _ = shared
    }

    private override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: Self.pluginCatalogDefaultsKey),
           let cached = try? JSONDecoder().decode(WatchPluginCatalog.self, from: data) {
            pluginCatalog = cached
            registerPluginDescriptors(cached)
        }
    }

    private func updatePluginCatalog(_ catalog: WatchPluginCatalog) {
        pluginCatalog = catalog
        registerPluginDescriptors(catalog)
        if let data = try? JSONEncoder().encode(catalog) {
            UserDefaults.standard.set(data, forKey: Self.pluginCatalogDefaultsKey)
        }
    }

    // MARK: - Lifecycle

    public func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if session.activationState == .activated {
            completeActivationState(from: session, error: nil)
            return
        }
        guard !isActivationInFlight else { return }
        isActivationInFlight = true
        activationStartedAt = Date()
        session.activate()
        scheduleActivationTimeout()
    }

    public func refreshSessionState() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if session.activationState == .activated {
            if !session.isCompanionAppInstalled {
                scheduleCompanionInstallRefresh()
            }
            completeActivationState(from: session, error: nil)
        } else {
            activate()
        }
    }

    public func handleBackgroundTask(_ task: WKWatchConnectivityRefreshBackgroundTask) {
        pendingBackgroundTasks.append(task)
        guard WCSession.isSupported() else {
            completePendingBackgroundTasks()
            return
        }
        activate()
        let session = WCSession.default
        if contentPendingObservation == nil {
            contentPendingObservation = session.observe(\.hasContentPending, options: [.initial, .new]) { [weak self] observed, _ in
                let pending = observed.hasContentPending
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.hasContentPending = pending
                    self.completePendingBackgroundTasksIfIdle()
                }
            }
        }
        hasContentPending = session.hasContentPending
        completePendingBackgroundTasksIfIdle()
    }

    private func scheduleActivationTimeout() {
        activationTimeoutTask?.cancel()
        activationTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.activationTimeoutSeconds))
            guard !Task.isCancelled, let self else { return }
            guard WCSession.default.activationState != .activated else { return }
            self.isActivationInFlight = false
            self.isActivated = false
            GoCoRunLog.warning(.watch, "会话激活超时 seconds=\(Int(Self.activationTimeoutSeconds))")
            if self.lastAccountSyncError == nil {
                self.lastAccountSyncError = CompanionError.activationTimedOut.localizedDescription
            }
            self.completePendingBackgroundTasks()
        }
    }

    private func completeActivationState(from session: WCSession, error: Error?) {
        let wasActivated = isActivated
        activationTimeoutTask?.cancel()
        activationTimeoutTask = nil
        isActivationInFlight = false
        isActivated = session.activationState == .activated
        isReachable = session.isReachable
        isCompanionAppInstalled = session.isCompanionAppInstalled
        if let error {
            GoCoRunLog.warning(.watch, "会话激活失败 state=\(session.activationState.rawValue) reason=\(GoCoRunLog.describe(error))")
            lastAccountSyncError = error.localizedDescription
        } else {
            GoCoRunLog.debug(.watch, "会话已激活 activated=\(isActivated) reachable=\(isReachable) pending=\(pendingOutgoing.count)")
            if isActivated, lastAccountSyncError == CompanionError.activationTimedOut.localizedDescription
                        || lastAccountSyncError == CompanionError.notActivated.localizedDescription {
                lastAccountSyncError = nil
            }
        }
        if isActivated && !session.isCompanionAppInstalled {
            scheduleCompanionInstallRefresh()
        }
        if isActivated {
            _ = processContextIfPresent(session.receivedApplicationContext)
            if !pendingContextSnapshots.isEmpty {
                let snapshots = pendingContextSnapshots
                pendingContextSnapshots.removeAll()
                var context = session.applicationContext
                for (key, data) in snapshots {
                    context[key] = data
                }
                do {
                    try session.updateApplicationContext(context)
                } catch {
                    GoCoRunLog.warning(
                        .watch,
                        "刷新上下文快照失败 reason=\(GoCoRunLog.describe(error))"
                    )
                    for (key, data) in snapshots {
                        var singleContext = session.applicationContext
                        singleContext[key] = data
                        do {
                            try session.updateApplicationContext(singleContext)
                        } catch {
                            GoCoRunLog.warning(
                                .watch,
                                "重试上下文快照失败 key=\(key) bytes=\(data.count) reason=\(GoCoRunLog.describe(error))"
                            )
                            sendSnapshotFallback(data, on: session)
                        }
                    }
                }
            }
            let queued = pendingOutgoing
            pendingOutgoing.removeAll()
            for item in queued { sendReliably(item.data, contextKey: item.contextKey) }
            if !wasActivated {
                removeAbandonedInventoryFiles(on: session)
                enqueueInboundWork { [self] in await reportOfflineSnapshot() }
            }
            flushInventory()
        }
        hasContentPending = session.hasContentPending
        if error != nil || !isActivated {
            completePendingBackgroundTasks()
        } else {
            completePendingBackgroundTasksIfIdle()
        }
    }

    private func completePendingBackgroundTasksIfIdle() {
        guard isActivated,
              WCSession.default.activationState == .activated,
              !hasContentPending,
              inboundWorkTracker.isIdle else { return }
        completePendingBackgroundTasks()
    }

    private func completePendingBackgroundTasks() {
        guard !pendingBackgroundTasks.isEmpty else { return }
        let tasks = pendingBackgroundTasks
        pendingBackgroundTasks.removeAll()
        contentPendingObservation?.invalidate()
        contentPendingObservation = nil
        for task in tasks {
            task.setTaskCompletedWithSnapshot(false)
        }
    }

    private nonisolated func enqueueInboundWork(_ operation: @escaping @MainActor () async -> Void) {
        let tracker = inboundWorkTracker
        tracker.begin()
        Task { @MainActor [weak self] in
            defer {
                tracker.end()
                self?.completePendingBackgroundTasksIfIdle()
            }
            await operation()
        }
    }

    // MARK: - Outbound RPC to iPhone

    @discardableResult
    public func sendRemoteCommand(_ command: WatchRemoteCommand) async throws -> WatchRemotePlaybackState? {
        let reply = try await sendEnvelope(.remoteCommand(command))
        if case .remoteState(let state) = reply {
            applyRemoteState(state)
            return state
        }
        if case .ack(let ack) = reply, ack.saved { return nil }
        throw CompanionError.invalidReply
    }

    public func requestRemoteStateSnapshot() async throws -> WatchRemotePlaybackState? {
        try await sendRemoteCommand(.requestStateSnapshot)
    }

    public func requestCustomUnblock(
        for track: Track,
        quality: AudioQuality = .standard
    ) async throws -> WatchCustomUnblockResponse {
        let request = WatchCustomUnblockRequest(track: track, quality: quality)
        let reply = try await sendEnvelope(.customUnblockRequest(request))
        guard case .customUnblockResponse(let response) = reply,
              response.requestID == request.requestID else {
            throw CompanionError.invalidReply
        }
        return response
    }

    /// Resolves a plugin-provided track on the paired iPhone. Plugin runtime,
    /// package files and credentials never leave the phone.
    public func requestPluginStream(
        for track: Track,
        quality: AudioQuality = .standard
    ) async throws -> WatchCustomUnblockResponse {
        guard PluginSourceDirectory.shared.descriptor(for: track.provider) != nil else {
            throw CompanionError.invalidReply
        }
        guard isReachable else { throw CompanionError.unreachable }
        let response = try await requestCustomUnblock(for: track, quality: quality)
        if let message = response.errorMessage, !message.isEmpty {
            throw CompanionError.transport(message)
        }
        guard response.streamURL != nil else { throw CompanionError.invalidReply }
        return response
    }

    public func refreshBuiltInPluginFeed() async {
        guard !isRefreshingPluginFeed else { return }
        isRefreshingPluginFeed = true
        defer { isRefreshingPluginFeed = false }
        do {
            let fresh = try await PluginIndex.fetchBuiltIn()
            builtInPluginFeed = fresh
            pluginFeedError = nil
            if let data = try? JSONEncoder().encode(fresh) {
                UserDefaults.standard.set(data, forKey: Self.builtInPluginFeedDefaultsKey)
            }
        } catch {
            pluginFeedError = error.localizedDescription
        }
    }

    public func requestPluginInstall(pluginID: String) async throws {
        let request = WatchPluginInstallRequest(pluginID: pluginID)
        let reply = try await sendEnvelope(.pluginInstallRequest(request))
        guard case .pluginInstallResponse(let response) = reply,
              response.requestID == request.requestID else {
            throw CompanionError.invalidReply
        }
        guard response.installed else {
            throw CompanionError.transport(response.errorMessage ?? "无法安装插件")
        }
        if let catalog = response.catalog {
            updatePluginCatalog(catalog)
            WatchAccountStore.shared.refreshProviderOrder()
        }
    }

    /// Enables or disables one mirrored plugin source on the iPhone host.
    /// The watch never receives plugin code or credentials.
    public func requestPluginState(sourceID: String, state: String) async -> Bool {
        do {
            let reply = try await sendEnvelope(.pluginStateChange(.init(sourceID: sourceID, state: state)))
            guard case .ack(let ack) = reply else { return false }
            if ack.saved, let index = pluginCatalog.sources.firstIndex(where: { $0.id == sourceID }) {
                var sources = pluginCatalog.sources
                let source = sources[index]
                sources[index] = WatchPluginSource(
                    id: source.id, pluginID: source.pluginID, pluginName: source.pluginName,
                    name: source.name, shortName: source.shortName, state: state,
                    features: source.features, glyph: source.glyph, palette: source.palette,
                    pluginVersion: source.pluginVersion
                )
                // The phone owns this timestamp. Keeping the old value avoids a
                // fast watch clock rejecting the authoritative catalog that
                // follows this acknowledgement.
                updatePluginCatalog(WatchPluginCatalog(
                    sources: sources,
                    updatedAt: pluginCatalog.updatedAt
                ))
            }
            return ack.saved
        } catch {
            lastAccountSyncError = error.localizedDescription
            return false
        }
    }

    public func searchPlugin(
        sourceID: String,
        keyword: String,
        limit: Int = 30,
        offset: Int = 0
    ) async throws -> [Track] {
        let request = WatchPluginSearchRequest(
            sourceID: sourceID,
            keyword: keyword,
            limit: limit,
            offset: offset
        )
        let reply = try await sendEnvelope(.pluginSearchRequest(request))
        guard case .pluginSearchResponse(let response) = reply,
              response.requestID == request.requestID else {
            throw CompanionError.invalidReply
        }
        if let errorMessage = response.errorMessage, !errorMessage.isEmpty {
            throw CompanionError.transport(errorMessage)
        }
        return response.tracks
    }

    public func fetchPluginLyrics(for track: Track) async throws -> LyricResponse {
        let request = WatchPluginLyricsRequest(track: track)
        let reply = try await sendEnvelope(.pluginLyricsRequest(request))
        guard case .pluginLyricsResponse(let response) = reply,
              response.requestID == request.requestID else {
            throw CompanionError.invalidReply
        }
        if let errorMessage = response.errorMessage, !errorMessage.isEmpty {
            throw CompanionError.transport(errorMessage)
        }
        guard let lyric = response.lyric else {
            throw CompanionError.invalidReply
        }
        return lyric
    }

    public func requestPluginCatalog(
        sourceID: String,
        action: WatchPluginCatalogRequest.Action
    ) async throws -> WatchPluginCatalogResponse {
        let request = WatchPluginCatalogRequest(sourceID: sourceID, action: action)
        let reply = try await sendEnvelope(.pluginCatalogRequest(request))
        guard case .pluginCatalogResponse(let response) = reply,
              response.requestID == request.requestID else {
            throw CompanionError.invalidReply
        }
        if let errorMessage = response.errorMessage, !errorMessage.isEmpty {
            throw CompanionError.transport(errorMessage)
        }
        return response
    }

    public func requestAccountSync() async {
        guard WCSession.isSupported() else {
            lastAccountSyncError = CompanionError.unsupported.localizedDescription
            Self.trackAccountSyncResult(outcome: "failed", errorCategory: "unavailable")
            return
        }
        let session = WCSession.default
        session.delegate = self

        guard session.activationState == .activated else {
            let timedOut: Bool
            if let started = activationStartedAt,
               Date().timeIntervalSince(started) >= Self.activationTimeoutSeconds {
                lastAccountSyncError = CompanionError.activationTimedOut.localizedDescription
                timedOut = true
            } else {
                lastAccountSyncError = CompanionError.notActivated.localizedDescription
                timedOut = false
            }
            activate()
            if await WatchAccountStore.shared.syncFromCloud() {
                lastAccountSyncError = nil
                Self.trackAccountSyncResult(
                    outcome: "success",
                    itemCount: WatchAccountStore.shared.accounts.count
                )
            } else {
                Self.trackAccountSyncResult(
                    outcome: "failed",
                    errorCategory: timedOut ? "timeout" : "unavailable"
                )
            }
            return
        }

        isActivationInFlight = false
        isActivated = true
        isReachable = session.isReachable

        // A fresh launch tells the iPhone what is already on the watch, so
        // "已在手表" is right even if a receipt was missed while disconnected.
        if let inventory = await WatchOfflineManager.shared.inventorySummary() {
            sendOfflineInventory(inventory)
        }

        if session.isReachable {
            do {
                let reply = try await sendEnvelope(.syncRequest)
                switch reply {
                case .accountBundle(let bundle):
                    _ = try WatchAccountStore.shared.applyAccountBundle(bundle, force: true)
                    lastAccountSyncError = nil
                    Self.trackAccountSyncResult(
                        outcome: "success",
                        itemCount: bundle.accounts.count
                    )
                case .accountTransfer(let transfer):
                    _ = try WatchAccountStore.shared.applyLegacyTransfer(transfer, force: true)
                    lastAccountSyncError = nil
                    Self.trackAccountSyncResult(
                        outcome: "success",
                        itemCount: WatchAccountStore.shared.accounts.count
                    )
                case .ack(let ack) where !ack.saved && ack.accountCount == 0:
                    lastAccountSyncError = CompanionError.emptyIPhoneAccounts.localizedDescription
                    Self.trackAccountSyncResult(outcome: "failed", errorCategory: "other")
                case .remoteState(let state):
                    applyRemoteState(state)
                    if processContextIfPresent(session.receivedApplicationContext) {
                        lastAccountSyncError = nil
                        Self.trackAccountSyncResult(
                            outcome: "success",
                            itemCount: WatchAccountStore.shared.accounts.count
                        )
                    }
                default:
                    break
                }
                return
            } catch {
                if await fallbackAccountSync(from: session) {
                    lastAccountSyncError = nil
                    Self.trackAccountSyncResult(
                        outcome: "success",
                        itemCount: WatchAccountStore.shared.accounts.count
                    )
                } else {
                    lastAccountSyncError = error.localizedDescription
                    Self.trackAccountSyncResult(
                        outcome: "failed",
                        errorCategory: TelemetryErrorClassifier.classifyNetwork(error)
                    )
                }
                return
            }
        }

        // Even when iPhone is not actively reachable (common in Simulator or background),
        // applicationContext may already hold the synced account bundle.
        if await fallbackAccountSync(from: session) {
            lastAccountSyncError = nil
            Self.trackAccountSyncResult(
                outcome: "success",
                itemCount: WatchAccountStore.shared.accounts.count
            )
        } else {
            lastAccountSyncError = CompanionError.unreachable.localizedDescription
            Self.trackAccountSyncResult(outcome: "failed", errorCategory: "unavailable")
        }
    }

    private func fallbackAccountSync(from session: WCSession) async -> Bool {
        if processContextIfPresent(session.receivedApplicationContext) {
            return true
        }
        return await WatchAccountStore.shared.syncFromCloud(force: true)
    }

    private func sendEnvelope(_ envelope: WatchWireEnvelope) async throws -> WatchWireEnvelope {
        guard WCSession.isSupported() else { throw CompanionError.unsupported }
        let session = WCSession.default
        guard session.activationState == .activated else {
            activate()
            throw CompanionError.notActivated
        }
        if !session.isCompanionAppInstalled {
            for _ in 0..<3 {
                if session.isCompanionAppInstalled { break }
                _ = await refreshCompanionInstallation()
            }
        }
        guard session.isCompanionAppInstalled else {
            throw CompanionError.companionAppNotInstalled
        }
        guard session.isReachable else {
            throw CompanionError.unreachable
        }
        let payload = try envelope.encoded()
        return try await withCheckedThrowingContinuation { continuation in
            session.sendMessageData(payload) { replyData in
                guard !replyData.isEmpty, let decoded = try? WatchWireEnvelope.decode(replyData) else {
                    continuation.resume(throwing: CompanionError.invalidReply)
                    return
                }
                continuation.resume(returning: decoded)
            } errorHandler: { error in
                if let wcError = error as? WCError, wcError.code == .companionAppNotInstalled {
                    continuation.resume(throwing: CompanionError.companionAppNotInstalled)
                } else {
                    continuation.resume(throwing: CompanionError.transport(error.localizedDescription))
                }
            }
        }
    }

    private var companionRefreshTask: Task<Void, Never>?

    private func scheduleCompanionInstallRefresh() {
        guard companionRefreshTask == nil else { return }
        companionRefreshTask = Task { [weak self] in
            defer { self?.companionRefreshTask = nil }
            let delays: [Duration] = [.milliseconds(300), .seconds(1), .seconds(3)]
            for delay in delays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                if await self.refreshCompanionInstallation() { return }
            }
        }
    }

    @discardableResult
    private func refreshCompanionInstallation() async -> Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        guard session.activationState == .activated else { return false }
        if session.isCompanionAppInstalled {
            isCompanionAppInstalled = true
            isReachable = session.isReachable
            return true
        }
        session.delegate = self
        session.activate()
        try? await Task.sleep(for: .milliseconds(250))
        if session.isCompanionAppInstalled {
            isCompanionAppInstalled = true
            isReachable = session.isReachable
            GoCoRunLog.info(.watch, "已刷新配对 iPhone 安装状态")
            return true
        }
        return false
    }

    // MARK: - Inbound Dispatch

    private func handleIncomingData(_ data: Data, expectsLegacyReply: Bool = false, isLiveMessage: Bool = false) -> (reply: Data?, appliedAccounts: Bool) {
        guard let envelope = try? WatchWireEnvelope.decode(data) else {
            lastAccountSyncError = WatchAccountTransfer.TransferError.invalid.localizedDescription
            let fail = WatchAccountTransferReply(accountCount: 0, saved: false)
            return (try? JSONEncoder().encode(fail), false)
        }

        switch envelope {
        case .accountBundle(let bundle):
            do {
                let applied = try WatchAccountStore.shared.applyAccountBundle(bundle, force: isLiveMessage)
                if applied { lastAccountSyncError = nil }
                let ack = WatchAccountTransferReply(accountCount: bundle.accounts.count, saved: applied)
                return (try? WatchWireEnvelope.ack(ack).encoded(), applied)
            } catch {
                lastAccountSyncError = error.localizedDescription
                let ack = WatchAccountTransferReply(accountCount: 0, saved: false)
                return (try? WatchWireEnvelope.ack(ack).encoded(), false)
            }

        case .accountTransfer(let transfer):
            do {
                let applied = try WatchAccountStore.shared.applyLegacyTransfer(transfer, force: isLiveMessage)
                if applied { lastAccountSyncError = nil }
                let reply = WatchAccountTransferReply(accountCount: transfer.accounts.count, saved: applied)
                let replyData = expectsLegacyReply
                    ? (try? JSONEncoder().encode(reply))
                    : (try? WatchWireEnvelope.ack(reply).encoded())
                return (replyData, applied && !transfer.accounts.isEmpty)
            } catch {
                lastAccountSyncError = error.localizedDescription
                let reply = WatchAccountTransferReply(accountCount: 0, saved: false)
                return (try? JSONEncoder().encode(reply), false)
            }

        case .remoteState(let state):
            applyRemoteState(state)
            return (nil, false)

        case .offlineSyncConfig(let config):
            enqueueInboundWork {
                await WatchOfflineManager.shared.applySyncConfig(config)
            }
            return (try? WatchWireEnvelope.ack(.init(accountCount: 0, saved: true)).encoded(), false)

        case .playlistManifest(let manifest):
            // The write is versioned and idempotent, so a reply can be sent
            // before it finishes. Applying it again from the launch-time
            // application context is harmless: an older version is ignored.
            enqueueInboundWork {
                await WatchOfflineManager.shared.applyPlaylistManifest(manifest)
            }
            return (try? WatchWireEnvelope.ack(.init(accountCount: 0, saved: true)).encoded(), false)

        case .pluginCatalog(let catalog):
            guard catalog.updatedAt >= pluginCatalog.updatedAt else { return (nil, false) }
            updatePluginCatalog(catalog)
            WatchAccountStore.shared.refreshProviderOrder()
            return (try? WatchWireEnvelope.ack(.init(accountCount: 0, saved: true)).encoded(), false)

        case .feedbackSnapshot(let snapshot):
            enqueueInboundWork {
                _ = await FeedbackCenterModel.shared.applySyncSnapshot(snapshot)
            }
            return (try? WatchWireEnvelope.ack(.init(accountCount: 0, saved: true)).encoded(), false)

        case .offlineCleanupRequest(let request):
            // The iPhone asked the watch to make room now; the cleanup sends
            // its own fresh inventory, so no reply is needed here.
            enqueueInboundWork {
                await WatchOfflineManager.shared.runCleanupRequest(request)
            }
            return (nil, false)

        case .playlistDeletion(let deletion):
            // The playlist is gone on the iPhone: drop its membership here
            // too. Its audio stays until a sweep or quota pass reclaims it,
            // so a resume point's current track is never yanked mid-launch.
            enqueueInboundWork {
                await WatchOfflineManager.shared.dropPlaylistFromIPhone(deletion)
            }
            return (nil, false)

        case .remoteCommand, .offlineManifest, .customUnblockRequest, .customUnblockResponse,
             .syncRequest, .ack, .offlineReceipt, .offlineInventory, .playlistStatus,
             .offlineTransferState, .pluginStateChange, .pluginSearchRequest, .pluginSearchResponse,
             .pluginLyricsRequest, .pluginLyricsResponse, .pluginInstallRequest, .pluginInstallResponse,
             .pluginCatalogRequest, .pluginCatalogResponse, .feedbackSyncRequest:
            return (nil, false)
        }
    }

    /// Makes dynamic provider identities available to the shared watch catalog.
    /// The descriptor is metadata only. Requests still execute in the iPhone
    /// JavaScriptCore host or via synced native credentials on watchOS.
    private func registerPluginDescriptors(_ catalog: WatchPluginCatalog) {
        let incoming = Set(catalog.sources.compactMap { MusicProvider(rawValue: $0.id) })
        for provider in PluginSourceDirectory.shared.providers where !incoming.contains(provider) {
            PluginSourceDirectory.shared.remove(provider)
        }
        for source in catalog.sources {
            guard let provider = MusicProvider(rawValue: source.id) else { continue }
            let features = Set(source.features.compactMap(MusicServiceFeature.init(rawValue:)))
            PluginSourceDirectory.shared.register(PluginProviderDescriptor(
                provider: provider,
                name: source.name,
                shortName: source.shortName,
                features: features,
                palette: source.palette,
                glyph: source.glyph,
                pluginID: source.pluginID
            ))
        }
    }

    /// Send the watch's own view of stored files back to the iPhone so it can
    /// show "已在手表" without asking again, and drop entries deleted here.
    public func sendOfflineInventory(_ summary: WatchOfflineInventorySummary) {
        guard WCSession.isSupported() else { return }
        if let latestInventoryDate, summary.updatedAt <= latestInventoryDate { return }
        latestInventoryDate = summary.updatedAt
        pendingInventory = summary
        flushInventory()
    }

    /// A burst of imports can produce one large snapshot per song. Let an
    /// existing transfer finish, then send only the newest pending snapshot.
    private func flushInventory() {
        guard !preparingInventory, let summary = pendingInventory else { return }
        let session = WCSession.default
        guard session.activationState == .activated else {
            activate()
            return
        }
        guard inventoryFileInFlight == nil,
              !session.outstandingFileTransfers.contains(where: {
                  WatchInventoryTransport.isInventoryFile($0.file.metadata)
              }) else { return }

        pendingInventory = nil
        preparingInventory = true
        // Keep the background task alive through encoding and WCSession handoff.
        enqueueInboundWork { [self] in
            defer {
                preparingInventory = false
                flushInventory()
            }
            do {
                let payload = try await Task.detached(priority: .utility) {
                    try WatchInventoryTransport.prepare(summary)
                }.value
                guard pendingInventory == nil else { return }
                guard session.activationState == .activated else {
                    pendingInventory = summary
                    return
                }
                switch payload {
                case .envelope(let data):
                    sendSnapshot(data, contextKey: Self.envelopeUserInfoKey)
                case .file(let data):
                    let directory = Self.inventoryDirectory
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let url = directory.appendingPathComponent("\(UUID().uuidString).json")
                    try data.write(to: url, options: .atomic)
                    inventoryFileInFlight = (url.lastPathComponent, true)
                    _ = session.transferFile(url, metadata: WatchInventoryTransport.fileMetadata)
                }
                GoCoRunLog.info(
                    .inventory,
                    "已上报手表曲库 count=\(summary.storedHashes.count) availableBytes=\(summary.availableBytes.map(String.init) ?? "unknown")"
                )
            } catch {
                GoCoRunLog.error(.inventory, "手表曲库上报失败 reason=\(GoCoRunLog.describe(error))")
            }
        }
    }

    /// A transfer survives a watch app restart. Keep its source file intact
    /// and reclaim abandoned staging files from interrupted sends.
    private func removeAbandonedInventoryFiles(on session: WCSession) {
        let activeNames = Set(session.outstandingFileTransfers.compactMap { transfer in
            WatchInventoryTransport.isInventoryFile(transfer.file.metadata) ? transfer.file.fileURL.lastPathComponent : nil
        })
        let files = try? FileManager.default.contentsOfDirectory(at: Self.inventoryDirectory, includingPropertiesForKeys: nil)
        for url in files ?? [] where !activeNames.contains(url.lastPathComponent)
            && url.lastPathComponent != inventoryFileInFlight?.name {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Send the watch's readiness for one or more playlists so the iPhone's
    /// "已在手表 N/M" reflects the watch, not an assumption.
    public func sendPlaylistStatuses(_ statuses: [WatchPlaylistStatus]) {
        if let data = try? WatchWireEnvelope.playlistStatus(statuses).encoded() {
            sendReliably(data, contextKey: Self.playlistContextKey)
        } else {
            for status in statuses {
                guard let data = try? WatchWireEnvelope.playlistStatus([status]).encoded() else { continue }
                sendReliably(data)
            }
        }
    }

    /// Send one receipt after a file is stored (or failed) on the watch.
    public func sendOfflineReceipt(_ receipt: WatchOfflineReceipt) {
        guard let data = try? WatchWireEnvelope.offlineReceipt(receipt).encoded() else { return }
        let level: GoCoLogLevel = receipt.status == .stored ? .info : .error
        GoCoRunLog.shared.write(
            level,
            category: .receipt,
            message: "sent trackID=\(receipt.trackID) status=\(receipt.status.rawValue)"
        )
        sendReliably(data)
    }

    /// Tell the iPhone which tracks the watch still holds and which ones its
    /// resume point names, so its cold-start keep-set can be checked even for
    /// files the watch adopted without a hash.
    public func sendOfflineTransferState(_ state: WatchWireEnvelope.WatchOfflineTransferState) {
        guard let data = try? WatchWireEnvelope.offlineTransferState(state).encoded() else { return }
        sendSnapshot(data, contextKey: Self.transferStateContextKey)
    }

    public func requestFeedbackSync() {
        Task { @MainActor [weak self] in
            guard let self, self.isReachable else { return }
            guard let reply = try? await self.sendEnvelope(.feedbackSyncRequest),
                  case .feedbackSnapshot(let snapshot) = reply else {
                return
            }
            _ = await FeedbackCenterModel.shared.applySyncSnapshot(snapshot)
        }
    }

    public func pushFeedbackSnapshot() {
        Task { @MainActor [weak self] in
            guard let self, let data = await self.encodedFeedbackSnapshot() else { return }
            self.sendReliably(data)
        }
    }

    private func encodedFeedbackSnapshot() async -> Data? {
        for limit in [6, 3, 1] {
            guard let snapshot = await FeedbackCenterModel.shared.makeSyncSnapshot(limit: limit),
                  let data = try? WatchWireEnvelope.feedbackSnapshot(snapshot).encoded() else {
                continue
            }
            return data
        }
        return nil
    }

    /// Merge each latest snapshot into the context so an inventory update
    /// cannot erase playlist status. Point-in-time messages fall back to
    /// queued delivery when their live message fails.
    private func sendReliably(_ data: Data, contextKey: String? = nil) {
        let session = WCSession.default
        guard session.activationState == .activated else {
            pendingOutgoing.append(PendingOutgoingMessage(data: data, contextKey: contextKey))
            GoCoRunLog.debug(.watch, "消息已入队（会话未激活） bytes=\(data.count) queued=\(pendingOutgoing.count)")
            activate()
            return
        }
        if let contextKey {
            var context = session.applicationContext
            context[contextKey] = data
            do {
                try session.updateApplicationContext(context)
            } catch {
                GoCoRunLog.warning(.watch, "更新应用上下文失败 key=\(contextKey) reason=\(GoCoRunLog.describe(error))")
            }
        }
        guard session.isReachable else {
            GoCoRunLog.debug(.watch, "实时通道不可用，回退至后台队列 bytes=\(data.count)")
            session.transferUserInfo([Self.envelopeUserInfoKey: data])
            return
        }
        session.sendMessageData(data, replyHandler: nil) { error in
            GoCoRunLog.warning(.watch, "实时发送失败，回退至后台队列 bytes=\(data.count) reason=\(GoCoRunLog.describe(error))")
            Task { @MainActor in
                let activeSession = WCSession.default
                guard activeSession.activationState == .activated else { return }
                activeSession.transferUserInfo([Self.envelopeUserInfoKey: data])
            }
        }
    }

    /// Idempotent state snapshots keep only the newest value. Unlike a
    /// point-in-time receipt, an unreachable iPhone must not enqueue a fresh
    /// `transferUserInfo` copy for every checkpoint save.
    private func sendSnapshot(_ data: Data, contextKey: String) {
        let session = WCSession.default
        guard session.activationState == .activated else {
            pendingContextSnapshots[contextKey] = data
            activate()
            return
        }

        var context = session.applicationContext
        context[contextKey] = data
        do {
            try session.updateApplicationContext(context)
        } catch {
            GoCoRunLog.warning(
                .watch,
                "发送上下文快照失败 key=\(contextKey) bytes=\(data.count) fallback=message/userInfo reason=\(GoCoRunLog.describe(error))"
            )
            sendSnapshotFallback(data, on: session)
            return
        }

        guard session.isReachable else { return }
        session.sendMessageData(data, replyHandler: nil) { error in
            GoCoRunLog.warning(
                .watch,
                "实时发送快照失败，保留上下文 bytes=\(data.count) reason=\(GoCoRunLog.describe(error))"
            )
        }
    }

    private func sendSnapshotFallback(_ data: Data, on session: WCSession) {
        guard session.isReachable else {
            session.transferUserInfo([Self.envelopeUserInfoKey: data])
            return
        }
        session.sendMessageData(data, replyHandler: nil) { error in
            GoCoRunLog.warning(
                .watch,
                "快照回退实时发送失败，回退至后台队列 bytes=\(data.count) reason=\(GoCoRunLog.describe(error))"
            )
            Task { @MainActor in
                let activeSession = WCSession.default
                guard activeSession.activationState == .activated else { return }
                activeSession.transferUserInfo([Self.envelopeUserInfoKey: data])
            }
        }
    }

    private func reportOfflineSnapshot() async {
        let offlineManager = WatchOfflineManager.shared
        if let inventory = await offlineManager.inventorySummary() {
            sendOfflineInventory(inventory)
        }
        offlineManager.reportPlaylistStatuses()
    }

    /// A failed import must still answer the iPhone: a receipt carrying the
    /// track and its version is what clears that row's pending state.
    private func sendFailureReceipt(
        trackID: Int,
        sourceName: String = LocalTrackSource.sourceName,
        assetHash: String? = nil,
        reason: String,
        kind: WatchOfflineReceipt.FailureKind = .other
    ) {
        sendOfflineReceipt(WatchOfflineReceipt(
            trackID: trackID,
            sourceName: sourceName,
            assetHash: assetHash,
            status: .failed,
            byteCount: 0,
            failureReason: reason,
            failureKind: kind
        ))
    }

    /// Map an import error onto the two decisions the iPhone can offer: free
    /// space (clean up) versus anything a retry might solve.
    private static func failureKind(for error: Error) -> WatchOfflineReceipt.FailureKind {
        switch error {
        case OfflineAudioError.insufficientSpace:
            return .insufficientSpace
        case OfflineAudioError.invalidAudio, OfflineAudioError.incomplete,
             OfflineAudioError.checksumMismatch, OfflineAudioError.changedResource,
             OfflineAudioError.invalidResource:
            return .unreadable
        default:
            return .other
        }
    }

    private static func telemetryFailureReason(
        kind: WatchOfflineReceipt.FailureKind,
        error: Error? = nil
    ) -> String {
        switch kind {
        case .insufficientSpace:
            return "insufficient_space"
        case .unreadable:
            return "unreadable"
        case .other:
            return TelemetryErrorClassifier.classifyTransferFailure(error?.localizedDescription)
        }
    }

    private static func trackAccountSyncResult(
        outcome: String,
        errorCategory: String? = nil,
        itemCount: Int? = nil
    ) {
        var properties: [String: TelemetryValue] = [
            "sync_type": .string("watch_accounts"),
            "direction": .string("pull"),
            "outcome": .string(outcome),
        ]
        if let errorCategory, !errorCategory.isEmpty {
            properties["error_category"] = .string(errorCategory)
        }
        if let itemCount {
            properties["item_count_bucket"] = .string(TelemetryBuckets.count(itemCount))
        }
        TelemetryManager.shared.track(.syncResult, properties: properties)
    }

    private static func trackConnectivityTransferResult(
        manifest: WatchOfflineTransferManifest?,
        outcome: String,
        failureReason: String? = nil
    ) {
        var properties: [String: TelemetryValue] = [
            "channel": .string("watch_connectivity"),
            "outcome": .string(outcome),
        ]
        if let manifest {
            let sourcePlatform = (manifest.sourceName == LocalTrackSource.sourceName || manifest.track.isGoCoLocal)
                ? "local"
                : manifest.provider.rawValue
            properties["source_platform"] = .string(sourcePlatform)
            properties["encoding"] = .string(manifest.format.rawValue)
            if manifest.byteCount > 0 {
                properties["size_bucket"] = .string(TelemetryBuckets.bytes(manifest.byteCount))
            }
            if manifest.duration.isFinite, manifest.duration > 0 {
                let durationMs = SafeNumericConversion.milliseconds(fromSeconds: manifest.duration)
                properties["duration_bucket"] = .string(TelemetryBuckets.duration(ms: durationMs))
            }
        }
        if let failureReason, !failureReason.isEmpty {
            properties["failure_reason"] = .string(failureReason)
        }
        TelemetryManager.shared.track(.watchTransferResult, properties: properties)
    }

    private func applyRemoteState(_ state: WatchRemotePlaybackState) {
        remotePlaybackState = state
        onRemoteStateUpdate?(state)
        remoteStateSubject.send(state)
    }

    @discardableResult
    private func processPayloads(_ payloads: [Data], preferenceData: Data?) -> Bool {
        // Apply consent first. Handling an account or catalog can itself emit events.
        if let preferenceData,
           let preference = try? JSONDecoder().decode(WatchTelemetryPreference.self, from: preferenceData) {
            TelemetryManager.shared.applyPhonePreference(preference)
        }
        var appliedAccounts = false
        for data in payloads {
            if handleIncomingData(data).appliedAccounts {
                appliedAccounts = true
            }
        }
        return appliedAccounts
    }

    @discardableResult
    private func processContextIfPresent(_ context: [String: Any]) -> Bool {
        let payloads = Self.allEnvelopeKeys.compactMap { context[$0] as? Data }
        return processPayloads(payloads, preferenceData: context[WatchTelemetryPreference.contextKey] as? Data)
    }

    /// Synchronously moves a received `WCSessionFile` out of WatchConnectivity's ephemeral
    /// inbox before `session(_:didReceive:)` returns and the system deletes the original file.
    /// Falls back to a copy when the inbox file cannot be renamed (different volume).
    private nonisolated static func stageReceivedFile(_ file: WCSessionFile) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-watch-inbox", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let ext = file.fileURL.pathExtension.isEmpty ? "m4a" : file.fileURL.pathExtension
            let staged = dir.appendingPathComponent("inbox-\(UUID().uuidString).\(ext)")
            do {
                try FileManager.default.moveItem(at: file.fileURL, to: staged)
            } catch {
                try FileManager.default.copyItem(at: file.fileURL, to: staged)
            }
            return staged
        } catch {
            return nil
        }
    }
}

// MARK: - WCSessionDelegate

extension WatchCompanionClient: WCSessionDelegate {
    nonisolated public func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor in
            self.completeActivationState(from: session, error: error)
        }
    }

    nonisolated public func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        GoCoRunLog.debug(.watch, "连接可达性变更 reachable=\(reachable) state=\(session.activationState.rawValue)")
        Task { @MainActor in
            self.isReachable = reachable
            self.isCompanionAppInstalled = session.isCompanionAppInstalled
            if reachable {
                _ = try? await self.requestRemoteStateSnapshot()
                await self.reportOfflineSnapshot()
            }
        }
    }

    nonisolated public func sessionCompanionAppInstalledDidChange(_ session: WCSession) {
        let installed = session.isCompanionAppInstalled
        let reachable = session.isReachable
        GoCoRunLog.info(.watch, "iPhone App 安装状态变更 installed=\(installed) reachable=\(reachable)")
        Task { @MainActor in
            self.isCompanionAppInstalled = installed
            self.isReachable = reachable
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        GoCoRunLog.debug(.watch, "收到实时消息 bytes=\(messageData.count)")
        let tracker = inboundWorkTracker
        tracker.begin()
        Task { @MainActor [weak self] in
            defer {
                tracker.end()
                self?.completePendingBackgroundTasksIfIdle()
            }
            guard let self else { return }
            _ = self.handleIncomingData(messageData, isLiveMessage: true)
        }
    }

    nonisolated public func session(
        _ session: WCSession,
        didReceiveMessageData messageData: Data,
        replyHandler: @escaping (Data) -> Void
    ) {
        GoCoRunLog.debug(.watch, "收到消息回复 bytes=\(messageData.count)")
        let isLegacyTransfer = (try? WatchAccountTransfer.decode(messageData)) != nil
        let tracker = inboundWorkTracker
        tracker.begin()
        Task { @MainActor [weak self] in
            defer {
                tracker.end()
                self?.completePendingBackgroundTasksIfIdle()
            }
            guard let self else { return }
            let reply = self.handleIncomingData(messageData, expectsLegacyReply: isLegacyTransfer, isLiveMessage: true).reply ?? Data()
            replyHandler(reply)
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let data = message[WatchTelemetryPreference.contextKey] as? Data else { return }
        enqueueInboundWork { [weak self] in
            _ = self?.processPayloads([], preferenceData: data)
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let preference = applicationContext[WatchTelemetryPreference.contextKey] as? Data
        let payloads = Self.allEnvelopeKeys.compactMap { applicationContext[$0] as? Data }
        guard preference != nil || !payloads.isEmpty else { return }
        let bytes = payloads.reduce(0) { $0 + $1.count }
        GoCoRunLog.debug(.watch, "收到上下文更新 payloads=\(payloads.count) bytes=\(bytes)")
        let hasContentPending = session.hasContentPending
        let tracker = inboundWorkTracker
        tracker.begin()
        Task { @MainActor [weak self] in
            defer {
                tracker.end()
                self?.completePendingBackgroundTasksIfIdle()
            }
            guard let self else { return }
            _ = self.processPayloads(payloads, preferenceData: preference)
            self.hasContentPending = hasContentPending
            self.completePendingBackgroundTasksIfIdle()
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let preference = userInfo[WatchTelemetryPreference.contextKey] as? Data
        let payloads = Self.allEnvelopeKeys.compactMap { userInfo[$0] as? Data }
        guard preference != nil || !payloads.isEmpty else { return }
        let bytes = payloads.reduce(0) { $0 + $1.count }
        GoCoRunLog.debug(.watch, "收到后台传输消息 payloads=\(payloads.count) bytes=\(bytes)")
        let hasContentPending = session.hasContentPending
        let tracker = inboundWorkTracker
        tracker.begin()
        Task { @MainActor [weak self] in
            defer {
                tracker.end()
                self?.completePendingBackgroundTasksIfIdle()
            }
            guard let self else { return }
            _ = self.processPayloads(payloads, preferenceData: preference)
            self.hasContentPending = hasContentPending
            self.completePendingBackgroundTasksIfIdle()
        }
    }

    nonisolated public func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard WatchInventoryTransport.isInventoryFile(fileTransfer.file.metadata) else { return }
        let name = fileTransfer.file.fileURL.lastPathComponent
        enqueueInboundWork { [self] in
            let url = Self.inventoryDirectory.appendingPathComponent(name)
            let current = inventoryFileInFlight?.name == name
            if let error {
                GoCoRunLog.warning(.inventory, "曲库快照传输失败 reason=\(GoCoRunLog.describe(error))")
                if current, inventoryFileInFlight?.canRetry == true, pendingInventory == nil,
                   session.activationState == .activated, FileManager.default.fileExists(atPath: url.path) {
                    inventoryFileInFlight = (name, false)
                    _ = session.transferFile(url, metadata: WatchInventoryTransport.fileMetadata)
                    return
                }
            }
            try? FileManager.default.removeItem(at: url)
            if current { inventoryFileInFlight = nil }
            flushInventory()
        }
    }

    nonisolated public func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // A large playlist manifest travels as a file (it cannot fit one
        // wire payload). The body names its own playlist and version; the
        // envelope is only a descriptor, but a mismatch means a corrupt
        // send, so both must agree before anything is applied.
        if let envelope = WatchPlaylistFileEnvelope.fromTransferMetadata(file.metadata),
           let stagedURL = Self.stageReceivedFile(file) {
            let tracker = inboundWorkTracker
            tracker.begin()
            Task { @MainActor [weak self] in
                defer {
                    try? FileManager.default.removeItem(at: stagedURL)
                    tracker.end()
                    self?.completePendingBackgroundTasksIfIdle()
                }
                guard let manifest = WatchPlaylistFileEnvelope.readManifest(from: stagedURL, matching: envelope) else {
                    return
                }
                await WatchOfflineManager.shared.applyPlaylistManifest(manifest)
                if let inventory = await WatchOfflineManager.shared.inventorySummary() {
                    sendOfflineInventory(inventory)
                }
            }
            return
        }
        // A cover travels on its own transfer, beside the audio. It is filed
        // against the audio version named in the sidecar and never counts
        // toward readiness.
        if let sidecar = WatchOfflineArtworkSidecar.fromTransferMetadata(file.metadata) {
            guard let stagedURL = Self.stageReceivedFile(file) else { return }
            let tracker = inboundWorkTracker
            tracker.begin()
            Task { @MainActor [weak self] in
                defer {
                    try? FileManager.default.removeItem(at: stagedURL)
                    tracker.end()
                    self?.completePendingBackgroundTasksIfIdle()
                }
                await WatchOfflineManager.shared.storeArtworkSidecar(sidecar, at: stagedURL)
            }
            return
        }
        let manifest: WatchOfflineTransferManifest
        do {
            manifest = try WatchOfflineTransferManifest.decodeTransferMetadata(file.metadata)
        } catch {
            let receipt = WatchOfflineTransferManifest.failureReceipt(
                from: file.metadata, reason: String(localized: "Apple Watch 无法读取传输的文件"))
            let trackID = receipt?.trackID
            GoCoRunLog.error(.watch, "无法读取传输清单 trackID=\(trackID.map(String.init) ?? "unknown") reason=\(GoCoRunLog.describe(error))")
            enqueueInboundWork { [weak self] in
                if let receipt { self?.sendOfflineReceipt(receipt) }
                Self.trackConnectivityTransferResult(
                    manifest: nil,
                    outcome: "failed",
                    failureReason: "unreadable"
                )
            }
            return
        }
        guard let stagedURL = Self.stageReceivedFile(file) else {
            GoCoRunLog.error(.watch, "暂存传输文件失败 trackID=\(manifest.track.id)")
            enqueueInboundWork { [weak self] in
                self?.sendFailureReceipt(
                    trackID: manifest.track.id,
                    sourceName: manifest.sourceName,
                    assetHash: manifest.assetHash,
                    reason: String(localized: "Apple Watch 无法读取传输的文件"),
                    kind: .unreadable)
                Self.trackConnectivityTransferResult(
                    manifest: manifest,
                    outcome: "failed",
                    failureReason: "unreadable"
                )
            }
            return
        }
        let tracker = inboundWorkTracker
        tracker.begin()
        Task { @MainActor [weak self] in
            defer {
                try? FileManager.default.removeItem(at: stagedURL)
                tracker.end()
                self?.completePendingBackgroundTasksIfIdle()
            }
            do {
                GoCoRunLog.info(
                    .watch,
                    "已接收传输文件 trackID=\(manifest.track.id) bytes=\(manifest.byteCount)"
                )
                try await WatchOfflineManager.shared.importTransferredFile(at: stagedURL, manifest: manifest)
                // The receipt names the version actually stored.
                sendOfflineReceipt(WatchOfflineReceipt(
                    manifest: manifest, status: .stored, byteCount: manifest.byteCount))
                Self.trackConnectivityTransferResult(
                    manifest: manifest,
                    outcome: "stored"
                )
            } catch {
                GoCoRunLog.error(
                    .watch,
                    "导入传输文件失败 trackID=\(manifest.track.id) reason=\(GoCoRunLog.describe(error))"
                )
                // E.g. a delete was requested while this track played: the
                // user's deletion stands, but it is not an error to show.
                if case OfflineAudioError.retained = error {
                    sendFailureReceipt(trackID: manifest.track.id, sourceName: manifest.sourceName,
                                       assetHash: manifest.assetHash,
                                       reason: String(localized: "此歌曲正在播放且已被删除，本次传输未保存"))
                    Self.trackConnectivityTransferResult(
                        manifest: manifest,
                        outcome: "failed",
                        failureReason: "other"
                    )
                } else {
                    let kind = Self.failureKind(for: error)
                    sendFailureReceipt(trackID: manifest.track.id, sourceName: manifest.sourceName,
                                       assetHash: manifest.assetHash,
                                       reason: error.localizedDescription,
                                       kind: kind)
                    Self.trackConnectivityTransferResult(
                        manifest: manifest,
                        outcome: "failed",
                        failureReason: Self.telemetryFailureReason(kind: kind, error: error)
                    )
                }
            }
            if let inventory = await WatchOfflineManager.shared.inventorySummary() {
                sendOfflineInventory(inventory)
            }
        }
    }
}
