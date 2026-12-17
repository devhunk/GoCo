#if DEBUG && canImport(JavaScriptCore)
import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Plugin development folders")
struct PluginDevelopmentTests {
    // Use the same isolated home as the install tests, with an empty dev subfolder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GOCO_PLUGIN_TEST_HOME"] != nil &&
                   ProcessInfo.processInfo.environment["GOCO_PLUGIN_DEV_DIR"] != nil))
    @MainActor func developmentDirectoryLifecycle() async throws {
        let environment = ProcessInfo.processInfo.environment
        let home = try #require(environment["GOCO_PLUGIN_TEST_HOME"])
        try #require(home.contains("/goco-plugin-isolated."))
        try #require(GoCoPaths.applicationSupport.path.hasPrefix(home + "/"))
        try #require(environment["GOCO_PLUGIN_DEV_DIR"] == home + "/dev")
        let root = URL(fileURLWithPath: home + "/dev", isDirectory: true)
        let files = FileManager.default
        try #require(!files.fileExists(atPath: root.path))
        let manager = PluginManager.shared

        func write(_ folder: URL, id: String, source: String, value: String = "one") throws {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let json = """
            {"coda":1,"id":"\(id)","name":"Demo","version":"1.0.0","main":"index.js",
             "sources":[{"id":"\(source)","name":"Demo","requires":["search@1"]}]}
            """
            let js = """
            module.exports.activate = function(coda) {
              coda.sources.register({ id: '\(source)', capabilities: {
                'search@1': { async searchSongs() { return {items: [{id:'1',title:'\(value)'}]}; } }
              }});
            };
            """
            try Data(json.utf8).write(to: folder.appendingPathComponent("plugin.json"))
            try Data(js.utf8).write(to: folder.appendingPathComponent("index.js"))
        }

        let package = root.deletingLastPathComponent().appendingPathComponent("existing")
        try write(package, id: "existing", source: "existing-source")
        let staged = try await manager.stage(directory: package, origin: .file("existing.codaplugin"))
        let installed = try manager.install(staged)
        defer { manager.uninstall(installed.id) }

        try write(root, id: "debug-root", source: "dev-source")
        try write(root.appendingPathComponent("child"), id: "debug-child", source: "child-source")
        try write(root.appendingPathComponent("duplicate"), id: installed.id, source: "other")
        try write(root.appendingPathComponent("duplicate-source"), id: "other", source: "existing-source")
        try write(root.appendingPathComponent("builtin"), id: "reserved", source: "qq")
        await manager.bootstrap()
        defer { manager.stop("debug-child"); manager.stop("debug-root") }

        #expect(manager.plugin(installed.id) == installed)
        #expect(Set(manager.plugins.map(\.id)) == ["existing", "debug-root", "debug-child"])
        #expect(manager.status(of: "debug-child") == .running)
        let plugin = try #require(manager.plugin("debug-root"))
        #expect(plugin.isDevelopment && plugin.isApproved && plugin.legacyKeys.isEmpty)
        #expect(manager.state(of: "dev-source") == .enabled)
        let provider = try #require(MusicProvider(rawValue: "dev-source"))
        let runtime = try #require(manager.runtime(for: provider))
        let first = try await runtime.invoke(source: provider.rawValue, capability: "search@1", member: "searchSongs")
        #expect(first["items"]?.array?.first?["title"]?.string == "one")
        try write(root, id: plugin.id, source: provider.rawValue, value: "two")
        manager.restart(plugin.id)
        for _ in 0..<200 where manager.status(of: plugin.id) == .starting {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(manager.status(of: plugin.id) == .running)
        let restarted = try #require(manager.runtime(for: provider))
        let second = try await restarted.invoke(source: provider.rawValue, capability: "search@1", member: "searchSongs")
        #expect(second["items"]?.array?.first?["title"]?.string == "two")
        #expect(manager.plugin(plugin.id)?.digest != plugin.digest)

        manager.setState(.disabled, for: provider.rawValue)
        manager.approve(installed.id, legacy: [])
        let registry = try Data(contentsOf: PluginDirectories.packages.appendingPathComponent("registry.json"))
        let text = String(decoding: registry, as: UTF8.self)
        #expect(!text.contains("debug-root") && !text.contains("dev-source") && !text.contains("child-source"))
        #expect(Set(PluginCloudCatalog.local(manager).packages.keys) == ["existing"])
        #expect(!files.fileExists(atPath: PluginDirectories.package(plugin.id).path))
    }
}
#endif
