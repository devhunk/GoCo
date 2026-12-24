#if canImport(JavaScriptCore)
import Foundation
import Testing
@testable import GoCoMusicKit

@MainActor
private final class MemoryPluginStore: PluginCloudTransport {
    var identity = "first"
    var catalog: Data?
    var assets: [String: Data] = [:]
    var revision = 0
    var conflict = true
    var reads = 0

    func pluginCloudAccount() async throws -> String {
        reads += 1
        return identity
    }

    func fetchPluginCatalog() async throws -> (data: Data, tag: String)? {
        catalog.map { ($0, String(revision)) }
    }

    func savePluginCatalog(_ data: Data, replacing tag: String?) async throws {
        if conflict {
            conflict = false
            catalog = try JSONEncoder().encode(PluginCloudCatalog(removed: ["old-plugin"]))
            revision += 1
            throw PluginCloudError.conflict
        }
        guard tag == (catalog == nil ? nil : String(revision)) else { throw PluginCloudError.conflict }
        catalog = data
        revision += 1
    }

    func fetchPluginPackage(_ digest: String) async throws -> Data {
        try #require(assets[digest])
    }

    func storePluginPackage(_ data: Data, digest: String) async throws { assets[digest] = data }
    func deletePluginPackage(_ digest: String) async throws { assets[digest] = nil }
}

@Suite("Plugin cloud integration")
struct PluginCloudIntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GOCO_PLUGIN_CLOUD_TEST"] != nil))
    @MainActor func cloudPackageRoundTrip() async throws {
        let home = try #require(ProcessInfo.processInfo.environment["GOCO_PLUGIN_TEST_HOME"])
        try #require(home.contains("/goco-plugin-isolated."))
        try #require(GoCoPaths.applicationSupport.path.hasPrefix(home + "/"))
        let package = try #require(ProcessInfo.processInfo.environment["GOCO_PLUGIN_CLOUD_TEST"])
        let manager = PluginManager.shared
        await manager.bootstrap()
        try #require(manager.plugins.isEmpty)
        let staged = try await manager.stage(fileAt: URL(fileURLWithPath: package))
        defer { manager.discard(staged) }
        try #require(staged.manifest.id == "sample-previews")
        let plugin = try manager.install(staged)
        let source = try #require(plugin.manifest.sources.first?.id)
        manager.approve(plugin.id, legacy: [])
        manager.setState(.matchOnly, for: source)
        defer { manager.uninstall(plugin.id) }
        let store = MemoryPluginStore()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sync = PluginCloudSync(manager: manager, transport: store, defaults: defaults)
        try await sync.synchronize()
        #expect(store.reads == 0)
        sync.setEnabled(true)
        defer { sync.setEnabled(false) }
        try await sync.synchronize()
        #expect(store.assets.count == 1)
        #expect(store.revision == 2)
        #expect(manager.indexes.map(\.url) == [PluginIndex.builtInURLString])
        let data = try #require(store.catalog)
        var remote = try PluginCloudCatalog.decode(data)
        #expect(remote.removed.contains("old-plugin"))
        let record = try #require(remote.packages[plugin.id])
        #expect(record.states[source] == .matchOnly)
        #expect(!String(decoding: data, as: UTF8.self).contains("approvedDigest"))
        let original = try #require(store.assets[record.asset])
        sync.setEnabled(false)
        manager.uninstall(plugin.id)
        try #require(manager.plugin(plugin.id) == nil)
        store.assets[record.asset] = Data([0, 1, 2])
        sync.setEnabled(true)
        await #expect(throws: PluginManager.InstallError.self) { try await sync.synchronize() }
        #expect(manager.plugin(plugin.id) == nil)
        store.assets[record.asset] = original
        try await sync.synchronize()
        let restored = try #require(manager.plugin(plugin.id))
        #expect(restored.digest == plugin.digest)
        #expect(!restored.isApproved)
        #expect(manager.status(of: plugin.id) == .stopped)
        #expect(manager.state(of: source) == .matchOnly)
        manager.approve(plugin.id, legacy: [])
        remote.packages[plugin.id]?.states[source] = .disabled
        store.catalog = try JSONEncoder().encode(remote)
        try await sync.synchronize()
        #expect(manager.state(of: source) == .disabled)
        #expect(manager.status(of: plugin.id) == .stopped)
        store.identity = "second"
        await #expect(throws: PluginCloudError.accountChanged) { try await sync.synchronize() }
        store.identity = "first"
        remote.packages[plugin.id] = nil
        remote.removed.insert(plugin.id)
        store.catalog = try JSONEncoder().encode(remote)
        try await sync.synchronize()
        try await sync.synchronize()
        #expect(manager.plugin(plugin.id) != nil)
        let pending = try #require(sync.pending.first)
        #expect(pending.version == nil)
        sync.keepLocal(pending)
        try await sync.synchronize()
        #expect(sync.pending.isEmpty)
        manager.uninstall(plugin.id)
        try await sync.synchronize()
        #expect(store.assets.isEmpty)
        let final = try #require(store.catalog)
        #expect(try PluginCloudCatalog.decode(final).removed.contains(plugin.id))
    }
}
#endif
