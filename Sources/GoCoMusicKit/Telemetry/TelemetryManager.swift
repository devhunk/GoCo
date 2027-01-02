import Combine
import Foundation

@MainActor
public final class TelemetryManager: ObservableObject {
    public static let shared = TelemetryManager()
    public static let enabledDefaultsKey = "goco.telemetry.enabled"
    private static let preferenceDateKey = "goco.telemetry.preferenceDate"
    public static let debugUploadEnabledDefaultsKey = "goco.telemetry.debugUploadEnabled"
    public static let debugUploadEnvironmentKey = "GOCO_TELEMETRY_DEBUG_UPLOAD"
    public static let autoFlushThreshold = 20

    public static let privacyNoticeSummary =
        "仅匿名上报版本、设备、功能结果及完整来源 IP 地址用于稳定性排查，不采集歌曲、搜索或账户信息；关闭后立即停止并重置标识。"

    public nonisolated static var defaultIsDebugOrSimulator: Bool {
        #if DEBUG || targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    private static let baseBackoffSeconds: TimeInterval = 5
    private static let maxBackoffSeconds: TimeInterval = 3_600
    private static let minimumSessionDurationMs = 1_000

    @Published public private(set) var isEnabled: Bool
    @Published public private(set) var hasAcceptedDisclaimer: Bool
    #if DEBUG
    @Published public private(set) var isDebugUploadEnabled: Bool
    #endif

    public var onEnabledChange: (@MainActor (Bool) -> Void)?

    private let service: TelemetryService
    private let identityStore: TelemetryIdentityStore
    private let queueStore: TelemetryQueueStore
    private let userDefaults: UserDefaults
    private let environmentProvider: () -> TelemetryEnvironment
    private let isOfflineUITestProvider: () -> Bool
    private let isDebugOrSimulatorProvider: () -> Bool
    private let environmentVariablesProvider: () -> [String: String]
    private let nowProvider: () -> Date

    private var activeSessionID: String?
    private var sessionStartedAt: Date?
    private var sessionTracksStarted = 0
    private var sessionPlaybackErrors = 0
    private var didEmitColdLaunch = false

    private var epoch = 0
    private var queueTail: Task<Void, Never>?
    private var activeFlushTask: Task<Void, Never>?
    private var needsAnotherFlush = false
    private var retryAttempt = 0
    private(set) var nextAllowedUploadAt: Date?

    public init(
        service: TelemetryService = TelemetryService(),
        identityStore: TelemetryIdentityStore = .shared,
        queueStore: TelemetryQueueStore = .shared,
        userDefaults: UserDefaults = .standard,
        environmentProvider: @escaping () -> TelemetryEnvironment = { TelemetryEnvironment.collect() },
        isOfflineUITestProvider: @escaping () -> Bool = { GoCoPaths.isOfflineUITest },
        isDebugOrSimulatorProvider: @escaping () -> Bool = { TelemetryManager.defaultIsDebugOrSimulator },
        environmentVariablesProvider: @escaping () -> [String: String] = { ProcessInfo.processInfo.environment },
        nowProvider: @escaping () -> Date = Date.init
    ) {
        self.service = service
        self.identityStore = identityStore
        self.queueStore = queueStore
        self.userDefaults = userDefaults
        self.environmentProvider = environmentProvider
        self.isOfflineUITestProvider = isOfflineUITestProvider
        self.isDebugOrSimulatorProvider = isDebugOrSimulatorProvider
        self.environmentVariablesProvider = environmentVariablesProvider
        self.nowProvider = nowProvider
        self.hasAcceptedDisclaimer = TelemetryConsent.isCurrent(in: userDefaults)

        if userDefaults.object(forKey: Self.enabledDefaultsKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = userDefaults.bool(forKey: Self.enabledDefaultsKey)
        }
        #if DEBUG
        self.isDebugUploadEnabled = userDefaults.bool(forKey: Self.debugUploadEnabledDefaultsKey)
        #endif
        // A previous release may have queued events before the disclaimer.
        // Serialize cleanup with new events, including an immediate acceptance.
        if !hasAcceptedDisclaimer || !isEnabled { discardPendingTelemetry() }
    }

    public var isUploadPermitted: Bool {
        isRecordingPermitted
    }

    private var isRecordingPermitted: Bool {
        guard isEnabled, TelemetryConsent.isCurrent(in: userDefaults), !isOfflineUITestProvider() else { return false }
        if isDebugOrSimulatorProvider() {
            return isDebugUploadOverrideActive
        }
        return true
    }

    private var isDebugUploadOverrideActive: Bool {
        if environmentVariablesProvider()[Self.debugUploadEnvironmentKey] == "1" {
            return true
        }
        #if DEBUG
        return isDebugUploadEnabled
        #else
        return userDefaults.bool(forKey: Self.debugUploadEnabledDefaultsKey)
        #endif
    }

    public func acceptCurrentDisclaimer() {
        guard !TelemetryConsent.isCurrent(in: userDefaults) else { return }
        userDefaults.set(TelemetryConsent.currentVersion, forKey: TelemetryConsent.acceptedVersionKey)
        hasAcceptedDisclaimer = true
    }

    private var preferenceDate: Date? {
        userDefaults.object(forKey: Self.preferenceDateKey) as? Date
    }

    public var watchPreference: WatchTelemetryPreference {
        WatchTelemetryPreference(
            acceptedVersion: userDefaults.integer(forKey: TelemetryConsent.acceptedVersionKey),
            enabled: isEnabled, changedAt: preferenceDate
        )
    }

    public func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        userDefaults.set(nowProvider(), forKey: Self.preferenceDateKey)
        updateEnabled(enabled, notifySync: true)
    }

    /// Old configurations do not identify a privacy edit. Keep an opt-out,
    /// but never use an unversioned value to restore collection.
    public func applySyncedEnabled(_ enabled: Bool, changedAt: Date? = nil) {
        if let changedAt {
            if let local = preferenceDate {
                guard changedAt > local || (changedAt == local && !enabled && isEnabled) else { return }
            } else if enabled && !isEnabled {
                // An upgraded watch can have an explicit opt-out without a date.
                return
            }
            userDefaults.set(changedAt, forKey: Self.preferenceDateKey)
        } else {
            guard !enabled, preferenceDate == nil else { return }
        }
        guard isEnabled != enabled else { return }
        updateEnabled(enabled, notifySync: false)
    }

    public func applyPhonePreference(_ preference: WatchTelemetryPreference) {
        guard preference.acceptedVersion >= TelemetryConsent.currentVersion else { return }
        applySyncedEnabled(preference.enabled, changedAt: preference.changedAt)
        acceptCurrentDisclaimer()
    }

    #if DEBUG
    public func setDebugUploadEnabled(_ enabled: Bool) {
        isDebugUploadEnabled = enabled
        userDefaults.set(enabled, forKey: Self.debugUploadEnabledDefaultsKey)
    }
    #endif

    public func recordLaunch(
        watchPaired: Bool? = nil,
        watchAppInstalled: Bool? = nil,
        iCloudSyncEnabled: Bool,
        connectedPlatforms: [String],
        installedPluginCount: Int,
        officialPluginCount: Int,
        customPluginCount: Int
    ) {
        guard isRecordingPermitted, !didEmitColdLaunch else { return }
        didEmitColdLaunch = true
        ensureActiveSession()

        var properties: [String: TelemetryValue] = [
            "cold_start": .bool(true),
            "icloud_sync_enabled": .bool(iCloudSyncEnabled),
            "connected_platforms": .stringArray(connectedPlatforms),
            "installed_plugin_count": .int(max(0, installedPluginCount)),
            "official_plugin_count": .int(max(0, officialPluginCount)),
            "custom_plugin_count": .int(max(0, customPluginCount)),
        ]
        if let watchPaired {
            properties["watch_paired"] = .bool(watchPaired)
        }
        if let watchAppInstalled {
            properties["watch_app_installed"] = .bool(watchAppInstalled)
        }
        track(.appLaunch, properties: properties, forceFlushCheck: true)
    }

    public func recordForeground() {
        ensureActiveSession()
        guard isUploadPermitted else { return }
        Task { @MainActor [weak self] in
            await self?.flushNow()
        }
    }

    public func recordBackground() {
        guard let sessionID = activeSessionID, let startedAt = sessionStartedAt else {
            return
        }
        let durationMs = SafeNumericConversion.roundedNonNegativeInt(nowProvider().timeIntervalSince(startedAt) * 1_000)
        let tracks = sessionTracksStarted
        let errors = sessionPlaybackErrors
        activeSessionID = nil
        sessionStartedAt = nil
        sessionTracksStarted = 0
        sessionPlaybackErrors = 0

        if durationMs >= Self.minimumSessionDurationMs {
            enqueueEvent(
                TelemetryEvent(
                    sessionID: sessionID,
                    name: .sessionEnd,
                    occurredAt: nowProvider(),
                    properties: [
                        "duration_ms": .int(durationMs),
                        "duration_bucket": .string(TelemetryBuckets.duration(ms: durationMs)),
                        "tracks_started": .int(tracks),
                        "playback_errors": .int(errors),
                    ]
                ),
                forceFlushCheck: true
            )
        } else if isUploadPermitted {
            Task { @MainActor [weak self] in
                await self?.flushNow()
            }
        }
    }

    public func track(_ name: TelemetryEventName, properties: [String: TelemetryValue] = [:]) {
        track(name, properties: properties, forceFlushCheck: false)
    }

    public nonisolated static func track(
        _ name: TelemetryEventName,
        properties: [String: TelemetryValue] = [:]
    ) {
        guard TelemetryConsent.isCurrent(in: .standard) else { return }
        Task { @MainActor in
            TelemetryManager.shared.track(name, properties: properties)
        }
    }

    public func pendingEventCount() async -> Int {
        await queueTail?.value
        return await queueStore.count()
    }

    public func flushNow() async {
        await queueTail?.value
        if let activeFlushTask {
            needsAnotherFlush = true
            await activeFlushTask.value
            return
        }
        guard isUploadPermitted else { return }
        guard let secret = service.signingSecret, !secret.isEmpty else { return }
        if let nextAllowedUploadAt, nowProvider() < nextAllowedUploadAt {
            return
        }

        let currentEpoch = epoch
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performFlush(epoch: currentEpoch)
        }
        activeFlushTask = task
        await task.value
        activeFlushTask = nil
    }

    private func performFlush(epoch currentEpoch: Int) async {
        repeat {
            needsAnotherFlush = false
            await queueTail?.value
            guard epoch == currentEpoch, isUploadPermitted else { return }
            guard let secret = service.signingSecret, !secret.isEmpty else { return }
            if let nextAllowedUploadAt, nowProvider() < nextAllowedUploadAt {
                return
            }

            while epoch == currentEpoch && isUploadPermitted {
                let batch = await queueStore.peek(limit: TelemetryService.maxBatchSize)
                guard !batch.isEmpty, epoch == currentEpoch, isUploadPermitted else { break }

                let installID: String
                do {
                    installID = try await identityStore.installID()
                } catch {
                    return
                }
                guard epoch == currentEpoch && isUploadPermitted else { return }

                let payload = TelemetryBatchPayload(
                    installID: installID,
                    environment: environmentProvider(),
                    events: batch
                )
                let outcome = await service.upload(payload: payload)
                guard epoch == currentEpoch else { return }

                switch outcome {
                case .accepted, .dropped:
                    let acceptedIDs = Set(batch.map(\.eventID))
                    await queueStore.remove(eventIDs: acceptedIDs)
                    retryAttempt = 0
                    nextAllowedUploadAt = nil
                    if batch.count < TelemetryService.maxBatchSize {
                        break
                    }
                case .retryable(_, let retryAfterSeconds):
                    retryAttempt += 1
                    let exponential = min(
                        Self.baseBackoffSeconds * pow(2.0, Double(max(0, retryAttempt - 1))),
                        Self.maxBackoffSeconds
                    )
                    let delay: TimeInterval
                    if let retryAfterSeconds {
                        delay = min(max(retryAfterSeconds, 0), Self.maxBackoffSeconds)
                    } else {
                        delay = exponential
                    }
                    nextAllowedUploadAt = nowProvider().addingTimeInterval(delay)
                    needsAnotherFlush = false
                    return
                case .skipped:
                    needsAnotherFlush = false
                    return
                }
            }
        } while needsAnotherFlush && epoch == currentEpoch && isUploadPermitted
    }

    func waitForPendingWork() async {
        await queueTail?.value
    }

    private func updateEnabled(_ enabled: Bool, notifySync: Bool) {
        let changed = isEnabled != enabled
        isEnabled = enabled
        userDefaults.set(enabled, forKey: Self.enabledDefaultsKey)

        if !enabled { discardPendingTelemetry() }

        if changed && notifySync {
            onEnabledChange?(enabled)
        }
    }

    private func discardPendingTelemetry() {
        epoch += 1
        activeFlushTask?.cancel()
        needsAnotherFlush = false
        activeSessionID = nil
        sessionStartedAt = nil
        sessionTracksStarted = 0
        sessionPlaybackErrors = 0
        retryAttempt = 0
        nextAllowedUploadAt = nil
        let previous = queueTail
        queueTail = Task { [queueStore, identityStore] in
            await previous?.value
            await queueStore.clear()
            try? await identityStore.reset()
        }
    }

    private func ensureActiveSession() {
        guard isRecordingPermitted, activeSessionID == nil else { return }
        activeSessionID = UUID().uuidString.lowercased()
        sessionStartedAt = nowProvider()
        sessionTracksStarted = 0
        sessionPlaybackErrors = 0
    }

    private func track(
        _ name: TelemetryEventName,
        properties: [String: TelemetryValue],
        forceFlushCheck: Bool
    ) {
        guard isRecordingPermitted else { return }
        if activeSessionID == nil {
            ensureActiveSession()
        }
        if name == .playbackStart {
            sessionTracksStarted += 1
        } else if name == .playbackError {
            sessionPlaybackErrors += 1
        }
        let event = TelemetryEvent(
            sessionID: activeSessionID,
            name: name,
            occurredAt: nowProvider(),
            properties: properties
        )
        enqueueEvent(event, forceFlushCheck: forceFlushCheck)
    }

    private func enqueueEvent(_ event: TelemetryEvent, forceFlushCheck: Bool) {
        guard isRecordingPermitted else { return }
        let capturedEpoch = epoch
        let queueStore = self.queueStore
        let previous = queueTail
        queueTail = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.epoch == capturedEpoch, self.isRecordingPermitted else { return }
            await queueStore.append(event)
            let queued = await queueStore.count()
            if self.epoch == capturedEpoch && (forceFlushCheck || queued >= Self.autoFlushThreshold) {
                Task { @MainActor [weak self] in
                    await self?.flushNow()
                }
            }
        }
    }
}
