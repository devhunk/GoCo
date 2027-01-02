import CloudKit
import Combine
import CryptoKit
import Foundation
import Security

/// Synchronizes multi-platform account credentials, cross-device playback checkpoints,
/// and Apple Watch offline pin lists / sync configs across iOS, macOS, and watchOS.
///
/// Storage hierarchy:
/// - **Account credentials** (`WatchAccountCloudPayload`): Synchronizable iCloud Keychain
///   (`kSecAttrSynchronizable = true`) + Private CloudKit database (`AccountCredential` record).
///   Never written to `NSUbiquitousKeyValueStore` or `UserDefaults`.
/// - **Playback checkpoint / Pin list / Sync config**: Private CloudKit database with
///   `NSUbiquitousKeyValueStore` fallback for low-latency delivery when CloudKit is unreachable.
///
/// Fails gracefully on unsigned builds, unit-test hosts, simulators without iCloud sign-in,
/// or offline devices.
@MainActor
public final class CloudSyncEngine: ObservableObject {
    public static let shared = CloudSyncEngine()

    public enum RecordType {
        public static let accountCredential = "AccountCredential"
        public static let playbackCheckpoint = "PlaybackCheckpoint"
        public static let watchPinList = "WatchPinList"
        public static let watchOfflineSyncConfig = "WatchOfflineSyncConfig"
        public static let pluginCatalog = "GoCoPluginCatalog"
        public static let pluginPackage = "GoCoPluginPackage"
    }

    private enum RecordName {
        static let accountCredential = "goco.accounts.v1"
        static let playbackCheckpoint = "comusic.playback.checkpoint.v1"
        static let watchPinList = "comusic.watch.pinlist.v1"
        static let watchOfflineSyncConfig = "comusic.watch.syncconfig.v1"
        static let pluginCatalog = "goco.plugins.catalog.v1"
        static let pluginPackagePrefix = "goco.plugins.package.v1."
    }

    private enum KVSKey {
        static let playbackCheckpoint = "comusic.cloud.playbackCheckpoint.v1"
        static let watchPinList = "comusic.cloud.watchPinList.v1"
        static let watchOfflineSyncConfig = "comusic.cloud.watchOfflineSyncConfig.v1"
    }

    private enum KeychainAccount {
        static let accountBundle = "cloud.watch.accountBundle.v1"
    }

    public enum CloudSyncError: LocalizedError, Equatable {
        case unavailable
        case schemaUnavailable(String)
        case encodingFailed
        case storageFailed(OSStatus)
        case cloudKitFailed(String)

        public var errorDescription: String? {
            switch self {
            case .unavailable:
                return "iCloud 同步当前不可用，请检查 iCloud 登录状态。"
            case .schemaUnavailable(let recordType):
                return "iCloud 云端数据结构（\(recordType)）尚未部署至生产环境。"
            case .encodingFailed:
                return "无法编码云端同步数据。"
            case .storageFailed(let status):
                return "无法写入 iCloud 钥匙串（\(status)）。"
            case .cloudKitFailed(let message):
                return "无法完成 iCloud 同步：\(message)"
            }
        }
    }

    @Published public private(set) var isCloudAvailable = false
    @Published public private(set) var isSyncing = false
    @Published public private(set) var lastSyncDate: Date?
    @Published public private(set) var lastErrorMessage: String?

    public let containerIdentifier: String
    /// Product switch (Info.plist `GoCoCloudSyncEnabled`, expanded from
    /// Config/AppIdentity.xcconfig). GoCo ships with it off: no KVS observer,
    /// no CloudKit container, and every entry point below is a no-op, so the
    /// process neither reads nor writes another product's cloud account data.
    public let isEnabled: Bool
    private let sponsorGate: @MainActor () -> Bool
    private var canSyncWithSponsorGate: Bool { isEnabled && sponsorGate() }
    private let cloudKitEnabled: Bool
    private let keychainStore: SynchronizableKeychainStore
    private let kvs: NSUbiquitousKeyValueStore?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var container: CKContainer?
    private var kvsObserver: NSObjectProtocol?
    private var accountChangedObserver: NSObjectProtocol?
    private var activeSyncOperations = 0
    private var cachedAvailability: (available: Bool, checkedAt: Date)?
    private var subscriptionVerified = false
    private var schemaUnavailableRecordTypes: Set<String>
    private var loggedSchemaUnavailableTypes: Set<String> = []
    private static let schemaUnavailableDefaultsPrefix = "goco.cloudkit.schemaUnavailable.v1."
    private static var schemaUnavailableKey: String {
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
        return schemaUnavailableDefaultsPrefix + build
    }
    private static let availabilityCacheTTL: TimeInterval = 60

    /// Fired when an external iCloud KVS or CloudKit push notification updates synced data.
    public var onRemoteChange: (@MainActor () -> Void)?

    public init(
        containerIdentifier: String = GoCoAppGroup.cloudContainerIdentifier,
        cloudKitEnabled: Bool? = nil,
        useKVS: Bool = true,
        keychainService: String = GoCoIdentity.keychainService("icloud-sync"),
        isEnabled: Bool = GoCoIdentity.cloudSyncEnabled,
        sponsorGate: (@MainActor () -> Bool)? = nil
    ) {
        self.containerIdentifier = containerIdentifier
        self.isEnabled = isEnabled
        self.sponsorGate = sponsorGate ?? { SponsorEntitlementManager.shared.canUseICloudSync }
        self.cloudKitEnabled = isEnabled && (cloudKitEnabled ?? Self.canUseCloudKitInCurrentProcess())
        self.keychainStore = SynchronizableKeychainStore(service: keychainService)
        self.kvs = (useKVS && self.isEnabled && Self.canUseKVSInCurrentProcess()) ? NSUbiquitousKeyValueStore.default : nil

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
        self.schemaUnavailableRecordTypes = Set(
            UserDefaults.standard.stringArray(forKey: Self.schemaUnavailableKey) ?? []
        )

        if let kvs {
            kvs.synchronize()
            kvsObserver = NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: kvs,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.canSyncWithSponsorGate else { return }
                    self.onRemoteChange?()
                }
            }
        }
        if self.cloudKitEnabled {
            accountChangedObserver = NotificationCenter.default.addObserver(
                forName: .CKAccountChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.cachedAvailability = nil
                    self?.subscriptionVerified = false
                }
            }
        }
    }

    deinit {
        if let kvsObserver {
            NotificationCenter.default.removeObserver(kvsObserver)
        }
        if let accountChangedObserver {
            NotificationCenter.default.removeObserver(accountChangedObserver)
        }
    }

    private func beginSyncOperation() {
        activeSyncOperations += 1
        isSyncing = true
    }

    private func endSyncOperation() {
        activeSyncOperations = max(0, activeSyncOperations - 1)
        isSyncing = activeSyncOperations > 0
    }

    /// Detects permanent CloudKit Production schema rejections (`CKError 12` /
    /// `CKInternalErrorDomain 2006` or undeployed record type/field messages).
    public static func isPermanentSchemaRejection(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == CKErrorDomain && nsError.code == CKError.serverRejectedRequest.rawValue {
            if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
               underlying.domain == "CKInternalErrorDomain" && underlying.code == 2006 {
                return true
            }
            let text = [
                nsError.localizedDescription,
                (nsError.userInfo[NSUnderlyingErrorKey] as? NSError)?.localizedDescription ?? "",
            ].joined(separator: " ")
            if text.contains("Cannot create new type")
                || text.contains("Cannot create or modify field")
                || text.contains("Production schema") {
                return true
            }
        }
        return false
    }

    private func markSchemaUnavailable(_ type: String, reason: String) {
        let inserted = schemaUnavailableRecordTypes.insert(type).inserted
        if inserted {
            UserDefaults.standard.set(Array(schemaUnavailableRecordTypes).sorted(), forKey: Self.schemaUnavailableKey)
        }
        if loggedSchemaUnavailableTypes.insert(type).inserted {
            GoCoRunLog.warning(.sync, "iCloud 云端记录类型未部署至生产环境，本版本暂停写入 type=\(type) reason=\(reason)")
        }
    }

    // MARK: - Availability & Subscriptions

    @discardableResult
    public func checkAvailability() async -> Bool {
        guard canSyncWithSponsorGate else {
            isCloudAvailable = false
            return false
        }
        if let cachedAvailability,
           Date().timeIntervalSince(cachedAvailability.checkedAt) < Self.availabilityCacheTTL {
            isCloudAvailable = cachedAvailability.available
            return cachedAvailability.available
        }
        guard let container = resolvedContainer() else {
            isCloudAvailable = false
            return false
        }
        do {
            let status = try await container.accountStatus()
            let available = status == .available
            isCloudAvailable = available
            cachedAvailability = (available, Date())
            GoCoRunLog.debug(.sync, "检查 iCloud 可用性 status=\(status.rawValue) available=\(available)")
            if available && !subscriptionVerified {
                await ensurePrivateDatabaseSubscription(container: container)
                subscriptionVerified = true
            }
            return available
        } catch {
            isCloudAvailable = false
            if !(error is CancellationError) {
                GoCoRunLog.warning(.sync, "检查 iCloud 可用性失败 reason=\(GoCoRunLog.describe(error))")
            }
            return false
        }
    }

    public func handleRemoteNotification(_ userInfo: [AnyHashable: Any]) async -> Bool {
        guard canSyncWithSponsorGate, cloudKitEnabled,
              let notification = CKNotification(fromRemoteNotificationDictionary: userInfo),
              notification.notificationType == .database else {
            return false
        }
        onRemoteChange?()
        return true
    }

    // MARK: - Account Credentials (Synchronizable Keychain + Private CloudKit)

    public func pushAccounts(_ payload: WatchAccountCloudPayload) async throws {
        guard canSyncWithSponsorGate else { throw CloudSyncError.unavailable }
        beginSyncOperation()
        defer { endSyncOperation() }

        guard let data = try? encoder.encode(payload) else {
            throw CloudSyncError.encodingFailed
        }

        var keychainSaved = false
        var cloudSaved = false
        var firstError: Error?

        // 1. Write to synchronizable iCloud Keychain (primary secure channel).
        switch keychainStore.write(data, account: KeychainAccount.accountBundle) {
        case .success:
            keychainSaved = true
        case .failure(let error):
            firstError = error
        }

        // 2. Mirror to private CloudKit database when available and schema exists.
        if !schemaUnavailableRecordTypes.contains(RecordType.accountCredential),
           await checkAvailability() {
            do {
                try await savePrivateRecord(
                    type: RecordType.accountCredential,
                    name: RecordName.accountCredential,
                    payload: data,
                    updatedAt: payload.updatedAt
                )
                cloudSaved = true
            } catch CloudSyncError.schemaUnavailable {
                // Keep iCloud Keychain authoritative without warning spam.
                if !keychainSaved, firstError == nil {
                    firstError = CloudSyncError.schemaUnavailable(RecordType.accountCredential)
                }
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        if keychainSaved || cloudSaved {
            lastSyncDate = Date()
            lastErrorMessage = nil
            GoCoRunLog.debug(.sync, "上传账户同步成功 keychain=\(keychainSaved) cloud=\(cloudSaved) bytes=\(data.count)")
            TelemetryManager.shared.track(.syncResult, properties: [
                "sync_type": .string("icloud_accounts"),
                "direction": .string("push"),
                "outcome": .string("success"),
                "item_count_bucket": .string(TelemetryBuckets.count(payload.accounts.count)),
            ])
        } else {
            let resolved = firstError ?? CloudSyncError.unavailable
            lastErrorMessage = resolved.localizedDescription
            GoCoRunLog.warning(.sync, "上传账户同步失败 reason=\(GoCoRunLog.describe(resolved))")
            TelemetryManager.shared.track(.syncResult, properties: [
                "sync_type": .string("icloud_accounts"),
                "direction": .string("push"),
                "outcome": .string("failed"),
                "error_category": .string(TelemetryErrorClassifier.classifyNetwork(resolved)),
                "item_count_bucket": .string(TelemetryBuckets.count(payload.accounts.count)),
            ])
            throw resolved
        }
    }

    public func pullAccounts(sanitizeForWatch: Bool = false) async throws -> WatchAccountCloudPayload? {
        guard canSyncWithSponsorGate else { return nil }
        beginSyncOperation()
        defer { endSyncOperation() }

        var candidates: [WatchAccountCloudPayload] = []

        if let keychainData = keychainStore.read(account: KeychainAccount.accountBundle),
           let decoded = try? decoder.decode(WatchAccountCloudPayload.self, from: keychainData) {
            candidates.append(decoded)
        }

        var cloudFetchError: Error?
        if await checkAvailability() {
            do {
                if let cloudData = try await fetchPrivateRecordPayload(
                    type: RecordType.accountCredential,
                    name: RecordName.accountCredential
                ),
                let decoded = try? decoder.decode(WatchAccountCloudPayload.self, from: cloudData) {
                    candidates.append(decoded)
                }
            } catch {
                cloudFetchError = error
            }
        }

        guard let newest = candidates.max(by: { $0.updatedAt < $1.updatedAt }) else {
            GoCoRunLog.debug(.sync, "获取账户同步为空")
            if let cloudFetchError {
                TelemetryManager.shared.track(.syncResult, properties: [
                    "sync_type": .string("icloud_accounts"),
                    "direction": .string("pull"),
                    "outcome": .string("failed"),
                    "error_category": .string(TelemetryErrorClassifier.classifyNetwork(cloudFetchError)),
                ])
            } else {
                TelemetryManager.shared.track(.syncResult, properties: [
                    "sync_type": .string("icloud_accounts"),
                    "direction": .string("pull"),
                    "outcome": .string("success"),
                    "item_count_bucket": .string("0"),
                ])
            }
            return nil
        }
        GoCoRunLog.debug(.sync, "获取账户同步成功 candidates=\(candidates.count)")

        lastSyncDate = Date()
        lastErrorMessage = nil
        TelemetryManager.shared.track(.syncResult, properties: [
            "sync_type": .string("icloud_accounts"),
            "direction": .string("pull"),
            "outcome": .string("success"),
            "item_count_bucket": .string(TelemetryBuckets.count(newest.accounts.count)),
        ])
        #if os(watchOS)
        return newest.sanitizedForWatch()
        #else
        return sanitizeForWatch ? newest.sanitizedForWatch() : newest
        #endif
    }

    public func clearSyncedAccounts() async {
        guard canSyncWithSponsorGate else { return }
        keychainStore.delete(account: KeychainAccount.accountBundle)
        if await checkAvailability() {
            await deletePrivateRecord(name: RecordName.accountCredential)
        }
    }

    // MARK: - Playback Checkpoint

    public func pushPlaybackCheckpoint(_ checkpoint: WatchPlaybackCheckpoint) async throws {
        guard canSyncWithSponsorGate else { return }
        guard let data = try? encoder.encode(checkpoint) else {
            throw CloudSyncError.encodingFailed
        }
        if data.count <= 60_000 {
            kvs?.set(data, forKey: KVSKey.playbackCheckpoint)
            kvs?.synchronize()
        }
        if await checkAvailability() {
            try await savePrivateRecord(
                type: RecordType.playbackCheckpoint,
                name: RecordName.playbackCheckpoint,
                payload: data,
                updatedAt: checkpoint.updatedAt
            )
            lastSyncDate = Date()
            lastErrorMessage = nil
        }
    }

    public func clearPlaybackCheckpoint() async {
        guard canSyncWithSponsorGate else { return }
        kvs?.removeObject(forKey: KVSKey.playbackCheckpoint)
        kvs?.synchronize()
        if await checkAvailability() {
            await deletePrivateRecord(name: RecordName.playbackCheckpoint)
        }
    }

    public func pullPlaybackCheckpoint() async throws -> WatchPlaybackCheckpoint? {
        guard canSyncWithSponsorGate else { return nil }
        var candidates: [WatchPlaybackCheckpoint] = []

        if let data = kvs?.data(forKey: KVSKey.playbackCheckpoint),
           let decoded = try? decoder.decode(WatchPlaybackCheckpoint.self, from: data) {
            candidates.append(decoded)
        }

        if await checkAvailability(),
           let data = try? await fetchPrivateRecordPayload(
               type: RecordType.playbackCheckpoint,
               name: RecordName.playbackCheckpoint
           ),
           let decoded = try? decoder.decode(WatchPlaybackCheckpoint.self, from: data) {
            candidates.append(decoded)
        }

        return candidates.max(by: { $0.updatedAt < $1.updatedAt })
    }

    // MARK: - Watch Pin List

    public func pushPinList(_ pinList: WatchPinList) async throws {
        guard canSyncWithSponsorGate else { return }
        guard let data = try? encoder.encode(pinList) else {
            throw CloudSyncError.encodingFailed
        }
        if data.count <= 60_000 {
            kvs?.set(data, forKey: KVSKey.watchPinList)
            kvs?.synchronize()
        }
        if await checkAvailability() {
            try await savePrivateRecord(
                type: RecordType.watchPinList,
                name: RecordName.watchPinList,
                payload: data,
                updatedAt: pinList.updatedAt
            )
            lastSyncDate = Date()
            lastErrorMessage = nil
        }
    }

    public func pullPinList() async throws -> WatchPinList? {
        guard canSyncWithSponsorGate else { return nil }
        var candidates: [WatchPinList] = []

        if let data = kvs?.data(forKey: KVSKey.watchPinList),
           let decoded = try? decoder.decode(WatchPinList.self, from: data) {
            candidates.append(decoded)
        }

        if await checkAvailability(),
           let data = try? await fetchPrivateRecordPayload(
               type: RecordType.watchPinList,
               name: RecordName.watchPinList
           ),
           let decoded = try? decoder.decode(WatchPinList.self, from: data) {
            candidates.append(decoded)
        }

        return candidates.max(by: { $0.updatedAt < $1.updatedAt })
    }

    // MARK: - Watch Offline Sync Config

    public func pushOfflineSyncConfig(_ config: WatchOfflineSyncConfig) async throws {
        guard canSyncWithSponsorGate else { return }
        guard let data = try? encoder.encode(config) else {
            TelemetryManager.shared.track(.syncResult, properties: [
                "sync_type": .string("icloud_config"),
                "direction": .string("push"),
                "outcome": .string("failed"),
                "error_category": .string("other"),
            ])
            throw CloudSyncError.encodingFailed
        }
        var kvsSaved = false
        if data.count <= 60_000, let kvs {
            kvs.set(data, forKey: KVSKey.watchOfflineSyncConfig)
            kvs.synchronize()
            kvsSaved = true
        }
        if await checkAvailability() {
            do {
                try await savePrivateRecord(
                    type: RecordType.watchOfflineSyncConfig,
                    name: RecordName.watchOfflineSyncConfig,
                    payload: data,
                    updatedAt: config.updatedAt
                )
                lastSyncDate = Date()
                lastErrorMessage = nil
                TelemetryManager.shared.track(.syncResult, properties: [
                    "sync_type": .string("icloud_config"),
                    "direction": .string("push"),
                    "outcome": .string("success"),
                    "item_count_bucket": .string("1-5"),
                ])
            } catch {
                TelemetryManager.shared.track(.syncResult, properties: [
                    "sync_type": .string("icloud_config"),
                    "direction": .string("push"),
                    "outcome": .string("failed"),
                    "error_category": .string(TelemetryErrorClassifier.classifyNetwork(error)),
                ])
                throw error
            }
        } else if kvsSaved {
            TelemetryManager.shared.track(.syncResult, properties: [
                "sync_type": .string("icloud_config"),
                "direction": .string("push"),
                "outcome": .string("success"),
                "item_count_bucket": .string("1-5"),
            ])
        } else {
            TelemetryManager.shared.track(.syncResult, properties: [
                "sync_type": .string("icloud_config"),
                "direction": .string("push"),
                "outcome": .string("failed"),
                "error_category": .string("unavailable"),
            ])
        }
    }

    public func pullOfflineSyncConfig() async throws -> WatchOfflineSyncConfig? {
        guard canSyncWithSponsorGate else { return nil }
        var candidates: [WatchOfflineSyncConfig] = []

        if let data = kvs?.data(forKey: KVSKey.watchOfflineSyncConfig),
           let decoded = try? decoder.decode(WatchOfflineSyncConfig.self, from: data) {
            candidates.append(decoded)
        }

        var cloudFetchError: Error?
        if await checkAvailability() {
            do {
                if let data = try await fetchPrivateRecordPayload(
                    type: RecordType.watchOfflineSyncConfig,
                    name: RecordName.watchOfflineSyncConfig
                ),
                let decoded = try? decoder.decode(WatchOfflineSyncConfig.self, from: data) {
                    candidates.append(decoded)
                }
            } catch {
                cloudFetchError = error
            }
        }

        guard let newest = candidates.max(by: { $0.updatedAt < $1.updatedAt }) else {
            if let cloudFetchError {
                TelemetryManager.shared.track(.syncResult, properties: [
                    "sync_type": .string("icloud_config"),
                    "direction": .string("pull"),
                    "outcome": .string("failed"),
                    "error_category": .string(TelemetryErrorClassifier.classifyNetwork(cloudFetchError)),
                ])
            } else {
                TelemetryManager.shared.track(.syncResult, properties: [
                    "sync_type": .string("icloud_config"),
                    "direction": .string("pull"),
                    "outcome": .string("success"),
                    "item_count_bucket": .string("0"),
                ])
            }
            return nil
        }
        TelemetryManager.shared.track(.syncResult, properties: [
            "sync_type": .string("icloud_config"),
            "direction": .string("pull"),
            "outcome": .string("success"),
            "item_count_bucket": .string("1-5"),
        ])
        return newest
    }

    // MARK: - Private CloudKit Helpers

    nonisolated static var defaultAllowsMissingProfileWithoutReceipt: Bool {
        #if targetEnvironment(simulator) || os(macOS)
        return true
        #else
        return false
        #endif
    }

    nonisolated private static func canUseCloudKitInCurrentProcess(bundle: Bundle = .main) -> Bool {
        canUseCloudKit(
            environment: ProcessInfo.processInfo.environment,
            configuredContainerID: bundle.object(forInfoDictionaryKey: "GoCoCloudContainerIdentifier") as? String,
            provisioningProfileData: embeddedProvisioningProfileData(in: bundle),
            receiptURL: bundle.appStoreReceiptURL
        )
    }

    nonisolated private static func canUseKVSInCurrentProcess(bundle: Bundle = .main) -> Bool {
        canUseKVS(
            environment: ProcessInfo.processInfo.environment,
            provisioningProfileData: embeddedProvisioningProfileData(in: bundle),
            receiptURL: bundle.appStoreReceiptURL
        )
    }

    nonisolated static func canUseCloudKit(
        environment: [String: String],
        configuredContainerID: String?,
        provisioningProfileData: Data?,
        receiptURL: URL?,
        receiptFileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        allowsMissingProfileWithoutReceipt: Bool = CloudSyncEngine.defaultAllowsMissingProfileWithoutReceipt
    ) -> Bool {
        // Unsigned test hosts (e.g. `swift test`) throw an uncatchable NSException if
        // CKContainer(identifier:) is invoked without an iCloud container entitlement.
        if isTestHostProcess(environment: environment) {
            return false
        }
        guard let containerID = configuredContainerID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !containerID.isEmpty else {
            return false
        }
        // CKContainer(identifier:) raises an uncatchable NSException without matching
        // CloudKit entitlements, so validate embedded profiles when present.
        if let provisioningProfileData {
            let entitlements = entitlements(fromProvisioningProfile: provisioningProfileData)
            return cloudKitContainerGranted(in: entitlements, containerID: containerID)
        }
        if allowsMissingProfileWithoutReceipt {
            return true
        }
        // Apple strips embedded.mobileprovision from App Store and TestFlight binaries,
        // while unsigned/sideloaded IPAs lack both the profile and a store receipt.
        return hasAppStoreOrTestFlightReceipt(receiptURL: receiptURL, fileExists: receiptFileExists)
    }

    nonisolated static func canUseKVS(
        environment: [String: String],
        provisioningProfileData: Data?,
        receiptURL: URL?,
        receiptFileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        allowsMissingProfileWithoutReceipt: Bool = CloudSyncEngine.defaultAllowsMissingProfileWithoutReceipt
    ) -> Bool {
        if isTestHostProcess(environment: environment) {
            return false
        }
        if let provisioningProfileData {
            let entitlements = entitlements(fromProvisioningProfile: provisioningProfileData)
            return kvsEntitlementGranted(in: entitlements)
        }
        if allowsMissingProfileWithoutReceipt {
            return true
        }
        return hasAppStoreOrTestFlightReceipt(receiptURL: receiptURL, fileExists: receiptFileExists)
    }

    nonisolated private static func isTestHostProcess(environment: [String: String]) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil || environment["SWIFT_TESTING"] != nil
    }

    nonisolated private static func hasAppStoreOrTestFlightReceipt(
        receiptURL: URL?,
        fileExists: (String) -> Bool
    ) -> Bool {
        let channel = FeedbackEnvironmentCollector.resolveReceiptChannel(
            receiptURL: receiptURL,
            fileExists: fileExists
        )
        return channel == "appstore" || channel == "testflight"
    }

    nonisolated private static func embeddedProvisioningProfileData(in bundle: Bundle) -> Data? {
        guard let profileURL = bundle.url(forResource: "embedded", withExtension: "mobileprovision") else {
            return nil
        }
        // Treat an existing but unreadable profile as fail-closed instead of missing.
        return (try? Data(contentsOf: profileURL)) ?? Data()
    }

    nonisolated private static func entitlements(fromProvisioningProfile raw: Data) -> [String: Any]? {
        guard let text = String(data: raw, encoding: .isoLatin1),
              let start = text.range(of: "<plist"),
              let end = text.range(of: "</plist>") else { return nil }
        let slice = String(text[start.lowerBound..<end.upperBound])
        guard let data = slice.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = plist as? [String: Any] else { return nil }
        return dictionary["Entitlements"] as? [String: Any]
    }

    nonisolated static func cloudKitContainerGranted(in entitlements: [String: Any]?, containerID: String) -> Bool {
        let trimmedContainerID = containerID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContainerID.isEmpty,
              let services = entitlements?["com.apple.developer.icloud-services"] as? [String],
              services.contains(where: { $0 == "CloudKit" || $0 == "*" }),
              let identifiers = entitlements?["com.apple.developer.icloud-container-identifiers"] as? [String],
              !identifiers.isEmpty else { return false }
        if identifiers.contains(trimmedContainerID) { return true }
        return identifiers.contains { pattern in
            guard pattern.hasSuffix("*") else { return false }
            return trimmedContainerID.hasPrefix(String(pattern.dropLast()))
        }
    }

    nonisolated static func kvsEntitlementGranted(in entitlements: [String: Any]?) -> Bool {
        guard let identifier = entitlements?["com.apple.developer.ubiquity-kvstore-identifier"] as? String else {
            return false
        }
        return !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func resolvedContainer() -> CKContainer? {
        guard isEnabled, cloudKitEnabled else { return nil }
        if let container { return container }
        let created = CKContainer(identifier: containerIdentifier)
        container = created
        return created
    }

    private static let legacyPayloadKey = "payload"
    private static let encryptedPayloadKey = "encryptedPayload"

    /// Writes sensitive payload data to `encryptedValues["encryptedPayload"]` and
    /// clears the legacy plaintext `"payload"` key. CloudKit forbids reusing the same
    /// key across `record[key]` and `record.encryptedValues[key]`.
    static func writeEncryptedPayload(_ payload: Data, to record: CKRecord) {
        record.encryptedValues[encryptedPayloadKey] = payload as CKRecordValue
        record[legacyPayloadKey] = nil
    }

    /// Reads encrypted payload when present, falling back to legacy plaintext `"payload"`.
    static func readPayload(from record: CKRecord) -> Data? {
        if let encrypted = record.encryptedValues[encryptedPayloadKey] as? Data {
            return encrypted
        }
        return record[legacyPayloadKey] as? Data
    }

    private func savePrivateRecord(type: String, name: String, payload: Data, updatedAt: Date) async throws {
        guard !schemaUnavailableRecordTypes.contains(type) else {
            throw CloudSyncError.schemaUnavailable(type)
        }
        guard let container = resolvedContainer() else { throw CloudSyncError.unavailable }
        let db = container.privateCloudDatabase
        let recordID = CKRecord.ID(recordName: name)
        let record: CKRecord
        if let existing = try? await db.record(for: recordID) {
            record = existing
        } else {
            record = CKRecord(recordType: type, recordID: recordID)
        }
        Self.writeEncryptedPayload(payload, to: record)
        record["updatedAt"] = updatedAt as CKRecordValue
        record["schemaVersion"] = NSNumber(value: 1)
        let startedAt = Date()
        do {
            _ = try await db.save(record)
            GoCoRunLog.debug(.sync, "保存 iCloud 记录成功 type=\(type) name=\(name) bytes=\(payload.count) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))")
        } catch {
            if Self.isPermanentSchemaRejection(error) {
                markSchemaUnavailable(type, reason: GoCoRunLog.describe(error))
                throw CloudSyncError.schemaUnavailable(type)
            }
            GoCoRunLog.warning(.sync, "保存 iCloud 记录失败 type=\(type) name=\(name) reason=\(GoCoRunLog.describe(error)) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))")
            throw CloudSyncError.cloudKitFailed(error.localizedDescription)
        }
    }

    private func fetchPrivateRecordPayload(type: String, name: String) async throws -> Data? {
        guard !schemaUnavailableRecordTypes.contains(type) else { return nil }
        guard let container = resolvedContainer() else { return nil }
        let db = container.privateCloudDatabase
        let recordID = CKRecord.ID(recordName: name)
        let startedAt = Date()
        do {
            let record = try await db.record(for: recordID)
            guard record.recordType == type else { return nil }
            let data = Self.readPayload(from: record)
            GoCoRunLog.debug(.sync, "读取 iCloud 记录成功 type=\(type) name=\(name) bytes=\(data?.count ?? 0) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))")
            return data
        } catch let ckError as CKError where ckError.code == .unknownItem {
            GoCoRunLog.debug(.sync, "未找到 iCloud 记录 type=\(type) name=\(name) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))")
            return nil
        } catch {
            if Self.isPermanentSchemaRejection(error) {
                markSchemaUnavailable(type, reason: GoCoRunLog.describe(error))
                return nil
            }
            GoCoRunLog.warning(.sync, "读取 iCloud 记录失败 type=\(type) name=\(name) reason=\(GoCoRunLog.describe(error)) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))")
            throw CloudSyncError.cloudKitFailed(error.localizedDescription)
        }
    }

    private func deletePrivateRecord(name: String) async {
        guard let container = resolvedContainer() else { return }
        let recordID = CKRecord.ID(recordName: name)
        let startedAt = Date()
        do {
            _ = try await container.privateCloudDatabase.deleteRecord(withID: recordID)
            GoCoRunLog.debug(.sync, "删除 iCloud 记录成功 name=\(name) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))")
        } catch {
            GoCoRunLog.warning(.sync, "删除 iCloud 记录失败 name=\(name) reason=\(GoCoRunLog.describe(error)) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))")
        }
    }

    private func ensurePrivateDatabaseSubscription(container: CKContainer) async {
        let subscriptionID = "comusic.private.changes.v1"
        let db = container.privateCloudDatabase
        if (try? await db.subscription(for: subscriptionID)) != nil {
            return
        }
        let subscription = CKDatabaseSubscription(subscriptionID: subscriptionID)
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        _ = try? await db.save(subscription)
    }
}

#if canImport(JavaScriptCore)
extension CloudSyncEngine: PluginCloudTransport {
    private static let catalogLimit = 800 * 1024
    nonisolated private static let packageLimit = 70 * 1024 * 1024

    func pluginCloudAccount() async throws -> String {
        guard canSyncWithSponsorGate, let container = resolvedContainer(), await checkAvailability() else {
            throw CloudSyncError.unavailable
        }
        let user = try await container.userRecordID()
        try Task.checkCancellation()
        let identity = Data("\(containerIdentifier):\(user.recordName)".utf8)
        return Data(SHA256.hash(data: identity)).hexString
    }

    private func pluginRecord(_ id: CKRecord.ID, in database: CKDatabase, keys: [String]? = nil) async throws -> CKRecord? {
        try Task.checkCancellation()
        do {
            let records = try await database.records(for: [id], desiredKeys: keys)
            guard let result = records[id] else { throw CloudSyncError.cloudKitFailed("未收到插件记录") }
            return try result.get()
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }

    func fetchPluginCatalog() async throws -> (data: Data, tag: String)? {
        guard canSyncWithSponsorGate, let database = resolvedContainer()?.privateCloudDatabase else { throw CloudSyncError.unavailable }
        let id = CKRecord.ID(recordName: RecordName.pluginCatalog)
        guard let record = try await pluginRecord(id, in: database) else { return nil }
        guard record.recordType == RecordType.pluginCatalog, let tag = record.recordChangeTag,
              let data = record["payload"] as? Data, !data.isEmpty, data.count <= Self.catalogLimit else {
            throw CloudSyncError.cloudKitFailed("云端插件目录无效或过大")
        }
        return (data, tag)
    }

    func savePluginCatalog(_ data: Data, replacing tag: String?) async throws {
        guard canSyncWithSponsorGate, let database = resolvedContainer()?.privateCloudDatabase else { throw CloudSyncError.unavailable }
        guard !data.isEmpty, data.count <= Self.catalogLimit else {
            throw CloudSyncError.cloudKitFailed("插件目录为空或超过 800 KiB")
        }
        let id = CKRecord.ID(recordName: RecordName.pluginCatalog)
        let record: CKRecord
        if let tag {
            guard let existing = try await pluginRecord(id, in: database, keys: []),
                  existing.recordType == RecordType.pluginCatalog, existing.recordChangeTag == tag else {
                throw PluginCloudError.conflict
            }
            record = existing
        } else {
            record = CKRecord(recordType: RecordType.pluginCatalog, recordID: id)
        }
        record["payload"] = data as CKRecordValue
        try Task.checkCancellation()
        do {
            let result = try await database.modifyRecords(saving: [record], deleting: [],
                                                          savePolicy: .ifServerRecordUnchanged, atomically: false)
            guard let saved = result.saveResults[id] else { throw CloudSyncError.cloudKitFailed("未收到插件目录保存结果") }
            _ = try saved.get()
        } catch let error as CKError where error.code == .serverRecordChanged || error.code == .unknownItem {
            throw PluginCloudError.conflict
        }
    }

    private static func packageID(_ digest: String) throws -> CKRecord.ID {
        guard digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw CloudSyncError.cloudKitFailed("插件包标识无效")
        }
        return CKRecord.ID(recordName: RecordName.pluginPackagePrefix + digest)
    }

    nonisolated static func validatePluginPackage(_ data: Data, digest: String) async throws {
        try Task.checkCancellation()
        guard !data.isEmpty, data.count <= packageLimit else { throw CloudSyncError.cloudKitFailed("插件包为空或超过 70 MiB") }
        guard Data(SHA256.hash(data: data)).hexString == digest else { throw CloudSyncError.cloudKitFailed("插件包摘要不匹配") }
    }

    nonisolated private static func readPackage(at url: URL, digest: String) async throws -> Data {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= packageLimit else {
            throw CloudSyncError.cloudKitFailed("云端插件包为空或超过 70 MiB")
        }
        let data = try Data(contentsOf: url)
        try await validatePluginPackage(data, digest: digest)
        return data
    }

    func fetchPluginPackage(_ digest: String) async throws -> Data {
        guard canSyncWithSponsorGate, let database = resolvedContainer()?.privateCloudDatabase else { throw CloudSyncError.unavailable }
        let id = try Self.packageID(digest)
        guard let record = try await pluginRecord(id, in: database), record.recordType == RecordType.pluginPackage,
              record["digest"] as? String == digest, let asset = record["package"] as? CKAsset,
              let url = asset.fileURL else { throw CloudSyncError.cloudKitFailed("云端插件包缺失或损坏") }
        return try await Self.readPackage(at: url, digest: digest)
    }

    func deletePluginPackage(_ digest: String) async throws {
        guard canSyncWithSponsorGate, let database = resolvedContainer()?.privateCloudDatabase else { throw CloudSyncError.unavailable }
        let id = try Self.packageID(digest)
        try Task.checkCancellation()
        do {
            _ = try await database.deleteRecord(withID: id)
        } catch let error as CKError where error.code == .unknownItem {
            return
        }
    }

    nonisolated private static func writePackage(_ data: Data, to url: URL) async throws {
        try Task.checkCancellation()
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func storePluginPackage(_ data: Data, digest: String) async throws {
        guard canSyncWithSponsorGate, let database = resolvedContainer()?.privateCloudDatabase else { throw CloudSyncError.unavailable }
        let id = try Self.packageID(digest)
        try await Self.validatePluginPackage(data, digest: digest)
        if let existing = try await pluginRecord(id, in: database, keys: ["digest"]) {
            guard existing.recordType == RecordType.pluginPackage, existing["digest"] as? String == digest else {
                throw CloudSyncError.cloudKitFailed("云端插件包标识不匹配")
            }
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("goco-plugin-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: url) }
        try await Self.writePackage(data, to: url)
        let record = CKRecord(recordType: RecordType.pluginPackage, recordID: id)
        record["digest"] = digest as CKRecordValue
        record["package"] = CKAsset(fileURL: url)
        try Task.checkCancellation()
        do {
            _ = try await database.save(record)
        } catch let error as CKError where error.code == .serverRecordChanged {
            guard let existing = try await pluginRecord(id, in: database, keys: ["digest"]),
                  existing.recordType == RecordType.pluginPackage, existing["digest"] as? String == digest else { throw error }
        }
    }
}
#endif

// MARK: - Synchronizable iCloud Keychain Helper

private final class SynchronizableKeychainStore {
    private let service: String

    init(service: String) {
        self.service = service
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
        ]
    }

    func read(account: String) -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    func write(_ data: Data, account: String) -> Result<Void, CloudSyncEngine.CloudSyncError> {
        var query = baseQuery(account: account)
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(query as CFDictionary, nil)
        }
        if status == errSecSuccess {
            return .success(())
        }
        return .failure(.storageFailed(status))
    }

    func delete(account: String) {
        let query = baseQuery(account: account)
        _ = SecItemDelete(query as CFDictionary)
    }
}
