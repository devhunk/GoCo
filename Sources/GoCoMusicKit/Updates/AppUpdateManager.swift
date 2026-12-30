import Combine
import Foundation

@MainActor
public final class AppUpdateManager: ObservableObject {
    public static let shared = AppUpdateManager()
    public static let skippedVersionDefaultsKey = "goco.updates.skippedVersion"

    @Published public private(set) var availableUpdate: AppReleaseInfo?
    @Published public private(set) var pendingLaunchUpdate: AppReleaseInfo?
    @Published public private(set) var isChecking = false
    @Published public private(set) var lastCheckedAt: Date?
    @Published public private(set) var lastError: String?
    @Published public private(set) var skippedVersion: String?
    @Published public private(set) var isLaunchPromptDeferred = false

    private let service: AppUpdateService
    private let currentVersionProvider: () -> String
    private let distributionChannelProvider: () -> String
    private let userDefaults: UserDefaults
    private let isOfflineUITestProvider: () -> Bool
    private let nowProvider: () -> Date

    private var didRunLaunchCheck = false
    private var deferCount = 0
    private var inFlightFetch: Task<Result<AppReleaseInfo?, Error>, Never>?

    public init(
        service: AppUpdateService = AppUpdateService(),
        currentVersionProvider: @escaping () -> String = { AppAboutInfo().version },
        distributionChannelProvider: @escaping () -> String = {
            FeedbackEnvironmentCollector.distributionChannel()
        },
        userDefaults: UserDefaults = .standard,
        isOfflineUITestProvider: @escaping () -> Bool = { GoCoPaths.isOfflineUITest },
        nowProvider: @escaping () -> Date = Date.init
    ) {
        self.service = service
        self.currentVersionProvider = currentVersionProvider
        self.distributionChannelProvider = distributionChannelProvider
        self.userDefaults = userDefaults
        self.isOfflineUITestProvider = isOfflineUITestProvider
        self.nowProvider = nowProvider
        let saved = userDefaults.string(forKey: Self.skippedVersionDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.skippedVersion = (saved?.isEmpty == false) ? saved : nil
    }

    public var currentVersion: String { currentVersionProvider() }

    public var distributionChannel: String { distributionChannelProvider() }

    public var activeLaunchPrompt: AppReleaseInfo? {
        isLaunchPromptDeferred ? nil : pendingLaunchUpdate
    }

    public func beginDeferringLaunchPrompt() {
        deferCount += 1
        if !isLaunchPromptDeferred {
            isLaunchPromptDeferred = true
        }
    }

    public func endDeferringLaunchPrompt() {
        if deferCount > 0 {
            deferCount -= 1
        }
        let shouldDefer = deferCount > 0
        if isLaunchPromptDeferred != shouldDefer {
            isLaunchPromptDeferred = shouldDefer
        }
    }

    public func checkOnLaunch() async {
        guard !isOfflineUITestProvider(), !didRunLaunchCheck else { return }
        didRunLaunchCheck = true

        let result = await runCoalescedFetch()
        switch result {
        case .success(let release):
            applyRelease(release, allowLaunchPrompt: true)
        case .failure(let error):
            lastError = (error as? LocalizedError)?.errorDescription
                ?? AppUpdateError.unavailable.errorDescription
        }
    }

    public func checkManually() async -> AppUpdateCheckOutcome {
        let result = await runCoalescedFetch()
        let localVersion = currentVersionProvider()
        let channel = TelemetrySanitizer.normalizedUpdateChannel(distributionChannelProvider())
        switch result {
        case .success(let release):
            applyRelease(release, allowLaunchPrompt: false)
            if let release, AppSemanticVersion.isRemoteNewer(release.version, than: localVersion) {
                pendingLaunchUpdate = nil
                TelemetryManager.shared.track(.updatePrompt, properties: [
                    "action": .string("manual_check"),
                    "target_version": .string(release.version),
                    "update_channel": .string(channel),
                    "outcome": .string("update_available"),
                ])
                return .updateAvailable(release)
            }
            var properties: [String: TelemetryValue] = [
                "action": .string("manual_check"),
                "update_channel": .string(channel),
                "outcome": .string("up_to_date"),
            ]
            if let latestVersion = release?.version, !latestVersion.isEmpty {
                properties["target_version"] = .string(latestVersion)
            }
            TelemetryManager.shared.track(.updatePrompt, properties: properties)
            return .upToDate(currentVersion: localVersion, latestVersion: release?.version)
        case .failure(let error):
            let message = (error as? LocalizedError)?.errorDescription
                ?? AppUpdateError.unavailable.errorDescription
                ?? String(localized: "更新服务暂时不可用，请稍后重试")
            lastError = message
            TelemetryManager.shared.track(.updatePrompt, properties: [
                "action": .string("manual_check"),
                "update_channel": .string(channel),
                "outcome": .string("failed"),
            ])
            return .failed(message)
        }
    }

    public func postponeLaunchUpdate() {
        pendingLaunchUpdate = nil
    }

    public func skipVersion(_ version: String) {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            pendingLaunchUpdate = nil
            return
        }
        userDefaults.set(trimmed, forKey: Self.skippedVersionDefaultsKey)
        skippedVersion = trimmed
        pendingLaunchUpdate = nil
        TelemetryManager.shared.track(.updatePrompt, properties: [
            "action": .string("skipped"),
            "target_version": .string(trimmed),
            "update_channel": .string(TelemetrySanitizer.normalizedUpdateChannel(distributionChannelProvider())),
            "outcome": .string("skipped"),
        ])
    }

    public func clearSkippedVersion() {
        userDefaults.removeObject(forKey: Self.skippedVersionDefaultsKey)
        skippedVersion = nil
    }

    private func runCoalescedFetch() async -> Result<AppReleaseInfo?, Error> {
        if let inFlightFetch {
            return await inFlightFetch.value
        }
        isChecking = true
        let service = self.service
        let task = Task<Result<AppReleaseInfo?, Error>, Never> {
            do {
                let release = try await service.fetchLatestRelease()
                return .success(release)
            } catch {
                return .failure(error)
            }
        }
        inFlightFetch = task
        let result = await task.value
        inFlightFetch = nil
        isChecking = false
        lastCheckedAt = nowProvider()
        return result
    }

    private func applyRelease(_ release: AppReleaseInfo?, allowLaunchPrompt: Bool) {
        lastError = nil
        let localVersion = currentVersionProvider()

        if let skipped = skippedVersion,
           !AppSemanticVersion.isRemoteNewer(skipped, than: localVersion) {
            clearSkippedVersion()
        }

        guard let release,
              AppSemanticVersion.isRemoteNewer(release.version, than: localVersion) else {
            availableUpdate = nil
            pendingLaunchUpdate = nil
            return
        }

        availableUpdate = release
        if allowLaunchPrompt, skippedVersion != release.version {
            pendingLaunchUpdate = release
        }
    }
}
