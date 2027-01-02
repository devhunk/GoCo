#if canImport(JavaScriptCore)
import Combine
import CryptoKit
import Foundation
import os.log
#if os(iOS)
import UIKit
#endif

public enum PluginSourceState: String, Codable, CaseIterable, Sendable {
    case enabled, matchOnly, disabled

    public var title: String {
        switch self {
        case .enabled: "启用"
        case .matchOnly: "仅用于匹配"
        case .disabled: "停用"
        }
    }
}

public struct InstalledPlugin: Codable, Identifiable, Hashable, Sendable {
    public enum Origin: Codable, Hashable, Sendable {
        case file(String)
        case url(String)
        case index(index: String, url: String)
        case development(String)
        case iCloud

        public var title: String {
            switch self {
            case .file(let name): "文件：\(name)"
            case .url(let url): "网址：\(url)"
            case .index(let index, _): "插件源：\(index)"
            case .iCloud: "iCloud"
            case .development(let path): "开发目录：\(path)"
            }
        }
    }

    public var manifest: PluginManifest
    public var digest: String
    public var origin: Origin
    public var installedAt: Date
    public var pinnedKey: String?
    public var approvedDigest: String?
    public var legacyGrants: [String] = []
    public var signedBy: String?

    public var id: String { manifest.id }
    public var isApproved: Bool { approvedDigest == digest }
    public var isDevelopment: Bool { if case .development = origin { true } else { false } }

    public var legacyKeys: Set<String> {
        Set(legacyGrants.flatMap { manifest.legacy?[$0]?.keychain ?? [] })
    }
}

public struct StagedPlugin: Identifiable, Sendable {
    public let id = UUID()
    public let manifest: PluginManifest
    public let directory: URL
    public let digest: String
    public let origin: InstalledPlugin.Origin
    public let signature: PluginArchive.Signature?
    public let replacing: InstalledPlugin?
    var syncedStates: [String: PluginSourceState]? = nil
}

/// Installs, enables and runs plugins. GoCo keeps its five built-in platforms
/// and adds plugin sources alongside them; a plugin cannot claim a built-in
/// source id.
@MainActor
public final class PluginManager: ObservableObject {
    public static let shared = PluginManager()
    private static let log = Logger(subsystem: "com.iodevo.goco", category: "plugins")

    public enum Status: Equatable {
        case stopped, starting, running
        case failed(String)
    }

    public struct LogEntry: Identifiable, Hashable {
        public let id = UUID()
        public let date: Date
        public let level: String
        public let message: String
    }

    public enum InstallError: LocalizedError {
        case missingMain
        case sourceTaken(String, by: String)
        case builtInSource(String)
        case signatureMismatch
        case digestMismatch
        case packageMismatch
        case download(String)
        case notFound
        case sponsorRequired(String)

        public var errorDescription: String? {
            switch self {
            case .missingMain: "插件包中缺少入口脚本"
            case .sourceTaken(let id, let plugin): "平台 \(id) 已由插件 \(plugin) 提供，请先卸载它"
            case .builtInSource(let id): "平台 \(id) 是 GoCo 内置平台，插件不能占用"
            case .signatureMismatch: "插件签名无效或与已安装版本不符"
            case .digestMismatch: "插件包的内容摘要与预期不一致"
            case .packageMismatch: "插件标识、版本或已安装状态与预期不一致，请重新检查"
            case .download(let message): "下载失败：\(message)"
            case .notFound: "未找到此插件"
            case .sponsorRequired(let message): message
            }
        }
    }

    @Published public private(set) var plugins: [InstalledPlugin] = []
    @Published public private(set) var states: [String: PluginSourceState] = [:]
    @Published public private(set) var statuses: [String: Status] = [:]
    @Published public private(set) var indexes: [PluginIndex] = [PluginIndex.builtInPlaceholder]
    @Published public private(set) var isRefreshingIndex = false
    @Published public private(set) var indexError: String?
    @Published public private(set) var updates: [String: PluginIndex.Entry] = [:]

    public var builtInIndex: PluginIndex {
        indexes.first(where: { $0.url == PluginIndex.builtInURLString }) ?? .builtInPlaceholder
    }
    @Published public private(set) var logs: [String: [LogEntry]] = [:]
    @Published public private(set) var crashedPlugins: Set<String> = []
    public private(set) var hadPreExistingInstalledPluginsAtBootstrap = false

    /// Returns whether pre-existing installed (non-development) plugins exist in memory or on disk.
    public var hasPreExistingInstalledPlugins: Bool {
        if hadPreExistingInstalledPluginsAtBootstrap { return true }
        if plugins.contains(where: { !$0.isDevelopment }) { return true }
        return Self.hasPreExistingPluginsOnDisk()
    }

    private var runtimes: [String: PluginRuntime] = [:]
    private var adapters: [String: PluginPlatformAdapter] = [:]
    var onCatalogChange: ((String?) -> Void)?
    private var bootstrapTask: Task<Void, Never>?
    private var bootstrapCompleted = false
    private var developmentPluginsLoaded = false
    private var entitlementCancellable: AnyCancellable?
    private var lastCanUsePlugins: Bool
    #if os(iOS)
    private var memoryWarningObserver: NSObjectProtocol?
    #endif

    private static let registryFile = "registry.json"
    private static let startingKey = "plugins.startingPlugin"

    private struct Registry: Codable {
        var plugins: [InstalledPlugin] = []
        var states: [String: PluginSourceState] = [:]
        var indexes: [PluginIndex] = []
    }

    private init() {
        let sponsor = SponsorEntitlementManager.shared
        lastCanUsePlugins = sponsor.canUsePlugins
        entitlementCancellable = Publishers.CombineLatest3(
            sponsor.$status,
            sponsor.$config,
            sponsor.$clockTampered
        )
        .dropFirst()
        .sink { [weak self] _, _, _ in
            Task { @MainActor [weak self] in
                self?.handleEntitlementChanged()
            }
        }
        #if os(iOS)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMemoryWarning()
            }
        }
        #endif
    }

    private var canUsePlugins: Bool {
        SponsorEntitlementManager.shared.canUsePlugins
    }

    private func handleEntitlementChanged() {
        let allowed = canUsePlugins
        guard allowed != lastCanUsePlugins else { return }
        lastCanUsePlugins = allowed
        if !allowed {
            // Stop active runtimes without deleting installed plugins, states, or accounts.
            for id in Array(runtimes.keys) {
                stop(id)
            }
            return
        }
        guard bootstrapCompleted else { return }
        #if DEBUG
        if !developmentPluginsLoaded {
            loadDevelopmentPlugins()
        }
        #endif
        for plugin in plugins where plugin.isApproved && !crashedPlugins.contains(plugin.id) && isInUse(plugin) && runtimes[plugin.id] == nil {
            start(plugin.id)
        }
    }

    private static func hasPreExistingPluginsOnDisk() -> Bool {
        let registryURL = PluginDirectories.packages.appendingPathComponent(Self.registryFile)
        if let data = try? Data(contentsOf: registryURL),
           let registry = try? JSONDecoder().decode(Registry.self, from: data),
           registry.plugins.contains(where: { !$0.isDevelopment }) {
            return true
        }
        let children = (try? FileManager.default.contentsOfDirectory(
            at: PluginDirectories.packages,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return children.contains { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }

    private func handleMemoryWarning() {
        for runtime in runtimes.values {
            runtime.collectGarbage()
        }
        Task {
            await UnblockFailureMemory.shared.removeAll()
            await UnblockMatchCache.shared.removeAll()
        }
    }

    // MARK: Lifecycle

    public func bootstrap() async {
        if let bootstrapTask { return await bootstrapTask.value }
        let task = Task { @MainActor in
            let diskHadPlugins = Self.hasPreExistingPluginsOnDisk()
            load()
            hadPreExistingInstalledPluginsAtBootstrap = diskHadPlugins || plugins.contains(where: { !$0.isDevelopment })
            let crashed = Set(UserDefaults.standard.stringArray(forKey: Self.startingKey) ?? [])
            if !crashed.isEmpty {
                crashedPlugins = crashed
                UserDefaults.standard.removeObject(forKey: Self.startingKey)
                record(crashed.sorted().joined(separator: "、"), level: "warn", plugin: "system")
            }
            bootstrapCompleted = true
            lastCanUsePlugins = canUsePlugins
            guard canUsePlugins else { return }
            #if DEBUG
            loadDevelopmentPlugins()
            #endif
            let starts = plugins.filter { $0.isApproved && !crashed.contains($0.id) && isInUse($0) }.compactMap { start($0.id) }
            for start in starts { await start.value }
        }
        bootstrapTask = task
        await task.value
    }

    private func load() {
        let url = PluginDirectories.packages.appendingPathComponent(Self.registryFile)
        guard let data = try? Data(contentsOf: url),
              let registry = try? JSONDecoder().decode(Registry.self, from: data) else { return }
        plugins = registry.plugins.filter { plugin in
            !plugin.isDevelopment && (try? plugin.manifest.validate()) != nil
                && plugin.manifest.sources.allSatisfy { MusicProvider(rawValue: $0.id)?.isBuiltIn == false }
                && FileManager.default.fileExists(atPath: PluginDirectories.package(plugin.id).path)
        }
        states = registry.states
        let savedBuiltIn = registry.indexes.first(where: { $0.url == PluginIndex.builtInURLString })
        indexes = [savedBuiltIn ?? .builtInPlaceholder]
        refreshUpdates()
    }

    private func save(removed: String? = nil) {
        let installed = plugins.filter { !$0.isDevelopment }
        let sources = Set(installed.flatMap { $0.manifest.sources.map(\.id) })
        let registry = Registry(plugins: installed, states: states.filter { sources.contains($0.key) }, indexes: indexes)
        try? FileManager.default.createDirectory(at: PluginDirectories.packages, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(registry) {
            try? data.write(to: PluginDirectories.packages.appendingPathComponent(Self.registryFile), options: .atomic)
            onCatalogChange?(removed)
        }
    }

    public func plugin(_ id: String) -> InstalledPlugin? { plugins.first { $0.id == id } }
    public func state(of source: String) -> PluginSourceState { states[source] ?? .disabled }
    public func status(of plugin: String) -> Status { statuses[plugin] ?? .stopped }
    public func owner(ofSource source: String) -> InstalledPlugin? {
        plugins.first { $0.manifest.sources.contains { $0.id == source } }
    }

    private func isInUse(_ plugin: InstalledPlugin) -> Bool {
        plugin.manifest.sources.contains { state(of: $0.id) != .disabled }
    }

    public func adapter(for provider: MusicProvider) -> PluginPlatformAdapter? {
        guard !provider.isBuiltIn else { return nil }
        guard state(of: provider.rawValue) == .enabled,
              let adapter = adapters[provider.rawValue] else { return nil }
        return adapter
    }

    func lyricAdapter(for provider: MusicProvider) -> PluginPlatformAdapter? {
        guard state(of: provider.rawValue) != .disabled,
              let adapter = adapters[provider.rawValue],
              status(of: adapter.pluginID) == .running,
              adapter.has("lyrics@1", "getLyrics") else { return nil }
        return adapter
    }

    func runtime(for provider: MusicProvider) -> PluginRuntime? {
        guard !provider.isBuiltIn else { return nil }
        guard let plugin = owner(ofSource: provider.rawValue) else { return nil }
        return runtimes[plugin.id]
    }

    // MARK: Running

    #if DEBUG
    /// Explicitly trusted, unpacked development folders live only for this run.
    private func loadDevelopmentPlugins() {
        developmentPluginsLoaded = true
        let environment = ProcessInfo.processInfo.environment
        guard let path = [environment["GOCO_PLUGIN_DEV_DIR"]]
            .compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return }
        let root = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
            .resolvingSymlinksInPath()
        let files = FileManager.default
        let children = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])) ?? []
        for folder in [root] + children.sorted(by: { $0.path < $1.path }) {
            guard files.fileExists(atPath: folder.appendingPathComponent("plugin.json").path),
                  folder.resolvingSymlinksInPath().path == folder.path else { continue }
            do {
                let candidate = try developmentPlugin(at: folder)
                plugins.append(candidate)
                for source in candidate.manifest.sources { states[source.id] = .enabled }
            } catch {
                Self.log.error("跳过开发插件 \(folder.lastPathComponent)：\(error.localizedDescription)")
            }
        }
    }

    private func developmentPlugin(at directory: URL, replacing old: InstalledPlugin? = nil) throws -> InstalledPlugin {
        let manifestURL = directory.appendingPathComponent("plugin.json")
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf: manifestURL))
        try manifest.validate()
        if let old {
            guard old.isDevelopment, old.id == manifest.id else { throw InstallError.packageMismatch }
        } else if plugin(manifest.id) != nil {
            throw InstallError.packageMismatch
        }
        for source in manifest.sources {
            guard MusicProvider(rawValue: source.id)?.isBuiltIn == false else { throw InstallError.builtInSource(source.id) }
            if let owner = owner(ofSource: source.id), owner.id != old?.id {
                throw InstallError.sourceTaken(source.id, by: owner.id)
            }
        }
        let main = directory.appendingPathComponent(manifest.main)
        guard main.resolvingSymlinksInPath().path == main.path,
              (try? main.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw InstallError.missingMain
        }
        let digest = try PluginArchive.digest(of: directory)
        return InstalledPlugin(manifest: manifest, digest: digest, origin: .development(directory.path),
                               installedAt: old?.installedAt ?? Date(), approvedDigest: digest)
    }
    #endif

    @discardableResult
    public func start(_ id: String) -> Task<Void, Never>? {
        guard canUsePlugins else { return nil }
        guard let plugin = plugin(id), plugin.isApproved, isInUse(plugin), runtimes[id] == nil else { return nil }
        var directory = PluginDirectories.package(id)
        #if DEBUG
        if case .development(let path) = plugin.origin { directory = URL(fileURLWithPath: path, isDirectory: true) }
        #endif
        let runtime = PluginRuntime(
            manifest: plugin.manifest,
            directory: directory,
            dataDirectory: PluginDirectories.data(id),
            legacyKeys: []
        )
        runtime.onRegistration = { [weak self, weak runtime] source, registration in
            Task { @MainActor in
                guard let self, let runtime, self.runtimes[id] === runtime else { return }
                self.registered(source, registration, plugin: id)
            }
        }
        runtime.onLog = { [weak self, weak runtime] level, message in
            Task { @MainActor in
                guard let self, let runtime, self.runtimes[id] === runtime else { return }
                self.record(message, level: level, plugin: id)
            }
        }
        runtimes[id] = runtime
        statuses[id] = .starting
        crashedPlugins.remove(id)
        Self.markStarting(id, true)
        return Task {
            do {
                try await runtime.start(expectedDigest: plugin.digest)
                guard runtimes[id] === runtime else { return }
                Self.markStarting(id, false)
                statuses[id] = .running
                for (source, registration) in runtime.sourceRegistrations {
                    registered(source, registration, plugin: id)
                }
            } catch {
                guard runtimes[id] === runtime else { return }
                let message = (error as? PluginError)?.message ?? error.localizedDescription
                record(message, level: "error", plugin: id)
                stop(id)
                statuses[id] = .failed(message)
            }
        }
    }

    private static func markStarting(_ id: String, _ starting: Bool) {
        var ids = Set(UserDefaults.standard.stringArray(forKey: startingKey) ?? [])
        if starting { ids.insert(id) } else { ids.remove(id) }
        UserDefaults.standard.set(ids.sorted(), forKey: startingKey)
    }

    private func removeSource(_ source: String) {
        adapters[source]?.invalidate()
        adapters[source]?.removeDescriptors()
        adapters[source] = nil
        if let provider = MusicProvider(rawValue: source) {
            LyricsSource.updatePlugin(provider, name: nil)
        }
        PluginSourceDirectory.shared.removeAudioSource(source)
    }

    public func stop(_ id: String) {
        Self.markStarting(id, false)
        if let runtime = runtimes.removeValue(forKey: id) {
            for source in runtime.manifest.sources { removeSource(source.id) }
            runtime.stop()
        }
        statuses[id] = .stopped
        GoCoMusicKitHooks.notifyLibraryChanged()
    }

    @discardableResult
    public func restart(_ id: String) -> Task<Void, Never>? {
        stop(id)
        #if DEBUG
        if let index = plugins.firstIndex(where: { $0.id == id }), case .development(let path) = plugins[index].origin {
            do {
                let old = plugins[index]
                let updated = try developmentPlugin(at: URL(fileURLWithPath: path, isDirectory: true), replacing: old)
                let sources = Set(updated.manifest.sources.map(\.id))
                for source in old.manifest.sources where !sources.contains(source.id) { states[source.id] = nil }
                for source in sources where states[source] == nil { states[source] = .enabled }
                plugins[index] = updated
            } catch {
                record(error.localizedDescription, level: "error", plugin: id)
                statuses[id] = .failed(error.localizedDescription)
                return nil
            }
        }
        #endif
        return start(id)
    }

    private func registered(_ source: String, _ registration: PluginSourceRegistration, plugin id: String) {
        guard status(of: id) == .running, state(of: source) != .disabled,
              let runtime = runtimes[id],
              let manifestSource = runtime.manifest.sources.first(where: { $0.id == source }),
              let provider = MusicProvider(rawValue: source) else { return }
        let adapter = adapters[source] ?? PluginPlatformAdapter(pluginID: id, runtime: runtime, source: manifestSource)
        adapter.update(registration, source: manifestSource)
        adapters[source] = adapter
        LyricsSource.updatePlugin(provider, name: lyricAdapter(for: provider)?.name)
        let sourceState = state(of: source)
        if registration.has("playback.audio@1", "getAudioSource") {
            PluginSourceDirectory.shared.registerAudioSource(source, name: adapter.name)
        } else {
            PluginSourceDirectory.shared.removeAudioSource(source)
        }
        guard sourceState == .enabled else {
            adapter.removeDescriptors()
            GoCoMusicKitHooks.notifyLibraryChanged()
            return
        }
        let foreign = registration.value("playback.audio@1", "foreignSongs")?.bool == true
        let sourceOnly = registration.capabilities.keys.allSatisfy {
            $0 == "playback.audio@1" || $0 == "lyrics@1" || $0.hasPrefix("x.")
        }
        guard !provider.isBuiltIn, !foreign, !sourceOnly else {
            adapter.removeDescriptors()
            GoCoMusicKitHooks.notifyLibraryChanged()
            return
        }
        adapter.publishDescriptor()
        GoCoMusicKitHooks.notifyLibraryChanged()
    }

    public var foreignAudioSources: [any UnblockSource] {
        adapters.values.sorted { $0.provider.rawValue < $1.provider.rawValue }.compactMap { adapter in
            guard state(of: adapter.provider.rawValue) != .disabled,
                  adapter.has("playback.audio@1", "getAudioSource") else { return nil }
            return PluginAudioSource(adapter: adapter)
        }
    }

    private func record(_ message: String, level: String, plugin id: String) {
        let message = GoCoLogRedactor.redact(String(message.prefix(4000)))
        let entry = LogEntry(date: Date(), level: level, message: String(message.prefix(2000)))
        var entries = logs[id] ?? []
        entries.append(entry)
        if entries.count > 100 { entries.removeFirst(entries.count - 100) }
        logs[id] = entries
        let name = plugin(id)?.manifest.name.localized ?? id
        switch level {
        case "error": GoCoRunLog.error(.plugin, "\(name)：\(message.prefix(500))")
        case "warn": GoCoRunLog.warning(.plugin, "\(name)：\(message.prefix(500))")
        default: break
        }
    }

    // MARK: States

    public func setState(_ state: PluginSourceState, for source: String) {
        if state != .disabled && !canUsePlugins {
            SponsorEntitlementManager.shared.requestGateUI(.plugins)
            return
        }
        guard let plugin = owner(ofSource: source), plugin.isApproved, self.state(of: source) != state else { return }
        if state == .disabled { removeSource(source) } else { adapters[source]?.invalidate() }
        states[source] = state
        if !plugin.isDevelopment { save() }
        trackPluginAction(
            action: "state_change",
            pluginID: plugin.id,
            pluginVersion: plugin.manifest.version,
            origin: plugin.origin,
            pluginState: state.rawValue,
            outcome: "success"
        )
        if state == .disabled, !isInUse(plugin) {
            stop(plugin.id)
            return
        }
        if runtimes[plugin.id] == nil {
            start(plugin.id)
        } else if let runtime = runtimes[plugin.id],
                  let registration = runtime.sourceRegistrations[source] {
            registered(source, registration, plugin: plugin.id)
        }
    }

    @discardableResult
    public func approve(_ id: String, legacy: [String]) -> Task<Void, Never>? {
        guard canUsePlugins else {
            SponsorEntitlementManager.shared.requestGateUI(.plugins)
            return nil
        }
        guard let index = plugins.firstIndex(where: { $0.id == id && !$0.isDevelopment }) else { return nil }
        plugins[index].approvedDigest = plugins[index].digest
        plugins[index].legacyGrants = legacy.filter { plugins[index].manifest.legacy?[$0] != nil }
        for source in plugins[index].manifest.sources where states[source.id] == nil {
            states[source.id] = .enabled
        }
        save()
        return restart(id)
    }

    // MARK: Installing

    public nonisolated func stage(_ data: Data, origin: InstalledPlugin.Origin, expectedSHA256: String? = nil) async throws -> StagedPlugin {
        if let expectedSHA256, !expectedSHA256.isEmpty {
            guard Data(SHA256.hash(data: data)).hexString == expectedSHA256.lowercased() else { throw InstallError.digestMismatch }
        }
        let directory = PluginDirectories.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try PluginArchive.extract(data, to: directory)
            return try await stage(directory: directory, origin: origin)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    nonisolated func stage(directory: URL, origin: InstalledPlugin.Origin) async throws -> StagedPlugin {
        let manifestData = try Data(contentsOf: directory.appendingPathComponent("plugin.json"))
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: manifestData)
        try manifest.validate()
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(manifest.main).path) else {
            throw InstallError.missingMain
        }
        let digest = try PluginArchive.digest(of: directory)
        let signature = PluginArchive.signature(in: directory)
        if FileManager.default.fileExists(atPath: directory.appendingPathComponent(PluginArchive.signatureFile).path),
           signature?.verifies(digest: digest) != true { throw InstallError.signatureMismatch }
        return try await MainActor.run {
            for source in manifest.sources {
                let provider = MusicProvider(rawValue: source.id)
                if provider?.isBuiltIn == true { throw InstallError.builtInSource(source.id) }
                if let other = owner(ofSource: source.id), other.id != manifest.id {
                    throw InstallError.sourceTaken(source.id, by: other.id)
                }
            }
            let replacing = plugin(manifest.id)
            if replacing?.isDevelopment == true { throw InstallError.packageMismatch }
            if let pinned = replacing?.pinnedKey, signature?.publicKey != pinned { throw InstallError.signatureMismatch }
            return StagedPlugin(manifest: manifest, directory: directory, digest: digest, origin: origin,
                                signature: signature, replacing: replacing)
        }
    }

    @discardableResult
    public func install(_ staged: StagedPlugin) throws -> InstalledPlugin {
        guard canUsePlugins else {
            SponsorEntitlementManager.shared.requestGateUI(.plugins)
            throw InstallError.sponsorRequired("安装插件需要赞助权益")
        }
        let id = staged.manifest.id
        let action = staged.replacing != nil ? "update" : "install"
        let previousVersion = staged.replacing?.manifest.version
        do {
            if case .development = staged.origin { throw InstallError.packageMismatch }
            guard plugin(id) == staged.replacing else { throw InstallError.packageMismatch }
            for source in staged.manifest.sources {
                if let other = owner(ofSource: source.id), other.id != id {
                    throw InstallError.sourceTaken(source.id, by: other.id)
                }
            }
            guard try PluginArchive.digest(of: staged.directory) == staged.digest else { throw InstallError.digestMismatch }
            let target = PluginDirectories.package(id)
            let files = FileManager.default
            try files.createDirectory(at: PluginDirectories.packages, withIntermediateDirectories: true)
            let running = runtimes[id] != nil
            let sources = Set(staged.manifest.sources.map(\.id))
            let sameIdentity = staged.replacing?.digest == staged.digest
                || (staged.signature != nil && staged.signature?.publicKey == staged.replacing?.pinnedKey)
            if staged.replacing != nil { stop(id) }
            do {
                if files.fileExists(atPath: target.path) {
                    _ = try files.replaceItemAt(target, withItemAt: staged.directory)
                } else {
                    try files.moveItem(at: staged.directory, to: target)
                }
            } catch {
                if running { start(id) }
                throw error
            }
            if let old = staged.replacing {
                for source in old.manifest.sources where !sources.contains(source.id) { states[source.id] = nil }
                if !sameIdentity { eraseStorage(old) }
                do {
                    try MusicAccountManager.shared.removePluginAccounts(pluginID: id, keepingSources: sameIdentity ? sources : [])
                } catch {
                    record(error.localizedDescription, level: "error", plugin: id)
                }
            }
            let installed = InstalledPlugin(
                manifest: staged.manifest,
                digest: staged.digest,
                origin: staged.origin,
                installedAt: Date(),
                pinnedKey: staged.replacing?.pinnedKey ?? staged.signature?.publicKey,
                approvedDigest: staged.replacing?.approvedDigest,
                legacyGrants: staged.replacing?.legacyGrants ?? [],
                signedBy: staged.signature?.publicKey
            )
            plugins.removeAll { $0.id == id }
            plugins.append(installed)
            plugins.sort { $0.manifest.name.localized.localizedStandardCompare($1.manifest.name.localized) == .orderedAscending }
            if let synced = staged.syncedStates {
                for source in installed.manifest.sources { states[source.id] = synced[source.id] }
            }
            updates[id] = nil
            save()
            trackPluginAction(
                action: action,
                pluginID: installed.id,
                pluginVersion: installed.manifest.version,
                previousVersion: previousVersion,
                origin: installed.origin,
                pluginState: aggregatePluginState(for: installed),
                outcome: "success"
            )
            if installed.isApproved, isInUse(installed) { start(id) }
            return installed
        } catch {
            trackPluginAction(
                action: action,
                pluginID: id,
                pluginVersion: staged.manifest.version,
                previousVersion: previousVersion,
                origin: staged.origin,
                outcome: "failed",
                errorCategory: Self.classifyInstallError(error)
            )
            throw error
        }
    }

    public func discard(_ staged: StagedPlugin) {
        try? FileManager.default.removeItem(at: staged.directory)
    }

    public func stage(fileAt url: URL) async throws -> StagedPlugin {
        guard canUsePlugins else {
            SponsorEntitlementManager.shared.requestGateUI(.plugins)
            throw InstallError.sponsorRequired("导入插件需要赞助权益")
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        guard values.isDirectory != true else { throw PluginArchive.Failure.notZip }
        guard (values.fileSize ?? 0) <= PluginArchive.sizeLimit else { throw PluginArchive.Failure.tooLarge }
        return try await stage(try Data(contentsOf: url), origin: .file(url.lastPathComponent))
    }

    public func stage(entry: PluginIndex.Entry, index: String?) async throws -> StagedPlugin {
        let staged = try await stage(remote: entry.url, expectedSHA256: entry.sha256, index: index)
        guard staged.manifest.id == entry.id, staged.manifest.version == entry.version else {
            discard(staged)
            throw InstallError.packageMismatch
        }
        return staged
    }

    public func stage(remote address: String, expectedSHA256: String? = nil, index: String? = nil) async throws -> StagedPlugin {
        guard canUsePlugins else {
            SponsorEntitlementManager.shared.requestGateUI(.plugins)
            throw InstallError.sponsorRequired("下载插件需要赞助权益")
        }
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https" else {
            throw InstallError.download("只支持 https 地址")
        }
        let data = try await Self.download(url)
        let trimmedIndex = index?.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin: InstalledPlugin.Origin = trimmedIndex.map { name in
            let isBuiltInCatalog = TelemetryPluginOriginHelper.isOfficialIndexURL(name)
                || name == builtInIndex.name
                || name == PluginIndex.builtInDefaultName
                || builtInIndex.entries.contains(where: { $0.url == address })
            return .index(index: name, url: isBuiltInCatalog ? PluginIndex.builtInURLString : address)
        } ?? .url(address)
        return try await stage(data, origin: origin, expectedSHA256: expectedSHA256)
    }

    private nonisolated static func download(_ url: URL) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        if SponsorConfig.isBuiltInPluginFeedHost(url),
           let authorization = await SponsorEntitlementManager.shared.authorizationHeaderForPluginFeed(url) {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        guard response.url?.scheme == "https", let http = response as? HTTPURLResponse else {
            throw InstallError.download("HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        if (http.statusCode == 401 || http.statusCode == 403),
           SponsorConfig.isBuiltInPluginFeedHost(url) {
            let message = http.statusCode == 401
                ? "访问内置插件包需要有效的赞助权益（HTTP 401）"
                : "赞助权益已过期或无效，无法下载内置插件包（HTTP 403）"
            throw InstallError.sponsorRequired(message)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw InstallError.download("HTTP \(http.statusCode)")
        }
        guard data.count <= PluginArchive.sizeLimit else { throw PluginArchive.Failure.tooLarge }
        return data
    }

    public func uninstall(_ id: String) {
        guard let plugin = plugin(id), !plugin.isDevelopment else { return }
        guard clearData(id, restarting: false) else {
            trackPluginAction(
                action: "uninstall",
                pluginID: plugin.id,
                pluginVersion: plugin.manifest.version,
                origin: plugin.origin,
                outcome: "failed",
                errorCategory: "storage"
            )
            return
        }
        updates[id] = nil
        crashedPlugins.remove(id)
        for source in plugin.manifest.sources { states[source.id] = nil }
        plugins.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: PluginDirectories.package(id))
        logs[id] = nil
        statuses[id] = nil
        save(removed: id)
        trackPluginAction(
            action: "uninstall",
            pluginID: plugin.id,
            pluginVersion: plugin.manifest.version,
            origin: plugin.origin,
            outcome: "success"
        )
    }

    private func aggregatePluginState(for plugin: InstalledPlugin) -> String {
        let sourceStates = plugin.manifest.sources.map { state(of: $0.id) }
        if sourceStates.contains(.enabled) { return PluginSourceState.enabled.rawValue }
        if sourceStates.contains(.matchOnly) { return PluginSourceState.matchOnly.rawValue }
        return PluginSourceState.disabled.rawValue
    }

    private func trackPluginAction(
        action: String,
        pluginID: String,
        pluginVersion: String,
        previousVersion: String? = nil,
        origin: InstalledPlugin.Origin,
        pluginState: String? = nil,
        outcome: String,
        errorCategory: String? = nil
    ) {
        var properties: [String: TelemetryValue] = [
            "action": .string(action),
            "plugin_id": .string(pluginID),
            "plugin_version": .string(pluginVersion),
            "plugin_origin": .string(TelemetryPluginOriginHelper.origin(for: origin)),
            "outcome": .string(outcome),
        ]
        if let previousVersion, !previousVersion.isEmpty {
            properties["previous_version"] = .string(previousVersion)
        }
        if let pluginState, !pluginState.isEmpty {
            properties["plugin_state"] = .string(pluginState)
        }
        if let errorCategory, !errorCategory.isEmpty {
            properties["error_category"] = .string(errorCategory)
        }
        TelemetryManager.shared.track(.pluginAction, properties: properties)
    }

    private static func classifyInstallError(_ error: Error) -> String {
        if let installError = error as? InstallError {
            switch installError {
            case .missingMain: return "missing_main"
            case .sourceTaken: return "source_taken"
            case .builtInSource: return "built_in_source"
            case .signatureMismatch: return "signature_mismatch"
            case .digestMismatch: return "digest_mismatch"
            case .packageMismatch: return "package_mismatch"
            case .download: return "network"
            case .notFound: return "not_found"
            case .sponsorRequired: return "sponsor_required"
            }
        }
        return "other"
    }

    private func eraseStorage(_ plugin: InstalledPlugin) {
        QMCAudio.clear(pluginID: plugin.id)
        PluginSecrets(pluginID: plugin.id, slots: plugin.manifest.secrets ?? [], legacyKeys: []).clear()
        try? FileManager.default.removeItem(at: PluginDirectories.data.appendingPathComponent(plugin.id, isDirectory: true))
        logs[plugin.id] = nil
    }

    @discardableResult
    public func clearData(_ id: String, restarting: Bool = true) -> Bool {
        guard let plugin = plugin(id) else { return false }
        do {
            try MusicAccountManager.shared.removePluginAccounts(pluginID: id)
        } catch {
            record(error.localizedDescription, level: "error", plugin: id)
            return false
        }
        let running = runtimes[id] != nil
        stop(id)
        eraseStorage(plugin)
        if restarting, running { start(id) }
        return true
    }

    // MARK: Indexes and updates

    public func addIndex(_ address: String) async throws {
        guard canUsePlugins else {
            SponsorEntitlementManager.shared.requestGateUI(.plugins)
            throw InstallError.sponsorRequired("访问内置插件源需要赞助权益")
        }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == PluginIndex.builtInURLString else {
            throw InstallError.download("仅支持内置插件源")
        }
        await refreshIndexes()
        if let indexError {
            throw InstallError.download(indexError)
        }
    }

    public func removeIndex(_ url: String) {
        guard url != PluginIndex.builtInURLString else { return }
        indexes.removeAll { $0.url == url }
        save(removed: PluginCloudCatalog.indexID(url))
        refreshUpdates()
    }

    func restoreCloudIndex(_ url: URL) {
        guard url.absoluteString == PluginIndex.builtInURLString else { return }
        guard !indexes.contains(where: { $0.url == PluginIndex.builtInURLString }) else { return }
        indexes = [.builtInPlaceholder]
        save()
    }

    func restoreCloudStates(_ values: [String: PluginSourceState], for plugin: InstalledPlugin) {
        let changes = plugin.manifest.sources.filter { states[$0.id] != values[$0.id] }
        guard !changes.isEmpty else { return }
        for source in changes { states[source.id] = values[source.id] }
        save()
        if plugin.isApproved && !crashedPlugins.contains(plugin.id) { restart(plugin.id) }
    }

    public func refreshIndexes() async {
        guard canUsePlugins else {
            indexError = "浏览或刷新插件源需要赞助权益"
            SponsorEntitlementManager.shared.requestGateUI(.plugins)
            return
        }
        guard !isRefreshingIndex else { return }
        isRefreshingIndex = true
        defer { isRefreshingIndex = false }
        do {
            let fresh = try await PluginIndex.fetchBuiltIn()
            indexes = [fresh]
            indexError = nil
            save()
            refreshUpdates()
        } catch {
            indexError = error.localizedDescription
        }
    }

    func refreshCloudIndexes(_ addresses: Set<String>) async {
        guard addresses.contains(PluginIndex.builtInURLString) else { return }
        await refreshIndexes()
    }

    public func installFromBuiltInFeed(pluginID: String) async throws -> InstalledPlugin {
        guard canUsePlugins else {
            SponsorEntitlementManager.shared.requestGateUI(.plugins)
            throw InstallError.sponsorRequired("安装内置插件需要赞助权益")
        }
        await bootstrap()
        var feed = builtInIndex
        var entry = feed.entries.first(where: { $0.id == pluginID })
        if entry == nil {
            await refreshIndexes()
            feed = builtInIndex
            entry = feed.entries.first(where: { $0.id == pluginID })
        }
        guard let entry else {
            throw InstallError.notFound
        }
        let staged = try await stage(entry: entry, index: feed.name)
        let installed: InstalledPlugin
        do {
            installed = try install(staged)
        } catch {
            discard(staged)
            throw error
        }
        if let startTask = approve(installed.id, legacy: []) {
            await startTask.value
        }
        return installed
    }

    public func refreshUpdates() {
        var found: [String: PluginIndex.Entry] = [:]
        for plugin in plugins where !plugin.isDevelopment {
            let installed = SemanticVersion(plugin.manifest.version)
            for index in indexes {
                guard let entry = index.entries.first(where: { $0.id == plugin.id }),
                      let offered = SemanticVersion(entry.version), let installed, offered > installed else { continue }
                if let current = found[plugin.id], let currentVersion = SemanticVersion(current.version), currentVersion >= offered { continue }
                found[plugin.id] = entry
            }
        }
        updates = found
    }

    public func checkUpdateURLs() async {
        guard canUsePlugins else { return }
        struct Offer: Decodable { var version: String; var url: String; var sha256: String? }
        for plugin in plugins where !plugin.isDevelopment && updates[plugin.id] == nil {
            guard let address = plugin.manifest.updateURL, let url = URL(string: address), url.scheme == "https",
                  let data = try? await Self.download(url), let offer = try? JSONDecoder().decode(Offer.self, from: data),
                  let offered = SemanticVersion(offer.version), let installed = SemanticVersion(plugin.manifest.version),
                  offered > installed else { continue }
            updates[plugin.id] = .init(id: plugin.id, name: plugin.manifest.name.localized, version: offer.version,
                                       url: offer.url, sha256: offer.sha256)
        }
    }
}
#endif
