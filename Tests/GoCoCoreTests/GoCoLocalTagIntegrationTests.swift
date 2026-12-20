#if canImport(GoCoAudioTag)
import Foundation
import os
import Testing
@testable import GoCoAudioTag
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite("GoCo Local Tag Integration")
struct GoCoLocalTagIntegrationTests {
    private static let minimalJPEG = Data([
        0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01,
        0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0xFF, 0xD9,
    ])

    private static let enhancedLRC = """
        [00:01.00]<00:01.00>Hel<00:01.25>lo <00:01.60>world<00:02.20>
        [00:01.00]你好世界
        [00:03.00]<00:03.00>Go<00:03.40>Co
        """

    private func fixtureURL(_ format: OfflineAudioFormat) throws -> URL {
        try #require(
            Bundle.module.url(forResource: "offline", withExtension: format.rawValue, subdirectory: "Fixtures")
        )
    }

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("MP3 / FLAC 导入、改标签+封面+逐字歌词、歌单刷新、歌词加载与手表覆盖全链路", arguments: [OfflineAudioFormat.mp3, .flac])
    func endToEndTagEditLyricsPlaylistAndWatchOverwrite(format: OfflineAudioFormat) async throws {
        let root = try makeTempDir("goco-local-tag-e2e-\(format.rawValue)")
        defer { try? FileManager.default.removeItem(at: root) }

        let libraryDir = root.appendingPathComponent("library", isDirectory: true)
        let playlistDir = root.appendingPathComponent("playlists", isDirectory: true)
        let watchDir = root.appendingPathComponent("watch", isDirectory: true)

        let sourceURL = try fixtureURL(format)
        let reader = TagLibMetadataReader()
        let importer = LocalAudioImporter(libraryDirectory: libraryDir, metadataReader: reader)
        let imported = try await importer.importFile(at: sourceURL)

        let library = LocalTrackLibrary(directory: libraryDir)
        let original = await library.recordImport(imported, format: format)

        // Initially no embedded lyrics should be present in the fixtures.
        let initialLyrics = await LocalEmbeddedLyricsLoader.load(for: original.track, library: library)
        #expect(initialLyrics == nil)

        // Add track to an isolated playlist store.
        let playlistStore = GoCoPlaylistStore(directory: playlistDir)
        let playlist = await playlistStore.create(
            name: "Local Tag Test",
            members: [GoCoPlaylistMember(record: original)]
        )
        #expect(playlist.members.count == 1)
        let originalMember = playlist.members[0]
        #expect(originalMember.trackID == original.id)
        #expect(originalMember.stableKey == "local:\(original.identityHash)")
        #expect(originalMember.assetHash == original.assetHash)

        // Seed the watch offline store with the original file.
        let watchStore = WatchOfflineStore(directory: watchDir, minimumFreeBytes: 0)
        func makeInboxCopy() throws -> URL {
            let inbox = root.appendingPathComponent("inbox-\(UUID().uuidString).\(format.rawValue)")
            try Data(contentsOf: original.audioURL(in: libraryDir)).write(to: inbox)
            return inbox
        }

        let firstWatchEntry = try await watchStore.importAudio(
            from: try makeInboxCopy(),
            track: original.track.projectedForWatch(localContentHash: original.identityHash),
            sourceName: LocalTrackSource.sourceName,
            quality: AudioQuality.standard.rawValue,
            format: format,
            duration: original.duration,
            assetHash: original.assetHash,
            copySource: false,
            storageLimit: .unlimited
        )
        #expect(firstWatchEntry.assetHash == original.assetHash)

        // Edit metadata, cover art, and embedded Enhanced LRC via LocalTagEditCoordinator.
        let notifiedIDs = OSAllocatedUnfairLock<[Int]>(initialState: [])
        let cover = AudioPicture(
            data: Self.minimalJPEG,
            mimeType: "image/jpeg",
            description: "",
            pictureType: "Front Cover"
        )
        let updated = try await LocalTagEditCoordinator.apply(
            trackID: original.id,
            updates: [
                "TITLE": "夜航船",
                "ARTIST": "GoCo 乐队",
                "ALBUM": "星海辑",
                "LYRICS": Self.enhancedLRC,
            ],
            pictures: [cover],
            library: library,
            playlistStore: playlistStore,
            onPlaylistsUpdated: { ids in
                notifiedIDs.withLock { $0.append(contentsOf: ids) }
            }
        )

        // Verify library preserves logical identity and track ID while advancing assetHash.
        #expect(updated.id == original.id)
        #expect(updated.identityHash == original.contentHash)
        #expect(updated.logicalIdentityHash == original.contentHash)
        #expect(updated.track.watchIdentityKey == "local:\(original.contentHash)")
        #expect(updated.assetHash != original.assetHash)
        #expect(updated.track.name == "夜航船")
        #expect(updated.track.artistNames == "GoCo 乐队")
        #expect(updated.track.album.name == "星海辑")
        let updatedArtworkURL = try #require(updated.artworkURL(in: libraryDir))
        #expect(FileManager.default.fileExists(atPath: updatedArtworkURL.path))
        #expect(try Data(contentsOf: updatedArtworkURL) == Self.minimalJPEG)

        // Re-reading via LocalTrackLibrary matches the persisted state.
        let reloadedRecord = try #require(await library.record(for: original.id))
        #expect(reloadedRecord.identityHash == original.identityHash)
        #expect(reloadedRecord.assetHash == updated.assetHash)

        // Verify playlist member refreshed and callback invoked with playlist.id.
        let captured = notifiedIDs.withLock { $0 }
        #expect(captured == [playlist.id])
        let refreshedPlaylist = try #require(await playlistStore.playlist(id: playlist.id))
        #expect(refreshedPlaylist.version == playlist.version + 1)
        let refreshedMember = try #require(refreshedPlaylist.members.first)
        #expect(refreshedMember.trackID == original.id)
        #expect(refreshedMember.stableKey == "local:\(original.identityHash)")
        #expect(refreshedMember.title == "夜航船")
        #expect(refreshedMember.artistNames == "GoCo 乐队")
        #expect(refreshedMember.assetHash == updated.assetHash)

        // Verify embedded Enhanced LRC loads cleanly and parses as syllable-synced.
        let loadedLyrics = try #require(await LocalEmbeddedLyricsLoader.load(for: updated.track, library: library))
        #expect(loadedLyrics.yrc != nil)
        let parsed = LyricsParser.parse(loadedLyrics)
        let lines = parsed.synchronizedLines
        #expect(lines.count == 2)
        #expect(lines[0].isSyllableSynced)
        #expect(lines[0].text == "Hello world")
        #expect(lines[0].translation == "你好世界")
        #expect(lines[1].isSyllableSynced)
        #expect(lines[1].text == "GoCo")

        // Verify WatchOfflineStore overwrites the prior entry with NO "歌曲标识冲突".
        let overwritten = try await watchStore.importAudio(
            from: try makeInboxCopy(),
            track: updated.track.projectedForWatch(localContentHash: updated.identityHash),
            sourceName: LocalTrackSource.sourceName,
            quality: AudioQuality.standard.rawValue,
            format: format,
            duration: updated.duration,
            assetHash: updated.assetHash,
            copySource: false,
            storageLimit: .unlimited
        )
        #expect(overwritten.assetHash == updated.assetHash)
        #expect(overwritten.id == firstWatchEntry.id)
    }

    @Test("TagLibMetadataReader 读取写入后的标签并在缺失或失败时回退到 AVAsset")
    func tagLibMetadataReaderReadsTagsAndFallsBack() async throws {
        let dir = try makeTempDir("goco-taglib-reader")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("tagged.mp3")
        try Data(contentsOf: fixtureURL(.mp3)).write(to: fileURL)

        let cover = AudioPicture(data: Self.minimalJPEG, mimeType: "image/jpeg", description: "", pictureType: "Front Cover")
        try AudioTagWriter.write(
            url: fileURL,
            updates: [
                "TITLE": "星河",
                "ARTIST": "Tester",
                "ALBUM": "Demo",
            ],
            pictures: [cover]
        )

        let reader = TagLibMetadataReader()
        let meta = await reader.readMetadata(from: fileURL, fallbackTitle: "fallback")
        #expect(meta.title == "星河")
        #expect(meta.artist == "Tester")
        #expect(meta.album == "Demo")
        #expect(meta.duration > 0)
        #expect(meta.artwork == Self.minimalJPEG)

        // Missing file falls back safely without throwing.
        let missingURL = dir.appendingPathComponent("does-not-exist.mp3")
        let fallbackMeta = await reader.readMetadata(from: missingURL, fallbackTitle: "Missing Fallback")
        #expect(fallbackMeta.title == "Missing Fallback")
    }
}
#endif
