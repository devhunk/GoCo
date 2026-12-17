#if canImport(JavaScriptCore)
import AVFoundation
import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("QMC plugin audio")
struct QMCAudioTests {
    private let ekey = "ETZbgKXK7xQ8va+71b/rypMvkJFPsIZ/CsUwHb41wMFERVBt71wRUe7fUN7VjjyV"
    private let wrapped = "UVFNdXNpYyBFbmNWMixLZXk6cK1WMq9P7V4hUqmdYpPNo6R8kgcfN08kXNKBq201e2UpDM80RbRO6J51EJSlCvZIp1sDyw9T7SfTgNxHmRM+c9xk3TSfVa5dv7mPi5CBcS5FBzP9INjXZi7WSLNDJ98I"

    @Test func knownKeysAndMapCipher() throws {
        let key = (0..<32).map { UInt8(truncatingIfNeeded: $0 * 37 + 17) }
        #expect(try QMCDecryptor.deriveKey(ekey) == key)
        #expect(try QMCDecryptor.deriveKey(wrapped) == key)
        let mask = try QMCDecryptor(ekey: ekey).decrypt(Data(count: 16), offset: 0)
        #expect(Array(mask) == [93, 231, 194, 44, 157, 162, 194, 113, 93, 113, 194, 162, 157, 44, 194, 231])
        #expect(throws: QMCDecryptor.Failure.self) { _ = try QMCDecryptor(ekey: "broken") }
        #expect(ContentDecryption.schemes["audio"]?.contains("qmc") == true)
        #expect(ContentDecryption.schemes["audio"]?.contains("qishui") == true)
    }

    @Test(arguments: [128, 512])
    func arbitraryOffsetsAcrossCipherBoundaries(keyLength: Int) throws {
        let key = (0..<keyLength).map { UInt8(truncatingIfNeeded: $0 * 37 + 17) }
        let cipher = try QMCDecryptor(key: key)
        let original = Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0) })
        let encrypted = cipher.decrypt(original, offset: 0)
        #expect(encrypted != original)
        for split in [1, 127, 128, 5119, 5120, 5121, 32_767, 32_768] {
            let restored = cipher.decrypt(Data(encrypted.suffix(from: split)), offset: split)
            #expect(restored == original.suffix(from: split))
        }
    }

    @Test(arguments: ["explicit", "QTag", "legacy"])
    func decryptsRealFLACAndOmitsKeyTrailer(style: String) async throws {
        let pluginID = UUID().uuidString
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(pluginID)
        defer {
            try? FileManager.default.removeItem(at: input)
            QMCAudio.clear(pluginID: pluginID)
        }
        let fixture = try #require(Bundle.module.url(forResource: "offline", withExtension: "flac", subdirectory: "Fixtures"))
        let raw = try Data(contentsOf: fixture)
        var encrypted = try QMCDecryptor(ekey: ekey).decrypt(raw, offset: 0)
        if style == "QTag" {
            let trailer = Data((ekey + ",12345,2").utf8)
            encrypted.append(trailer)
            encrypted.append(contentsOf: [0, 0, 0, UInt8(trailer.count)])
            encrypted.append(Data("QTag".utf8))
        } else if style == "legacy" {
            encrypted.append(Data(ekey.utf8))
            encrypted.append(contentsOf: [UInt8(ekey.utf8.count), 0, 0, 0])
        }
        try encrypted.write(to: input)
        let key = style == "explicit" ? ekey : nil
        let remote = try #require(URL(string: "https://example.invalid/audio.MFLAC"))
        #expect(QMCAudio.looksEncrypted(remote))
        let local = try QMCAudio.publish(input, remote: remote, ekey: key, pluginID: pluginID)
        #expect(local.pathExtension == "flac")
        #expect(try Data(contentsOf: local) == raw)
        let audio = try AVAudioFile(forReading: local)
        #expect(audio.length > 0)
        let reused = try await QMCAudio.playable(remote, ekey: key, pluginID: pluginID)
        #expect(reused == local)
        let source = try #require(ProviderSongSource(rawValue: "qmc-fixture"))
        let song = ProviderSong(id: -1, name: "Fixture", artists: "", album: "", coverURL: nil, duration: 3, source: source)
        let track = Track(id: -1, song: song, artists: [], album: AlbumRef(id: 0, name: "", picUrl: nil))
        #expect(track.playbackURL(local.absoluteString)?.path == local.path)
        #expect(track.playbackURL(input.absoluteString) == nil)
        QMCAudio.clear(pluginID: pluginID)
        #expect(track.playbackURL(local.absoluteString) == nil)
    }

    @Test @MainActor func javascriptMatchSourceUsesDecryptedAudio() async throws {
        let pluginID = UUID().uuidString.lowercased()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(pluginID, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: folder)
            QMCAudio.clear(pluginID: pluginID)
        }
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: Data("""
        {
          "coda": 1, "id": "\(pluginID)", "name": "QMC Sample", "version": "1.0.0", "main": "index.js",
          "sources": [{"id":"qmc-fixture","name":"Fixture","requires":["playback.audio@1"]}]
        }
        """.utf8))
        let remote = try #require(URL(string: "https://example.invalid/audio"))
        let fixture = try #require(Bundle.module.url(forResource: "offline", withExtension: "mp3", subdirectory: "Fixtures"))
        let encrypted = try QMCDecryptor(ekey: ekey).decrypt(Data(contentsOf: fixture), offset: 0)
        let input = folder.appendingPathComponent("encrypted")
        try encrypted.write(to: input)
        let file = try QMCAudio.publish(input, remote: remote, ekey: ekey, pluginID: pluginID)
        try """
        module.exports.activate = function(coda) {
          coda.sources.register({ id: 'qmc-fixture', capabilities: {
            'playback.audio@1': { foreignSongs: true, async getAudioSource() {
              if (!coda.decrypt.schemes().audio.includes('qmc')) throw Error('QMC disabled');
              return {url:'\(remote.absoluteString)', encryption:{scheme:'qmc', key:'\(ekey)'}};
            }}
          }});
        };
        """.write(to: folder.appendingPathComponent(manifest.main), atomically: true, encoding: .utf8)
        let runtime = PluginRuntime(manifest: manifest, directory: folder, dataDirectory: folder, legacyKeys: [])
        defer { runtime.stop() }
        try await runtime.start()
        let source = try #require(manifest.sources.first)
        let registration = try #require(runtime.sourceRegistrations[source.id])
        let adapter = PluginPlatformAdapter(pluginID: pluginID, runtime: runtime, source: source)
        adapter.update(registration, source: source)
        let query = UnblockQuery(origin: .netease, title: "Example", artists: ["Artist"], album: "", durationMS: 1000)
        let result = try await adapter.resolveUnblock(query, quality: .standard)
        #expect(result?.url == file)
        #expect(file.pathExtension == "mp3")
    }

    @Test func badAudioLeavesNoDecryptedFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mgg")
        let output = folder.appendingPathComponent("output")
        try Data(count: 200).write(to: source)
        #expect(throws: QMCAudio.Failure.self) { _ = try QMCAudio.decryptFile(source, to: output, ekey: nil) }
        #expect(throws: QMCAudio.Failure.self) { _ = try QMCAudio.decryptFile(source, to: output, ekey: ekey) }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }
}
#endif
