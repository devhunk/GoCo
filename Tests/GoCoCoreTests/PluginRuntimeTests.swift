#if canImport(JavaScriptCore)
import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Plugin runtime")
struct PluginRuntimeTests {
    @Test func loadsAndInvokesSearchCapability() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("goco-plugin-test-\(UUID().uuidString)", isDirectory: true)
        let package = root.appendingPathComponent("package", isDirectory: true)
        let data = root.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data("""
        {
          "coda": 1,
          "id": "runtime-test",
          "name": "Runtime Test",
          "version": "1.0.0",
          "main": "index.js",
          "permissions": [],
          "hosts": [],
          "sources": [{
            "id": "runtime-source",
            "name": "Runtime Source",
            "requires": ["search@1"]
          }]
        }
        """.utf8))
        try """
        module.exports.activate = function (coda) {
          coda.sources.register({
            id: 'runtime-source',
            capabilities: {
              'search@1': {
                async searchSongs(keyword, limit, offset) {
                  return { items: [{ id: 's1', title: 'Song ' + keyword, artists: [{ name: 'Artist' }], album: 'Album', durationMs: 1234, data: { handle: 's1' } }] };
                }
              }
            }
          });
        };
        """.write(to: package.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)

        let runtime = PluginRuntime(manifest: manifest, directory: package, dataDirectory: data, legacyKeys: [])
        try await runtime.start()
        defer { runtime.stop() }

        let result = try await runtime.invoke(
            source: "runtime-source",
            capability: "search@1",
            member: "searchSongs",
            [.string("test"), .number(10), .number(0)]
        )
        let items = result["items"]?.array ?? []
        #expect(items.count == 1)
        #expect(items.first?["title"]?.string == "Song test")
        #expect(items.first?["data"]?["handle"]?.string == "s1")
    }
}
#endif
