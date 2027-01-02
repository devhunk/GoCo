import Combine
import Foundation

@MainActor
public final class SponsorEntitlementManager: ObservableObject {
    public static let shared = SponsorEntitlementManager()

    @Published public private(set) var status: SponsorEntitlementStatus = .free
    @Published public private(set) var config: SponsorRemoteConfig = .secureDefault
    @Published public private(set) var subscriberID: String?
    @Published public private(set) var expiresAt: Date?
    @Published public private(set) var boundDevices: [SponsorBoundDevice] = []
    @Published public private(set) var maxDevices: Int = SponsorRemoteConfig.secureDefault.defaultMaxDevices
    @Published public private(set) var hasClaimedTrialLocally: Bool = false
    @Published public private(set) var isRefreshing: Bool = false
    @Published public private(set) var clockTampered: Bool = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var pendingDeviceLimitDevices: [SponsorBoundDevice]?

    private let apiClient: any SponsorAPIClientProtocol
    private let identity: SponsorDeviceIdentity
    private let cacheStore: any SponsorStateStoring
    private let publicKeyProvider: () -> String?
    private let now: () -> Date
    private let deviceInfoProvider: @MainActor () -> (name: String, osVersion: String, appVersion: String)
    private let notificationCenter: NotificationCenter

    private var cachedState: SponsorCachedState
    private var verifiedLease: SponsorLeasePayload?
    private var lastForegroundRefreshAt: Date?
    private var verifiedOnlineLocalNow: Date?
    private var verifiedOnlineServerIat: TimeInterval?
    private var activeRefreshTask: Task<Void, Never>?

    public convenience init() {
        self.init(
            apiClient: SponsorAPIClient(),
            identity: .shared,
            cacheStore: SponsorFileStateStore(),
            publicKeyProvider: { SponsorConfig.publicKey },
            now: { Date() },
            deviceInfoProvider: {
                (SponsorConfig.currentDeviceName, SponsorConfig.currentOSVersion, SponsorConfig.currentAppVersion)
            },
            notificationCenter: .default
        )
    }

    init(
        apiClient: any SponsorAPIClientProtocol,
        identity: SponsorDeviceIdentity,
        cacheStore: any SponsorStateStoring,
        publicKeyProvider: @escaping () -> String?,
        now: @escaping () -> Date = { Date() },
        deviceInfoProvider: @escaping @MainActor () -> (name: String, osVersion: String, appVersion: String) = {
            ("Test Device", "macOS 15.0", "1.0.0")
        },
        notificationCenter: NotificationCenter = .default
    ) {
        self.apiClient = apiClient
        self.identity = identity
        self.cacheStore = cacheStore
        self.publicKeyProvider = publicKeyProvider
        self.now = now
        self.deviceInfoProvider = deviceInfoProvider
        self.notificationCenter = notificationCenter
        self.cachedState = cacheStore.load()
        hydrateFromCache()
    }

    // MARK: - Computed Entitlement Gates

    public var hasActiveEntitlement: Bool {
        !clockTampered && (status == .active || status == .trial || status == .legacyGrace)
    }

    public var canUsePlugins: Bool {
        (!config.gateEnabled || !config.gatePluginsEnabled) || hasActiveEntitlement
    }

    public var canUseICloudSync: Bool {
        (!config.gateEnabled || !config.gateICloudSyncEnabled) || hasActiveEntitlement
    }

    public var canPlayDownloadedPluginTracks: Bool {
        (!config.gateEnabled || !config.gateDownloadedTracksEnabled) || hasActiveEntitlement
    }

    public var canSyncWatchOnlineAccounts: Bool {
        (!config.gateEnabled || !config.gateWatchAccountSyncEnabled) || hasActiveEntitlement
    }

    public var canTransferLocalToWatch: Bool {
        (!config.gateEnabled || !config.gateWatchLocalTransferEnabled) || hasActiveEntitlement
    }

    public var shouldShowAboutSponsorEntry: Bool {
        config.showAboutSponsorEntry
    }

    public var shouldDefaultToLibraryTab: Bool {
        !canUsePlugins && config.defaultFreeTabLibrary
    }

    public var canStartNewUserTrial: Bool {
        config.newUserTrialEnabled && !hasClaimedTrialLocally && !hasActiveEntitlement && status != .revoked
    }

    public var currentLeaseToken: String? {
        guard hasActiveEntitlement, !clockTampered, verifiedLease != nil else { return nil }
        return cachedState.leaseToken
    }

    public var daysRemaining: Int? {
        guard hasActiveEntitlement, let expiresAt else { return nil }
        let remaining = expiresAt.timeIntervalSince(effectiveNow())
        guard remaining > 0 else { return 0 }
        return Int(ceil(remaining / 86_400))
    }

    public var reminderMessage: String? {
        if clockTampered {
            return "检测到系统时间异常，请联网校准并刷新赞助状态"
        }
        if status == .offlineExpired {
            return "离线宽限期已过，请联网验证赞助权益"
        }
        guard hasActiveEntitlement,
              config.expiryReminderDays > 0,
              let days = daysRemaining,
              days <= config.expiryReminderDays else {
            return nil
        }
        switch status {
        case .trial:
            return "试用还剩 \(days) 天到期"
        case .legacyGrace:
            return "老用户过渡期还剩 \(days) 天到期"
        default:
            return "赞助权益还剩 \(days) 天到期"
        }
    }

    // MARK: - Lifecycle & Actions

    public func bootstrap(hasPreExistingPlugins: Bool = false) async {
        hydrateFromCache()
        await refreshNow()
        if hasPreExistingPlugins {
            await claimLegacyGraceIfEligible(installedPluginCount: 1)
        } else if config.newUserTrialEnabled
                    && config.newUserTrialAutoStart
                    && !hasClaimedTrialLocally
                    && !hasActiveEntitlement
                    && status != .revoked {
            try? await startNewUserTrial()
        }
    }

    public func handleForeground() async {
        reevaluateStatus()
        let interval = TimeInterval(max(1, config.leaseRefreshIntervalHours)) * 3_600
        let needsRefresh: Bool
        if clockTampered || status == .offlineExpired {
            needsRefresh = true
        } else if let last = lastForegroundRefreshAt {
            needsRefresh = now().timeIntervalSince(last) >= interval
        } else {
            needsRefresh = true
        }
        if needsRefresh {
            await refreshNow()
        }
    }

    public func refreshNow(replaceDeviceID: String? = nil) async {
        if replaceDeviceID == nil, let activeRefreshTask {
            return await activeRefreshTask.value
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performRefresh(replaceDeviceID: replaceDeviceID)
        }
        if replaceDeviceID == nil {
            activeRefreshTask = task
        }
        await task.value
        if replaceDeviceID == nil {
            activeRefreshTask = nil
        }
    }

    public func redeem(code: String, replaceDeviceID: String? = nil) async throws {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SponsorAPIError.invalidCode
        }
        isRefreshing = true
        defer { isRefreshing = false }
        let deviceID = identity.deviceID()
        let info = deviceInfoProvider()
        do {
            let response = try await apiClient.redeem(
                code: trimmed,
                deviceID: deviceID,
                deviceName: info.name,
                osVersion: info.osVersion,
                appVersion: info.appVersion,
                replaceDeviceID: replaceDeviceID,
                sessionToken: identity.loadSession()?.sessionToken
            )
            try applyActivationResponse(response, deviceID: deviceID, markTrialClaimed: false)
        } catch let SponsorAPIError.deviceLimitReached(maxDevices, devices, message) {
            self.maxDevices = maxDevices
            self.boundDevices = devices
            self.pendingDeviceLimitDevices = devices
            self.lastError = message.isEmpty ? "已达到设备数量上限" : message
            throw SponsorAPIError.deviceLimitReached(maxDevices: maxDevices, devices: devices, message: message)
        } catch {
            self.lastError = error.localizedDescription
            throw error
        }
    }

    public func startNewUserTrial() async throws {
        guard config.newUserTrialEnabled else {
            throw SponsorAPIError.trialDisabled
        }
        guard !hasClaimedTrialLocally else {
            throw SponsorAPIError.trialAlreadyClaimed
        }
        isRefreshing = true
        defer { isRefreshing = false }
        let deviceID = identity.deviceID()
        let info = deviceInfoProvider()
        do {
            let response = try await apiClient.startTrial(
                sessionToken: identity.loadSession()?.sessionToken,
                deviceID: deviceID,
                deviceName: info.name,
                osVersion: info.osVersion,
                appVersion: info.appVersion
            )
            try applyActivationResponse(response, deviceID: deviceID, markTrialClaimed: true)
        } catch SponsorAPIError.trialAlreadyClaimed {
            markTrialClaimedLocallyAndSync()
            self.lastError = SponsorAPIError.trialAlreadyClaimed.localizedDescription
            throw SponsorAPIError.trialAlreadyClaimed
        } catch {
            self.lastError = error.localizedDescription
            throw error
        }
    }

    public func claimLegacyGraceIfEligible(installedPluginCount: Int) async {
        guard installedPluginCount > 0,
              config.legacyGraceEnabled,
              !hasClaimedTrialLocally,
              !hasActiveEntitlement,
              status != .revoked else {
            return
        }
        if let cutoff = config.legacyGraceCutoffAt,
           Int64(now().timeIntervalSince1970) > cutoff {
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        let deviceID = identity.deviceID()
        let info = deviceInfoProvider()
        do {
            let response = try await apiClient.claimLegacyGrace(
                sessionToken: identity.loadSession()?.sessionToken,
                deviceID: deviceID,
                deviceName: info.name,
                osVersion: info.osVersion,
                appVersion: info.appVersion,
                installedPluginCount: installedPluginCount
            )
            try applyActivationResponse(response, deviceID: deviceID, markTrialClaimed: true)
        } catch SponsorAPIError.trialAlreadyClaimed {
            markTrialClaimedLocallyAndSync()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func unbindDevice(_ targetDeviceID: String) async throws {
        guard let session = identity.loadSession() else {
            throw SponsorAPIError.unauthorized("尚未绑定赞助账户")
        }
        isRefreshing = true
        defer { isRefreshing = false }
        let currentID = identity.deviceID()
        let response = try await apiClient.unbindDevice(
            targetDeviceID: targetDeviceID,
            sessionToken: session.sessionToken,
            deviceID: currentID
        )
        maxDevices = response.maxDevices
        boundDevices = response.devices
        cachedState.maxDevices = response.maxDevices
        cachedState.boundDevices = response.devices
        if pendingDeviceLimitDevices != nil {
            pendingDeviceLimitDevices = response.devices
        }
        if targetDeviceID.lowercased() == currentID.lowercased() {
            cachedState.leaseToken = nil
            verifiedLease = nil
        }
        cacheStore.save(cachedState)
        reevaluateStatus()
    }

    public func requestGateUI(_ reason: SponsorGateReason) {
        notificationCenter.post(name: .gocoSponsorGateRequested, object: reason.rawValue)
    }

    public func canAccessBuiltInPluginFeedHost(_ url: URL) -> Bool {
        guard SponsorConfig.isBuiltInPluginFeedHost(url) else { return true }
        guard config.pluginFeedRequireToken, config.gateEnabled, config.gatePluginsEnabled else {
            return true
        }
        return currentLeaseToken != nil
    }

    public func authorizationHeaderForPluginFeed(_ url: URL) -> String? {
        guard SponsorConfig.isBuiltInPluginFeedHost(url),
              let token = currentLeaseToken,
              !token.isEmpty else {
            return nil
        }
        return "Bearer \(token)"
    }

    // MARK: - Internal State Transitions

    private func performRefresh(replaceDeviceID: String?) async {
        isRefreshing = true
        defer { isRefreshing = false }
        let deviceID = identity.deviceID()

        guard let session = identity.loadSession() else {
            do {
                let response = try await apiClient.fetchConfig(deviceID: deviceID)
                applyConfigToken(response.configToken, markOnline: true)
                lastForegroundRefreshAt = now()
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
            cacheStore.save(cachedState)
            reevaluateStatus()
            return
        }

        let info = deviceInfoProvider()
        do {
            let response = try await apiClient.refresh(
                sessionToken: session.sessionToken,
                deviceID: deviceID,
                deviceName: info.name,
                osVersion: info.osVersion,
                appVersion: info.appVersion,
                replaceDeviceID: replaceDeviceID
            )
            if let configToken = response.configToken {
                applyConfigToken(configToken, markOnline: true)
            }
            if response.revoked == true {
                cachedState.revoked = true
                cachedState.leaseToken = nil
                verifiedLease = nil
                markOnlineVerified(serverIat: nil)
            } else if let leaseToken = response.leaseToken {
                let lease = try SponsorTokenVerifier.verifyLease(
                    leaseToken,
                    publicKey: publicKeyProvider(),
                    expectedDeviceID: deviceID
                )
                cachedState.revoked = false
                cachedState.leaseToken = leaseToken
                cachedState.subscriberID = lease.sub
                cachedState.expiresAt = Date(timeIntervalSince1970: TimeInterval(lease.exp))
                verifiedLease = lease
                markOnlineVerified(serverIat: TimeInterval(lease.iat))
            } else {
                cachedState.revoked = false
                cachedState.leaseToken = nil
                verifiedLease = nil
                if let exp = response.expiresAt {
                    cachedState.expiresAt = exp
                }
                markOnlineVerified(serverIat: nil)
            }
            if let sub = response.subscriberID, !sub.isEmpty {
                cachedState.subscriberID = sub
            }
            if let devices = response.devices {
                cachedState.boundDevices = devices
            }
            if let max = response.maxDevices {
                cachedState.maxDevices = max
            }
            pendingDeviceLimitDevices = nil
            lastForegroundRefreshAt = now()
            lastError = nil
        } catch let SponsorAPIError.deviceLimitReached(maxDevices, devices, message) {
            self.maxDevices = maxDevices
            self.boundDevices = devices
            self.pendingDeviceLimitDevices = devices
            cachedState.maxDevices = maxDevices
            cachedState.boundDevices = devices
            lastError = message.isEmpty ? "已达到设备数量上限" : message
        } catch {
            lastError = error.localizedDescription
        }
        cacheStore.save(cachedState)
        reevaluateStatus()
    }

    private func applyActivationResponse(
        _ response: SponsorRedeemResponse,
        deviceID: String,
        markTrialClaimed: Bool
    ) throws {
        guard let leaseToken = response.leaseToken else {
            throw SponsorAPIError.server("服务端未返回有效权益凭证")
        }
        let lease: SponsorLeasePayload
        do {
            lease = try SponsorTokenVerifier.verifyLease(
                leaseToken,
                publicKey: publicKeyProvider(),
                expectedDeviceID: deviceID
            )
        } catch {
            throw SponsorAPIError.server(error.localizedDescription)
        }

        if let configToken = response.configToken {
            applyConfigToken(configToken, markOnline: true)
        }
        identity.saveSession(SponsorSession(subscriberID: response.subscriberID, sessionToken: response.sessionToken))
        if markTrialClaimed {
            markTrialClaimedLocallyAndSync()
        }
        cachedState.revoked = false
        cachedState.leaseToken = leaseToken
        cachedState.subscriberID = response.subscriberID
        cachedState.expiresAt = Date(timeIntervalSince1970: TimeInterval(lease.exp))
        if let devices = response.devices {
            cachedState.boundDevices = devices
        }
        if let max = response.maxDevices {
            cachedState.maxDevices = max
        }
        verifiedLease = lease
        pendingDeviceLimitDevices = nil
        lastForegroundRefreshAt = now()
        lastError = nil
        markOnlineVerified(serverIat: TimeInterval(lease.iat))
        cacheStore.save(cachedState)
        reevaluateStatus()
    }

    private func applyConfigToken(_ token: String, markOnline: Bool) {
        let minVersion = cachedState.cachedConfigVersion > 0 ? cachedState.cachedConfigVersion : nil
        guard let payload = try? SponsorTokenVerifier.verifyConfig(
            token,
            publicKey: publicKeyProvider(),
            minConfigVersion: minVersion
        ) else {
            return
        }
        cachedState.configToken = token
        cachedState.cachedConfigVersion = payload.configVersion
        cachedState.cachedConfig = payload.config
        if markOnline {
            markOnlineVerified(serverIat: TimeInterval(payload.iat))
        }
    }

    private func markOnlineVerified(serverIat: TimeInterval?) {
        let localNow = now()
        let hwm = max(cachedState.highWaterMark, serverIat ?? 0, localNow.timeIntervalSince1970)
        cachedState.highWaterMark = hwm
        cachedState.lastVerifiedAt = localNow
        verifiedOnlineLocalNow = localNow
        if let serverIat {
            verifiedOnlineServerIat = max(verifiedOnlineServerIat ?? 0, serverIat)
        }
        clockTampered = false
    }

    private func markTrialClaimedLocallyAndSync() {
        identity.markTrialClaimed()
        cachedState.hasClaimedTrialLocally = true
        hasClaimedTrialLocally = true
        cacheStore.save(cachedState)
    }

    private func hydrateFromCache() {
        let publicKey = publicKeyProvider()
        if let configToken = cachedState.configToken,
           let payload = try? SponsorTokenVerifier.verifyConfig(configToken, publicKey: publicKey) {
            cachedState.cachedConfigVersion = max(cachedState.cachedConfigVersion, payload.configVersion)
            cachedState.cachedConfig = payload.config
            config = payload.config
        } else {
            config = .secureDefault
            cachedState.cachedConfig = .secureDefault
        }

        if let leaseToken = cachedState.leaseToken,
           let lease = try? SponsorTokenVerifier.verifyLease(
               leaseToken,
               publicKey: publicKey,
               expectedDeviceID: identity.deviceID()
           ) {
            verifiedLease = lease
            cachedState.subscriberID = lease.sub
            cachedState.expiresAt = Date(timeIntervalSince1970: TimeInterval(lease.exp))
        } else {
            verifiedLease = nil
        }

        subscriberID = cachedState.subscriberID ?? identity.loadSession()?.subscriberID
        expiresAt = cachedState.expiresAt
        boundDevices = cachedState.boundDevices
        maxDevices = max(1, cachedState.maxDevices)
        hasClaimedTrialLocally = cachedState.hasClaimedTrialLocally || identity.hasClaimedTrial()
        reevaluateStatus()
    }

    private func effectiveNow() -> Date {
        let localNow = now()
        if let onlineServer = verifiedOnlineServerIat,
           let onlineLocal = verifiedOnlineLocalNow {
            let elapsed = max(0, localNow.timeIntervalSince(onlineLocal))
            return Date(timeIntervalSince1970: max(localNow.timeIntervalSince1970, onlineServer + elapsed))
        }
        return localNow
    }

    private func reevaluateStatus() {
        let localNow = now()
        let tolerance = SponsorConfig.clockRollbackToleranceSeconds
        let rolledBackOffline = localNow.timeIntervalSince1970 + tolerance < cachedState.highWaterMark
        let rolledBackAfterOnline: Bool
        if let onlineLocal = verifiedOnlineLocalNow {
            rolledBackAfterOnline = localNow.timeIntervalSince1970 + tolerance < onlineLocal.timeIntervalSince1970
        } else {
            rolledBackAfterOnline = rolledBackOffline
        }

        if verifiedOnlineLocalNow == nil {
            clockTampered = rolledBackOffline
        } else if rolledBackAfterOnline {
            verifiedOnlineLocalNow = nil
            verifiedOnlineServerIat = nil
            clockTampered = true
        }

        subscriberID = cachedState.subscriberID ?? identity.loadSession()?.subscriberID
        expiresAt = cachedState.expiresAt
        boundDevices = cachedState.boundDevices
        maxDevices = max(1, cachedState.maxDevices)
        hasClaimedTrialLocally = cachedState.hasClaimedTrialLocally || identity.hasClaimedTrial()
        config = cachedState.cachedConfig

        status = Self.evaluateStatus(
            revoked: cachedState.revoked,
            lease: verifiedLease,
            deviceID: identity.deviceID(),
            clockTampered: clockTampered,
            offlineGraceDays: config.offlineGraceDays,
            now: effectiveNow()
        )
    }

    static func evaluateStatus(
        revoked: Bool,
        lease: SponsorLeasePayload?,
        deviceID: String,
        clockTampered: Bool,
        offlineGraceDays: Int,
        now: Date
    ) -> SponsorEntitlementStatus {
        if revoked { return .revoked }
        guard let lease,
              lease.dev.lowercased() == deviceID.lowercased() else {
            return .free
        }
        if clockTampered {
            return .offlineExpired
        }
        let nowSec = Int64(now.timeIntervalSince1970)
        if nowSec >= lease.exp {
            return .expired
        }
        let configuredLeaseCeiling = lease.iat + Int64(max(0, offlineGraceDays)) * 86_400
        let effectiveLeaseExp = min(lease.leaseExp, configuredLeaseCeiling)
        if nowSec >= effectiveLeaseExp {
            return .offlineExpired
        }
        switch lease.plan {
        case .subscription: return .active
        case .trial: return .trial
        case .legacyGrace: return .legacyGrace
        }
    }
}
