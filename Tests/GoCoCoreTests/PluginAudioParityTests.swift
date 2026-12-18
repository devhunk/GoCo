#if canImport(JavaScriptCore)
import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Plugin audio parity")
struct PluginAudioParityTests {
    @Test func normalizesPluginBitrateUnits() {
        #expect(PluginPlatformAdapter.bitrate(["bitrate": 320]) == 320_000)
        #expect(PluginPlatformAdapter.bitrate(["bitrate": 1411]) == 1_411_000)
        #expect(PluginPlatformAdapter.bitrate(["bitrate": 128000]) == 128_000)
        #expect(PluginPlatformAdapter.bitrate(["bitrate": 0]) == nil)
    }

    @Test @MainActor func foreignSongIncludesPlatformHandleAndData() throws {
        let provider = try #require(MusicProvider(rawValue: "fixture-catalog"))
        let song = try #require(PluginModels.song([
            "id": "handle-42", "title": "Example", "artists": ["Artist"], "album": "Album",
            "data": ["albumId": "a42", "nested": ["track": 2]]
        ], provider: provider))
        let track = Track(id: -1, song: song, artists: [ArtistRef(id: 0, name: "Artist")],
                          album: AlbumRef(id: 0, name: "Album", picUrl: nil))
        let result = PluginPlatformAdapter.foreignSong(UnblockQuery(track: track))
        #expect(result["source"]?.string == provider.rawValue)
        #expect(result["id"]?.string == "handle-42")
        #expect(result["songId"]?.double == Double(song.id))
        #expect(result["data"]?["albumId"]?.string == "a42")
        #expect(result["data"]?["nested"]?["track"]?.int == 2)
        #expect(result["data"]?["_id"] == nil)
    }

    @Test @MainActor func matchedTiersRespectRestrictionsAndCachePerSession() async throws {
        let id = UUID().uuidString.lowercased()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data("""
        {
          "coda":1, "id":"\(id)", "version":"1.0.0", "name":"Audio", "main":"index.js",
          "sources":[{"id":"audio-fixture","name":"Audio","requires":["playback.audio@1","search@1"]}]
        }
        """.utf8))
        try """
        module.exports.activate = function(coda) {
          let requests = 0;
          coda.sources.register({
            id: 'audio-fixture',
            async getAvailability() { return true; },
            capabilities: {
              'search@1': {
                async searchSongs() { return {items:[{id:'result-' + (++requests), title:'Example',
                  artists:[{name:'Artist'}], album:'Album', durationMs:180000}]}; }
              },
              'playback.audio@1': {
                wholeFile:true, namesOwnTiers:true,
                async qualityOptions(song) {
                  return [{quality:'sky',title:'空间',restriction:'需会员'},
                          {quality:'lossless',title:'自定义',actual:'exhigh'},
                          {quality:'standard',title:song.id}];
                },
                async getAudioSource(song) {
                  return {url:'https://example.invalid/' + song.id, quality:'exhigh', bitrate:320};
                }
              }
            }
          });
        };
        """.write(to: root.appendingPathComponent(manifest.main), atomically: true, encoding: .utf8)
        let runtime = PluginRuntime(manifest: manifest, directory: root, dataDirectory: root, legacyKeys: [])
        defer { runtime.stop() }
        try await runtime.start()
        let source = try #require(manifest.sources.first)
        let adapter = PluginPlatformAdapter(pluginID: id, runtime: runtime, source: source)
        let registration = try #require(runtime.sourceRegistrations[source.id])
        adapter.update(registration, source: source)
        #expect(await adapter.isAudioAvailable())
        #expect(adapter.fetchesWholeFile)
        let query = UnblockQuery(origin: .netease, title: "Example", artists: ["Artist"], album: "Album", durationMS: 180000)
        let tiers = AudioQualityOption.unified(try await adapter.unblockQualityOptions(query))
        #expect(tiers.map(\.quality) == [.sky, .lossless, .standard])
        #expect(tiers.first?.isPlayable == false)
        #expect(tiers.first?.restriction == "需会员")
        #expect(tiers.first(where: { $0.isPlayable })?.servedQuality == .exhigh)
        #expect(tiers.last?.title == "result-1")
        let stream = try await adapter.resolveUnblock(query, quality: .lossless)
        #expect(stream?.url.lastPathComponent == "result-1")
        #expect(stream?.bitrate == 320_000)
        await adapter.logout()
        let next = try await adapter.resolveUnblock(query, quality: .standard)
        #expect(next?.url.lastPathComponent == "result-2")
        adapter.invalidate()
        #expect(await adapter.isAudioAvailable() == false)
    }

    @Test @MainActor func wholeFilePluginsUseExtendedUnblockTimeout() async throws {
        func makeAdapter(id: String, wholeFile: Bool) async throws -> (PluginRuntime, PluginPlatformAdapter, URL) {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data("""
            {
              "coda":1, "id":"\(id)", "version":"1.0.0", "name":"Timeout", "main":"index.js",
              "sources":[{"id":"\(id)","name":"Timeout","requires":["playback.audio@1"]}]
            }
            """.utf8))
            try """
            module.exports.activate = function(coda) {
              coda.sources.register({
                id: '\(id)',
                capabilities: {
                  'playback.audio@1': {
                    wholeFile: \(wholeFile ? "true" : "false"),
                    async getAudioSource() { return {url:'https://example.invalid/a.mp3'}; }
                  }
                }
              });
            };
            """.write(to: root.appendingPathComponent(manifest.main), atomically: true, encoding: .utf8)
            let runtime = PluginRuntime(manifest: manifest, directory: root, dataDirectory: root, legacyKeys: [])
            try await runtime.start()
            let source = try #require(manifest.sources.first)
            let adapter = PluginPlatformAdapter(pluginID: id, runtime: runtime, source: source)
            adapter.update(try #require(runtime.sourceRegistrations[source.id]), source: source)
            return (runtime, adapter, root)
        }

        let (rt1, wholeAdapter, dir1) = try await makeAdapter(id: "whole-\(UUID().uuidString.lowercased())", wholeFile: true)
        defer { rt1.stop(); try? FileManager.default.removeItem(at: dir1) }
        let (rt2, streamAdapter, dir2) = try await makeAdapter(id: "stream-\(UUID().uuidString.lowercased())", wholeFile: false)
        defer { rt2.stop(); try? FileManager.default.removeItem(at: dir2) }

        #expect(await UnblockResolver.timeout(for: PluginAudioSource(adapter: wholeAdapter)) == UnblockResolver.qishuiTimeout)
        #expect(await UnblockResolver.timeout(for: PluginAudioSource(adapter: streamAdapter)) == UnblockResolver.sourceTimeout)
    }
}
#endif
