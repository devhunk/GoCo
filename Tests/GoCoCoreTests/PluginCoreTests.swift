import AVFoundation
import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Plugin core")
struct PluginCoreTests {
    @Test func dynamicProviderAndSongSourceRoundTrip() throws {
        let provider = try #require(MusicProvider(rawValue: "fixture.plugin"))
        #expect(provider.rawValue == "fixture.plugin")
        #expect(!provider.isBuiltIn)
        #expect(MusicProvider(rawValue: "") == nil)
        #expect(MusicProvider(rawValue: "Fixture") == nil)
        #expect(MusicProvider.builtIn.isEmpty)
        #expect(MusicProvider.legacy.contains(.netease))

        let encoded = try JSONEncoder().encode(provider)
        #expect(String(decoding: encoded, as: UTF8.self) == "\"fixture.plugin\"")
        let decodedProvider = try JSONDecoder().decode(MusicProvider.self, from: encoded)
        #expect(decodedProvider == provider)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(MusicProvider.self, from: Data("\"Bad\"".utf8))
        }

        let source = try #require(ProviderSongSource(rawValue: "fixture.plugin"))
        #expect(source == ProviderSongSource(provider: provider))
        #expect(!source.isBuiltIn)
        let sourceData = try JSONEncoder().encode(source)
        let decodedSource = try JSONDecoder().decode(ProviderSongSource.self, from: sourceData)
        #expect(decodedSource == source)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(ProviderSongSource.self, from: Data("\"Bad\"".utf8))
        }

        let legacy = try JSONDecoder().decode(
            ProviderSong.self,
            from: Data(#"{"id":7,"name":"Legacy","source":"netease"}"#.utf8)
        )
        #expect(legacy.source == .netease)
        #expect(legacy.pluginData == nil)
    }

    @Test func manifestValidatesAndMatchesHosts() throws {
        let manifest = fixtureManifest()
        try manifest.validate(hostVersion: "1.0.0")
        #expect(manifest.allows(permission: "net"))
        #expect(!manifest.allows(permission: "storage"))
        #expect(manifest.allows(host: "example.com"))
        #expect(manifest.allows(host: "sub.example.com"))
        #expect(manifest.allows(host: "CDN.FIXTURE.TEST"))
        #expect(!manifest.allows(host: "evil-example.com"))
        #expect(!manifest.allows(host: "unlisted.test"))

        #expect(throws: PluginManifest.Problem.self) {
            try fixtureManifest(id: "Bad_ID").validate(hostVersion: "1.0.0")
        }
        #expect(throws: PluginManifest.Problem.self) {
            try fixtureManifest(permissions: ["net", "camera"]).validate(hostVersion: "1.0.0")
        }
        #expect(throws: PluginManifest.Problem.self) {
            try fixtureManifest(requires: ["search@99"]).validate(hostVersion: "1.0.0")
        }
        #expect(throws: PluginManifest.Problem.self) {
            try fixtureManifest(host: ">=9.0.0").validate(hostVersion: "1.0.0")
        }
    }

    @Test func archiveDigestIgnoresSignatureAndHiddenFiles() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("{}".utf8).write(to: directory.appendingPathComponent("plugin.json"))
        try Data("one".utf8).write(to: directory.appendingPathComponent("index.js"))

        let first = try PluginArchive.digest(of: directory)
        try Data("signature".utf8).write(to: directory.appendingPathComponent("coda.sig.json"))
        try Data("metadata".utf8).write(to: directory.appendingPathComponent(".DS_Store"))
        let unchanged = try PluginArchive.digest(of: directory)
        #expect(unchanged == first)

        try Data("two".utf8).write(to: directory.appendingPathComponent("index.js"))
        let changed = try PluginArchive.digest(of: directory)
        #expect(changed != first)
    }

    @Test func archiveExtractsPackageAndRejectsUnsafePaths() throws {
        let package = storedZip([
            ("fixture/plugin.json", Data("{}".utf8)),
            ("fixture/index.js", Data("activate();".utf8)),
        ])
        let output = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        try PluginArchive.extract(package, to: output)
        #expect(FileManager.default.fileExists(atPath: output.appendingPathComponent("plugin.json").path))
        let script = try Data(contentsOf: output.appendingPathComponent("index.js"))
        #expect(script == Data("activate();".utf8))

        #expect(throws: PluginArchive.Failure.self) {
            try PluginArchive.extract(Data("not a zip".utf8), to: temporaryDirectory())
        }
        let unsafe = storedZip([("../escape.txt", Data("x".utf8))])
        #expect(throws: PluginArchive.Failure.self) {
            try PluginArchive.extract(unsafe, to: temporaryDirectory())
        }
        let writeTarget = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: writeTarget) }
        #expect(throws: PluginArchive.Failure.self) {
            try PluginArchive.write(["../escape.txt": Data("x".utf8)], to: writeTarget)
        }
    }

    @Test func modelsPreservePluginDataAndMapLyrics() throws {
        let provider = try #require(MusicProvider(rawValue: "fixture.plugin"))
        let songValue: JSONValue = [
            "id": "song-1",
            "title": "Fixture Song",
            "artists": [["id": "artist-1", "name": "Fixture Artist"]],
            "album": ["id": "album-1", "name": "Fixture Album"],
            "durationMs": 123_000,
            "coverUrl": "https://cdn.example.com/cover.jpg",
            "data": ["token": "fixture-token", "nested": ["rank": 3]],
        ]
        let song = try #require(PluginModels.song(songValue, provider: provider))
        #expect(song.source == ProviderSongSource(provider: provider))
        #expect(song.id == PlatformMusicAPI.identifier(provider: provider, kind: "song", value: "song-1"))
        #expect(song.pluginData?["_id"]?.string == "song-1")
        #expect(song.pluginData?["token"]?.string == "fixture-token")
        #expect(song.pluginData?["nested"]?["rank"]?.int == 3)
        #expect(song.album == "Fixture Album")
        #expect(song.artists == "Fixture Artist")

        let roundTripped = PluginModels.json(song)
        #expect(roundTripped["id"]?.string == "song-1")
        #expect(roundTripped["data"]?["token"]?.string == "fixture-token")

        let playlistValue: JSONValue = [
            "id": "playlist-1",
            "title": "Fixture Playlist",
            "type": "radio",
            "isLiked": true,
            "trackCount": 2,
            "data": ["cursor": "next"],
        ]
        let playlist = try #require(PluginModels.playlist(playlistValue, provider: provider))
        #expect(playlist.id == PlatformMusicAPI.identifier(provider: provider, kind: "radio", value: "playlist-1"))
        #expect(playlist.pluginData?["_kind"]?.string == "radio")
        #expect(playlist.pluginData?["_liked"]?.bool == true)
        #expect(playlist.pluginData?["cursor"]?.string == "next")
        #expect(PluginModels.json(playlist)["id"]?.string == "playlist-1")

        let lyrics = try PluginModels.lyrics([
            "lrc": "[00:00.00]Hello",
            "translation": "[00:00.00]你好",
            "yrc": "[0,1000](0,1000,0)Hello",
        ])
        #expect(lyrics.lrc?.lyric == "[00:00.00]Hello")
        #expect(lyrics.tlyric?.lyric == "[00:00.00]你好")
        #expect(lyrics.yrc?.lyric == "[0,1000](0,1000,0)Hello")

        let instrumental = try PluginModels.lyrics(["instrumental": true])
        #expect(instrumental.pureMusic == true)
    }

    @Test func packageChecksRejectUntrustedInputs() async throws {
        for path in [".hidden.js", "scripts/../main.js", "/tmp/main.js", "dir/.private/main.js"] {
            var manifest = fixtureManifest()
            manifest.main = path
            #expect(throws: PluginManifest.Problem.self) { try manifest.validate() }
        }
        var manifest = fixtureManifest()
        manifest.locales = "../"
        #expect(throws: PluginManifest.Problem.self) { try manifest.validate() }
        #expect(PluginModels.url("file:///tmp/audio") == nil)
        #expect(JSONValue.number(1e100).int == nil)
        let script = ("index.js", Data("module.exports = {};".utf8))
        let manager = await PluginManager.shared
        let signed = storedZip([("plugin.json", try JSONEncoder().encode(fixtureManifest())), script,
                                ("coda.sig.json", Data("{}".utf8))])
        await #expect(throws: PluginManager.InstallError.self) {
            _ = try await manager.stage(signed, origin: .file("invalid.codaplugin"))
        }
        var legacyIDPlugin = fixtureManifest()
        legacyIDPlugin.sources[0].id = "qq"
        let legacyPackage = storedZip([("plugin.json", try JSONEncoder().encode(legacyIDPlugin)), script])
        let stagedLegacy = try await manager.stage(legacyPackage, origin: .file("legacy-qq.codaplugin"))
        #expect(stagedLegacy.manifest.sources.first?.id == "qq")
        try? FileManager.default.removeItem(at: stagedLegacy.directory)

        var reserved = fixtureManifest()
        reserved.sources[0].id = "local"
        let package = storedZip([("plugin.json", try JSONEncoder().encode(reserved)), script])
        await #expect(throws: PluginManifest.Problem.self) {
            _ = try await manager.stage(package, origin: .file("reserved.codaplugin"))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GOCO_PLUGIN_TEST_HOME"] != nil))
    @MainActor func installedPluginLifecycle() async throws {
        let home = try #require(ProcessInfo.processInfo.environment["GOCO_PLUGIN_TEST_HOME"])
        try #require(home.contains("/goco-plugin-isolated."))
        try #require(GoCoPaths.applicationSupport.path.hasPrefix(home + "/"))
        let manager = PluginManager.shared
        await manager.bootstrap()
        try #require(manager.plugins.isEmpty)
        let provider = try #require(MusicProvider(rawValue: "fixture"))
        var manifest = fixtureManifest(requires: ["search@1", "playback.audio@1", "lyrics@1"], permissions: [])
        let script = Data("""
        module.exports.activate = function(coda) {
          coda.sources.register({ id: 'fixture', capabilities: {
            'search@1': {
              async searchSongs(keyword) {
                return {items: [{id:'song-1',title:keyword,artists:[{name:'Artist'}],durationMs:30000,data:{handle:'one'}}]};
              },
              async suggestions() { return ['Demo', 'Demo']; }
            },
            'playback.audio@1': {
              async getAudioSource(song) { return {url:'https://example.org/' + song.data.handle + '.mp3'}; }
            },
            'lyrics@1': {
              async getLyrics(song) { return {lrc:'[00:00.00]' + song.title}; }
            }
          }});
        };
        """.utf8)
        func stage() async throws -> StagedPlugin {
            let package = storedZip([("plugin.json", try JSONEncoder().encode(manifest)), ("index.js", script)])
            return try await manager.stage(package, origin: .file("fixture.codaplugin"))
        }
        let staged = try await stage()
        let installed = try manager.install(staged)
        defer { manager.uninstall(installed.id) }
        manager.setState(.enabled, for: provider.rawValue)
        #expect(manager.adapter(for: provider) == nil)
        #expect(!MusicProvider.allCases.contains(provider))
        manager.approve(installed.id, legacy: [])
        for _ in 0..<200 where manager.status(of: installed.id) == .starting {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(manager.status(of: installed.id) == .running)
        #expect(MusicProvider.allCases.contains(provider))
        let results = try await MusicProviderContext.scope(provider) {
            try await NeteaseAPI.search("Demo", type: .songs)
        }
        let track = try #require(results.songs?.first)
        #expect(track.provider == provider)
        let watch = track.projectedForWatch()
        #expect(watch.platformSong?.pluginData?["handle"] == nil)
        #expect(watch.platformSong?.id == watch.id)
        #expect(watch.resolvedForCurrentDevice().id == track.id)
        PlatformMusicAPI.shared.restore(watch.resolvedForCurrentDevice())
        let songs = try await NeteaseAPI.songURL(ids: [track.id], level: "standard")
        #expect(songs.first?.url == "https://example.org/one.mp3")
        let lyrics = try await NeteaseAPI.lyric(id: track.id)
        #expect(lyrics.lrc?.lyric == "[00:00.00]Demo")
        let suggestions = try await SearchKeywords.load(provider: provider, keyword: "De")
        #expect(suggestions == ["Demo"])
        manager.setState(.matchOnly, for: provider.rawValue)
        #expect(!MusicProvider.allCases.contains(provider))
        #expect(manager.adapter(for: provider) == nil)
        #expect(manager.lyricAdapter(for: provider) != nil)
        #expect(PluginSourceDirectory.shared.audioSources.contains(provider.rawValue))
        let source = try #require(LyricsSource(rawValue: "plugin:fixture"))
        let selection = try await AlternativeLyricsAPI.resolve(track: track, source: source)
        #expect(selection.source == source)
        manager.setState(.disabled, for: provider.rawValue)
        #expect(manager.status(of: installed.id) == .stopped)
        #expect(manager.lyricAdapter(for: provider) == nil)
        #expect(!PluginSourceDirectory.shared.audioSources.contains(provider.rawValue))
        await #expect(throws: MusicProviderError.self) {
            _ = try await NeteaseAPI.songURL(ids: [track.id], level: "standard")
        }
        manifest.version = "1.1.0"
        let update = try await stage()
        let updated = try manager.install(update)
        #expect(!updated.isApproved)
        manager.approve(updated.id, legacy: [])
        #expect(manager.state(of: provider.rawValue) == .disabled)
        manager.uninstall(updated.id)
        #expect(manager.plugin(updated.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: PluginDirectories.package(updated.id).path))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GOCO_PREVIEW_PACKAGE"] != nil))
    @MainActor func previewPluginSearch() async throws {
        let home = try #require(ProcessInfo.processInfo.environment["GOCO_PLUGIN_TEST_HOME"])
        try #require(home.contains("/goco-plugin-isolated."))
        try #require(GoCoPaths.applicationSupport.path.hasPrefix(home + "/"))
        let path = try #require(ProcessInfo.processInfo.environment["GOCO_PREVIEW_PACKAGE"])
        let manager = PluginManager.shared
        await manager.bootstrap()
        try #require(manager.plugins.isEmpty)
        let staged = try await manager.stage(fileAt: URL(fileURLWithPath: path))
        defer { manager.discard(staged) }
        try #require(staged.manifest.id == "sample-previews")
        let installed = try manager.install(staged)
        defer { manager.uninstall(installed.id) }
        manager.approve(installed.id, legacy: [])
        for _ in 0..<200 where manager.status(of: installed.id) == .starting {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(manager.status(of: installed.id) == .running)
        let provider = try #require(MusicProvider(rawValue: "sample-previews"))
        let response = try await MusicProviderContext.scope(provider) {
            try await NeteaseAPI.search("Bach", type: .songs, limit: 10)
        }
        let song = try #require(response.songs?.first)
        let streams = try await NeteaseAPI.songURL(ids: [song.id], level: "standard")
        let stream = try #require(streams.first?.url)
        let url = try #require(song.playbackURL(stream))
        try #require(url.scheme == "https")
        let duration = try await AVURLAsset(url: url).load(.duration)
        #expect(duration.seconds > 0)
    }

    private func fixtureManifest(
        id: String = "fixture-plugin",
        requires: [String] = ["search@1"],
        permissions: [String]? = ["net"],
        hosts: [String]? = ["*.example.com", "cdn.fixture.test"],
        host: String? = ">=0.1.0"
    ) -> PluginManifest {
        PluginManifest(
            coda: 1,
            id: id,
            name: .init("Fixture Plugin"),
            version: "1.0.0",
            author: "Tests",
            description: nil,
            main: "index.js",
            host: host,
            locales: nil,
            assets: nil,
            permissions: permissions,
            hosts: hosts,
            secrets: [],
            sources: [
                .init(
                    id: "fixture",
                    name: .init("Fixture Source"),
                    shortName: nil,
                    mark: nil,
                    requires: requires,
                    enableNotice: nil
                ),
            ],
            legacy: nil,
            updateURL: nil,
            repository: nil,
            bugs: nil
        )
    }

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("GoCoPluginTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func storedZip(_ files: [(String, Data)]) -> Data {
        var local = Data()
        var central = Data()
        for (name, content) in files {
            let nameData = Data(name.utf8)
            let crc = PluginArchive.crc32(content)
            let offset = UInt32(local.count)

            local.append(le(0x0403_4b50 as UInt32))
            local.append(le(UInt16(20)))
            local.append(le(UInt16(0)))
            local.append(le(UInt16(0)))
            local.append(le(UInt16(0)))
            local.append(le(UInt16(0)))
            local.append(le(crc))
            local.append(le(UInt32(content.count)))
            local.append(le(UInt32(content.count)))
            local.append(le(UInt16(nameData.count)))
            local.append(le(UInt16(0)))
            local.append(nameData)
            local.append(content)

            central.append(le(0x0201_4b50 as UInt32))
            central.append(le(UInt16(20)))
            central.append(le(UInt16(20)))
            central.append(le(UInt16(0)))
            central.append(le(UInt16(0)))
            central.append(le(UInt16(0)))
            central.append(le(UInt16(0)))
            central.append(le(crc))
            central.append(le(UInt32(content.count)))
            central.append(le(UInt32(content.count)))
            central.append(le(UInt16(nameData.count)))
            central.append(le(UInt16(0)))
            central.append(le(UInt16(0)))
            central.append(le(UInt16(0)))
            central.append(le(UInt16(0)))
            central.append(le(UInt32(0)))
            central.append(le(offset))
            central.append(nameData)
        }

        let centralOffset = UInt32(local.count)
        var result = local
        result.append(central)
        result.append(le(0x0605_4b50 as UInt32))
        result.append(le(UInt16(0)))
        result.append(le(UInt16(0)))
        result.append(le(UInt16(files.count)))
        result.append(le(UInt16(files.count)))
        result.append(le(UInt32(central.count)))
        result.append(le(centralOffset))
        result.append(le(UInt16(0)))
        return result
    }

    private func le<T: FixedWidthInteger>(_ value: T) -> Data {
        var value = value.littleEndian
        return withUnsafeBytes(of: &value) { Data($0) }
    }
}
