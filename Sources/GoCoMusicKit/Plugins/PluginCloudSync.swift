#if canImport(JavaScriptCore)
import Combine
import CryptoKit
import Foundation

@MainActor
protocol PluginCloudTransport {
    func pluginCloudAccount() async throws -> String
    func fetchPluginCatalog() async throws -> (data: Data, tag: String)?
    func savePluginCatalog(_ data: Data, replacing tag: String?) async throws
    func fetchPluginPackage(_ digest: String) async throws -> Data
    func storePluginPackage(_ data: Data, digest: String) async throws
    func deletePluginPackage(_ digest: String) async throws
}

enum PluginCloudError: LocalizedError {
    case conflict
    case changed
    case invalidPackage
    case accountChanged

    var errorDescription: String? {
        switch self {
        case .conflict: "另一台设备正在修改插件，请稍后重试。"
        case .changed: "插件已变化，请重新同步。"
        case .invalidPackage: "iCloud 插件包与清单不匹配。"
        case .accountChanged: "iCloud 账户已更改。请关闭插件同步，确认账户后再开启。"
        }
    }
}

struct PluginCloudCatalog: Codable, Equatable, Sendable {
    struct Package: Codable, Equatable, Sendable {
        var version: String
        var digest: String
        var asset: String
        var states: [String: PluginSourceState]

        func validate() throws {
            guard SemanticVersion(version) != nil, [digest, asset].allSatisfy({ hash in
                hash.count == 64 && hash.allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase }
            }), states.keys.allSatisfy({ PluginManifest.isValidSourceID($0) && MusicProvider(rawValue: $0)?.isBuiltIn == false }) else { throw SyncError.invalidRecord }
        }

        func merged(with remote: Package, base: Package?) -> Package {
            guard digest == remote.digest else {
                if let own = SemanticVersion(version), let other = SemanticVersion(remote.version), own > other { return self }
                return remote
            }
            var chosen = remote
            for (source, state) in states {
                if remote.states[source] == nil || (base?.digest == digest && base?.states[source] != state) {
                    chosen.states[source] = state
                }
            }
            return chosen
        }
    }

    var schemaVersion = 1
    var packages: [String: Package] = [:]
    var indexes: Set<String> = []
    var removed: Set<String> = []

    static func safeIndex(_ address: String) -> Bool {
        guard let url = URL(string: address), url.scheme == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return false }
        return url.absoluteString == address
    }

    static func indexID(_ address: String) -> String {
        "index:" + Data(SHA256.hash(data: Data(address.utf8))).hexString
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 800 * 1024 else { throw SyncError.invalidRecord }
        let catalog = try JSONDecoder().decode(Self.self, from: data)
        guard catalog.schemaVersion == 1 else { throw SyncError.newerVersion }
        guard catalog.indexes.allSatisfy(safeIndex), catalog.packages.keys.allSatisfy(PluginManifest.isValidID),
              catalog.removed.allSatisfy({ id in
                  PluginManifest.isValidID(id) || (id.hasPrefix("index:") && id.utf8.count == 70
                      && id.dropFirst(6).allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase })
              }),
              catalog.removed.isDisjoint(with: catalog.packages.keys),
              catalog.removed.isDisjoint(with: catalog.indexes.map(indexID)) else { throw SyncError.invalidRecord }
        for package in catalog.packages.values { try package.validate() }
        return catalog
    }

    @MainActor static func local(_ manager: PluginManager) -> Self {
        var catalog = Self()
        for plugin in manager.plugins where !plugin.isDevelopment {
            var states: [String: PluginSourceState] = [:]
            for source in plugin.manifest.sources { states[source.id] = manager.states[source.id] }
            catalog.packages[plugin.id] = Package(version: plugin.manifest.version, digest: plugin.digest, asset: "", states: states)
        }
        catalog.indexes = Set(manager.indexes.map(\.url).filter(safeIndex))
        return catalog
    }

    func merging(local: Self, base: Self, deletions: Set<String>, keep: Set<String>) -> Self {
        var next = self
        for id in deletions {
            if id.hasPrefix("index:") {
                next.indexes = next.indexes.filter { Self.indexID($0) != id }
            } else {
                next.packages[id] = nil
            }
            next.removed.insert(id)
        }
        for (id, package) in local.packages {
            if removed.contains(id), !keep.contains(id), !base.removed.contains(id) { continue }
            next.removed.remove(id)
            if let remote = packages[id], !keep.contains(id) {
                next.packages[id] = package.merged(with: remote, base: base.packages[id])
            } else {
                next.packages[id] = package
            }
        }
        for address in local.indexes {
            let id = Self.indexID(address)
            if removed.contains(id), !base.removed.contains(id) { continue }
            next.removed.remove(id)
            next.indexes.insert(address)
        }
        return next
    }
}

extension PluginManager {
    nonisolated static func cloudPackage(id: String, digest: String) async throws -> (Data, String) {
        guard PluginManifest.isValidID(id) else { throw SyncError.invalidRecord }
        let directory = PluginDirectories.package(id)
        guard try PluginArchive.digest(of: directory) == digest else { throw InstallError.digestMismatch }
        let files = try PluginArchive.files(in: directory)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(files)
        return (data, Data(SHA256.hash(data: data)).hexString)
    }

    nonisolated func stageCloud(_ data: Data, id: String, package: PluginCloudCatalog.Package) async throws -> StagedPlugin {
        try package.validate()
        guard data.count <= 70 * 1024 * 1024, Data(SHA256.hash(data: data)).hexString == package.asset else {
            throw InstallError.digestMismatch
        }
        let files = try PropertyListDecoder().decode([String: Data].self, from: data)
        let directory = PluginDirectories.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try PluginArchive.write(files, to: directory)
            var staged = try await stage(directory: directory, origin: .iCloud)
            guard staged.manifest.id == id, staged.digest == package.digest, staged.manifest.version == package.version,
                  Set(package.states.keys).isSubset(of: staged.manifest.sources.map(\.id)) else { throw PluginCloudError.invalidPackage }
            staged.syncedStates = package.states
            return staged
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}

@MainActor
public final class PluginCloudSync: ObservableObject {
    public static let shared = PluginCloudSync(manager: .shared, transport: CloudSyncEngine.shared, defaults: .standard)

    public struct Pending: Identifiable {
        public let id: String
        public let name: String
        public let version: String?
        fileprivate let localDigest: String
        fileprivate let package: PluginCloudCatalog.Package?
    }

    @Published public private(set) var enabled: Bool
    @Published public private(set) var syncing = false
    @Published public private(set) var lastSync: Date?
    @Published public private(set) var error: String?
    @Published public private(set) var pending: [Pending] = []

    private let manager: PluginManager
    private let transport: any PluginCloudTransport
    private let defaults: UserDefaults
    private let sponsorGate: @MainActor () -> Bool
    private let enabledKey = "plugins.cloud.enabled"
    private let accountKey = "plugins.cloud.account"
    private let deletionKey = "plugins.cloud.deletions"
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var again = false
    private var applying = false
    private var keepIDs: Set<String> = []

    init(
        manager: PluginManager,
        transport: any PluginCloudTransport,
        defaults: UserDefaults,
        sponsorGate: (@MainActor () -> Bool)? = nil
    ) {
        self.manager = manager
        self.transport = transport
        self.defaults = defaults
        self.sponsorGate = sponsorGate ?? { SponsorEntitlementManager.shared.canUseICloudSync }
        enabled = defaults.bool(forKey: enabledKey)
    }

    public func activate() {
        guard CloudSyncEngine.shared.isEnabled else { return }
        CloudSyncEngine.shared.onRemoteChange = { [weak self] in self?.request() }
        observeChanges()
        guard sponsorGate() else { return }
        request()
    }

    private func observeChanges() {
        manager.onCatalogChange = { [weak self] removed in
            guard let self, self.enabled, !self.applying else { return }
            if let removed, self.defaults.string(forKey: self.accountKey) != nil {
                var deletions = Set(self.defaults.stringArray(forKey: self.deletionKey) ?? [])
                deletions.insert(removed)
                self.defaults.set(Array(deletions), forKey: self.deletionKey)
            }
            self.request()
        }
    }

    public func setEnabled(_ value: Bool) {
        if value && !sponsorGate() {
            SponsorEntitlementManager.shared.requestGateUI(.iCloudSync)
            return
        }
        guard enabled != value else { return }
        enabled = value
        defaults.set(value, forKey: enabledKey)
        generation = UUID()
        task?.cancel()
        task = nil
        again = false
        syncing = false
        error = nil
        pending = []
        lastSync = nil
        keepIDs.removeAll()
        if value {
            observeChanges()
            request()
        } else {
            defaults.removeObject(forKey: accountKey)
            defaults.removeObject(forKey: deletionKey)
        }
    }

    public func request() {
        guard enabled, sponsorGate() else { return }
        guard task == nil else { again = true; return }
        let ticket = generation
        task = Task {
            defer {
                if generation == ticket {
                    task = nil
                    syncing = false
                    if again { again = false; request() }
                }
            }
            do {
                try await Task.sleep(nanoseconds: 400_000_000)
                syncing = true
                again = false
                try await synchronize()
            } catch is CancellationError {
            } catch {
                if generation == ticket { self.error = error.localizedDescription }
            }
        }
    }

    public func finishRemoteChange() async {
        guard enabled, sponsorGate() else { return }
        if task == nil { request() }
        await task?.value
    }

    private func account() async throws -> String {
        try Task.checkCancellation()
        guard enabled else { throw CancellationError() }
        let ticket = generation
        let current = try await transport.pluginCloudAccount()
        try Task.checkCancellation()
        guard generation == ticket, enabled else { throw CancellationError() }
        if let bound = defaults.string(forKey: accountKey), bound != current { throw PluginCloudError.accountChanged }
        defaults.set(current, forKey: accountKey)
        return current
    }

    func synchronize() async throws {
        guard enabled, sponsorGate() else { return }
        await manager.bootstrap()
        do {
            let identity = try await account()
            let baseKey = "plugins.cloud.base." + identity
            let base = try defaults.data(forKey: baseKey).map(PluginCloudCatalog.decode) ?? PluginCloudCatalog()
            for attempt in 0..<3 {
                do {
                    try await exchange(base: base, baseKey: baseKey)
                    error = nil
                    lastSync = Date()
                    let count = manager.plugins.filter { !$0.isDevelopment }.count
                    TelemetryManager.shared.track(.syncResult, properties: [
                        "sync_type": .string("icloud_plugins"),
                        "direction": .string("bidirectional"),
                        "outcome": .string("success"),
                        "item_count_bucket": .string(TelemetryBuckets.count(count)),
                    ])
                    return
                } catch PluginCloudError.conflict where attempt < 2 {
                    try Task.checkCancellation()
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            TelemetryManager.shared.track(.syncResult, properties: [
                "sync_type": .string("icloud_plugins"),
                "direction": .string("bidirectional"),
                "outcome": .string("failed"),
                "error_category": .string(Self.classifySyncError(error)),
            ])
            throw error
        }
    }

    private static func classifySyncError(_ error: Error) -> String {
        if let cloudError = error as? PluginCloudError {
            switch cloudError {
            case .conflict: return "conflict"
            case .accountChanged: return "auth"
            case .changed, .invalidPackage: return "other"
            }
        }
        return TelemetryErrorClassifier.classifyNetwork(error)
    }

    private func exchange(base: PluginCloudCatalog, baseKey: String) async throws {
        let fetched = try await transport.fetchPluginCatalog()
        try Task.checkCancellation()
        let remote = try fetched.map { try PluginCloudCatalog.decode($0.data) } ?? PluginCloudCatalog()
        let local = PluginCloudCatalog.local(manager)
        let removed = Set(defaults.stringArray(forKey: deletionKey) ?? [])
        let keep = keepIDs
        var merged = remote.merging(local: local, base: base, deletions: removed, keep: keep)
        for (id, package) in merged.packages where package.asset.isEmpty {
            let (data, asset) = try await PluginManager.cloudPackage(id: id, digest: package.digest)
            _ = try await account()
            try Task.checkCancellation()
            try await transport.storePluginPackage(data, digest: asset)
            merged.packages[id]?.asset = asset
        }
        guard local == PluginCloudCatalog.local(manager) else { throw PluginCloudError.conflict }
        if merged != remote {
            _ = try await account()
            try Task.checkCancellation()
            guard local == PluginCloudCatalog.local(manager) else { throw PluginCloudError.conflict }
            let encoded = try JSONEncoder().encode(merged)
            _ = try PluginCloudCatalog.decode(encoded)
            try await transport.savePluginCatalog(encoded, replacing: fetched?.tag)
        }
        try Task.checkCancellation()
        guard local == PluginCloudCatalog.local(manager) else { throw PluginCloudError.conflict }
        var incoming: [String: StagedPlugin] = [:]
        defer { for staged in incoming.values { manager.discard(staged) } }
        for (id, package) in merged.packages where local.packages[id] == nil {
            if manager.plugin(id)?.isDevelopment == true { continue }
            let bytes = try await transport.fetchPluginPackage(package.asset)
            try Task.checkCancellation()
            do {
                incoming[id] = try await manager.stageCloud(bytes, id: id, package: package)
            } catch PluginManager.InstallError.sourceTaken(_, let owner) where manager.plugin(owner)?.isDevelopment == true {
                // Leave the cloud package untouched until the development override is gone.
                continue
            }
        }
        if !incoming.isEmpty || merged != base { _ = try await account() }
        try Task.checkCancellation()
        guard local == PluginCloudCatalog.local(manager) else { throw PluginCloudError.conflict }
        var baseline = merged
        var review: [Pending] = []
        applying = true
        defer { applying = false }
        for staged in incoming.values { try manager.install(staged) }
        for plugin in manager.plugins where !plugin.isDevelopment {
            let id = plugin.id
            let package = merged.packages[id]
            if let package, package.digest == plugin.digest {
                guard package.version == plugin.manifest.version,
                      Set(package.states.keys).isSubset(of: plugin.manifest.sources.map(\.id)) else { throw PluginCloudError.invalidPackage }
                manager.restoreCloudStates(package.states, for: plugin)
            } else if package != nil || merged.removed.contains(id) {
                baseline.removed.remove(id)
                review.append(Pending(id: id, name: plugin.manifest.name.localized, version: package?.version,
                                      localDigest: plugin.digest, package: package))
            }
        }
        let newIndexes = merged.indexes.subtracting(local.indexes)
        for address in newIndexes {
            if let url = URL(string: address) { manager.restoreCloudIndex(url) }
        }
        for address in local.indexes where merged.removed.contains(PluginCloudCatalog.indexID(address)) {
            manager.removeIndex(address)
        }
        pending = review
        defaults.set(try JSONEncoder().encode(baseline), forKey: baseKey)
        defaults.removeObject(forKey: deletionKey)
        keepIDs.subtract(keep)
        applying = false
        if !newIndexes.isEmpty { await manager.refreshCloudIndexes(newIndexes) }
        try Task.checkCancellation()
        let obsolete = Set(remote.packages.values.map(\.asset)).subtracting(merged.packages.values.map(\.asset))
        if !obsolete.isEmpty, let latest = try await transport.fetchPluginCatalog() {
            _ = try await account()
            let referenced = try PluginCloudCatalog.decode(latest.data).packages.values.map(\.asset)
            for asset in obsolete.subtracting(referenced) {
                try Task.checkCancellation()
                try await transport.deletePluginPackage(asset)
            }
        }
    }

    public func stageUpdate(_ item: Pending) async throws -> StagedPlugin {
        guard sponsorGate() else {
            SponsorEntitlementManager.shared.requestGateUI(.iCloudSync)
            throw CloudSyncEngine.CloudSyncError.unavailable
        }
        let ticket = generation
        _ = try await account()
        guard let package = item.package else { throw PluginCloudError.changed }
        let bytes = try await transport.fetchPluginPackage(package.asset)
        _ = try await account()
        let staged = try await manager.stageCloud(bytes, id: item.id, package: package)
        guard generation == ticket, staged.replacing?.digest == item.localDigest, !Task.isCancelled,
              pending.contains(where: { $0.id == item.id && $0.package == package }) else {
            manager.discard(staged)
            throw PluginCloudError.changed
        }
        return staged
    }

    public func confirmRemoval(_ item: Pending) {
        guard enabled, item.package == nil, manager.plugin(item.id)?.digest == item.localDigest,
              pending.contains(where: { $0.id == item.id && $0.package == nil }) else { return }
        manager.uninstall(item.id)
    }

    public func keepLocal(_ item: Pending) {
        guard enabled, manager.plugin(item.id)?.digest == item.localDigest else { return }
        keepIDs.insert(item.id)
        request()
    }
}
#endif
