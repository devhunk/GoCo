import Combine
import Foundation

@MainActor
public final class TelemetryManager: ObservableObject {
    public static let shared = TelemetryManager()
    public static let enabledDefaultsKey = "goco.telemetry.enabled"
    public static let debugUploadEnabledDefaultsKey = "goco.telemetry.debugUploadEnabled"
    public static let debugUploadEnvironmentKey = "GOCO_TELEMETRY_DEBUG_UPLOAD"
    public static let autoFlushThreshold = 20

    public static let privacyNoticeSummary =
        "为改善播放稳定性与功能体验，GoCo 会默认发送匿名使用统计（包含随机安装标识、应用与系统版本、设备型号、功能事件结果，以及用于故障排查、防滥用与地区稳定性分析的完整来源 IP 地址及对应粗略地区/城市/运营商信息）。绝不采集歌名、歌手、搜索词、歌单名、账号信息或私有插件地址。关闭后将立即停止采集、清空本地队列并重置匿名标识。"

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

        if userDefaults.object(forKey: Self.enabledDefaultsKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = userDefaults.bool(forKey: Self.enabledDefaultsKey)
        }
        #if DEBUG
        self.isDebugUploadEnabled = userDefaults.bool(forKey: Self.debugUploadEnabledDefaultsKey)
        #endif
    }

    public var isUploadPermitted: Bool {
        guard !isOfflineUITestProvider(), isEnabled else { return false }
        if isDebugOrSimulatorProvider() {
            return isDebugUploadOverrideActive
        }
        return true
    }

    private var isRecordingPermitted: Bool {
        guard !isOfflineUITestProvider(), isEnabled else { return false }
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

    public func setEnabled(_ enabled: Bool) {
        updateEnabled(enabled, notifySync: true)
    }

    public func applySyncedEnabled(_ enabled: Bool) {
        updateEnabled(enabled, notifySync: false)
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
        guard !didEmitColdLaunch else { return }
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
        let durationMs = max(0, Int((nowProvider().timeIntervalSince(startedAt) * 1_000).rounded()))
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
                guard !batch.isEmpty else { break }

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

        if !enabled {
            epoch += 1
            needsAnotherFlush = false
            activeSessionID = nil
            sessionStartedAt = nil
            sessionTracksStarted = 0
            sessionPlaybackErrors = 0
            retryAttempt = 0
            nextAllowedUploadAt = nil
            let queueStore = self.queueStore
            let identityStore = self.identityStore
            let previous = queueTail
            queueTail = Task {
                await previous?.value
                await queueStore.clear()
                try? await identityStore.reset()
            }
        }

        if changed && notifySync {
            onEnabledChange?(enabled)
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
