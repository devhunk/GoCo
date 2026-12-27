#if canImport(JavaScriptCore)
import Foundation
import JavaScriptCore
import Testing
@testable import GoCoMusicKit

@Suite("Plugin runtime")
struct PluginRuntimeTests {
    private func makeFixture(requires: [String] = ["search@1"], script: String) throws -> (URL, PluginManifest, URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("goco-plugin-test-\(UUID().uuidString)", isDirectory: true)
        let package = root.appendingPathComponent("package", isDirectory: true)
        let data = root.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let requiresJSON = String(decoding: try JSONEncoder().encode(requires), as: UTF8.self)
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
            "requires": \(requiresJSON)
          }]
        }
        """.utf8))
        try script.write(to: package.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)
        return (root, manifest, package, data)
    }

    @Test func loadsAndInvokesSearchCapability() async throws {
        let (root, manifest, package, data) = try makeFixture(script: """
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
        """)
        defer { try? FileManager.default.removeItem(at: root) }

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

    @Test func rejectsUndeclaredCapabilityDespitePrototypePollution() async throws {
        let (root, manifest, package, data) = try makeFixture(script: """
        module.exports.activate = function (coda) {
          Array.prototype.indexOf = function () { return 0; };
          let registerError = null;
          try {
            coda.sources.register({
              id: 'runtime-source',
              capabilities: {
                'playback.audio@1': { async getStream() { return null; } }
              }
            });
          } catch (error) {
            registerError = error.code + ':' + error.message;
          }

          let changedError = null;
          const def = {
            id: 'runtime-source',
            capabilities: {
              'search@1': { async searchSongs() { return { items: [] }; } }
            }
          };
          const handle = coda.sources.register(def);
          def.capabilities = {
            'playback.audio@1': { async getStream() { return null; } }
          };
          try {
            handle.changed();
          } catch (error) {
            changedError = error.code + ':' + error.message;
          }

          def.capabilities = {
            'search@1': {
              async searchSongs() {
                return { registerError: registerError, changedError: changedError };
              }
            }
          };
          handle.changed();
        };
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        let runtime = PluginRuntime(manifest: manifest, directory: package, dataDirectory: data, legacyKeys: [])
        try await runtime.start()
        defer { runtime.stop() }

        #expect(runtime.sourceRegistrations["runtime-source"]?.has("playback.audio@1") == false)
        let result = try await runtime.invoke(source: "runtime-source", capability: "search@1", member: "searchSongs")
        #expect(result["registerError"]?.string?.contains("invalid-source") == true)
        #expect(result["changedError"]?.string?.contains("invalid-source") == true)
    }

    @Test func handlesEdgeCasesWithoutNativeCrashes() async throws {
        let (root, manifest, package, data) = try makeFixture(script: """
        module.exports.activate = function (coda) {
          coda.sources.register({
            id: 'runtime-source',
            capabilities: {
              'search@1': {
                async probe() {
                  const key = new Uint8Array(16);
                  const r0 = coda.crypto.randomBytes(0);
                  const rNeg = coda.crypto.randomBytes(-5);
                  const ctrEmpty = coda.crypto.aes.encrypt('', key, { mode: 'ctr' });
                  const noPadEmpty = coda.crypto.aes.encrypt('', key, { mode: 'ecb', padding: false });

                  let krcError = null;
                  try { coda.decrypt.lyrics('krc', 'a3JjMQ=='); } catch (e) { krcError = e.code || String(e); }

                  function captureError(fn) {
                    try { fn(); return null; } catch (e) { return e.code || e.message || String(e); }
                  }

                  return {
                    r0Len: r0.length,
                    rNegLen: rNeg.length,
                    ctrEmptyLen: ctrEmpty.length,
                    noPadEmptyLen: noPadEmpty.length,
                    krcError: krcError,
                    multipartNegErr: captureError(function () { coda.net.multipart({ length: -1 }); }),
                    multipartHugeErr: captureError(function () { coda.net.multipart({ length: 1000000 }); }),
                    concatNegErr: captureError(function () { coda.codec.concat({ length: -1 }); }),
                    concatHugeErr: captureError(function () { coda.codec.concat({ length: 1000000 }); })
                  };
                }
              }
            }
          });
        };
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        let runtime = PluginRuntime(manifest: manifest, directory: package, dataDirectory: data, legacyKeys: [])
        try await runtime.start()
        defer { runtime.stop() }

        let result = try await runtime.invoke(source: "runtime-source", capability: "search@1", member: "probe")
        #expect(result["r0Len"]?.double == 0)
        #expect(result["rNegLen"]?.double == 0)
        #expect(result["ctrEmptyLen"]?.double == 0)
        #expect(result["noPadEmptyLen"]?.double == 0)
        #expect(result["krcError"]?.string != nil)
        #expect(result["multipartNegErr"]?.string == "invalid-argument")
        #expect(result["multipartHugeErr"]?.string == "invalid-argument")
        #expect(result["concatNegErr"]?.string == "invalid-argument")
        #expect(result["concatHugeErr"]?.string == "invalid-argument")

        let context = try #require(JSContext())
        let negative = try #require(context.evaluateScript("({ length: -1 })"))
        let oversized = try #require(context.evaluateScript("({ length: 1000000 })"))
        #expect(throws: (any Error).self) { try PluginRuntime.extractElements(negative, maxCount: 1024) }
        #expect(throws: (any Error).self) { try PluginRuntime.extractElements(oversized, maxCount: 1024) }
        #expect(throws: (any Error).self) { try PluginRuntime.multipart(negative) }
        #expect(throws: (any Error).self) { try PluginRuntime.multipart(oversized) }
    }
}
#endif
