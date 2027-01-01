import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import GoCoCore
@testable import GoCoMusicKit

/// M2's data layer: a file the user picked becomes a stable local track, the
/// watch transfer carries its source and content hash, and the watch's
/// receipt is what makes "已在手表" true.
@Suite("GoCo Local Import & Watch Hand-off")
struct GoCoLocalImportTests {
    private func fixtureURL(_ format: OfflineAudioFormat) -> URL {
        Bundle.module.url(forResource: "offline", withExtension: format.rawValue, subdirectory: "Fixtures")!
    }

    private func temporaryDirectory(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: - Streaming hash and identity

    @Test("流式计算 SHA-256 与整文件哈希一致，且分块读取不改变结果")
    func streamedHashMatchesWholeFile() throws {
        let fixture = try OfflineAudioFixture(.flac)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hash-\(UUID().uuidString).flac")
        try fixture.data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let whole = SHA256.hash(data: fixture.data).map { String(format: "%02x", $0) }.joined()
        let streamed = try LocalAudioImporter.streamedContentHash(of: url)
        #expect(streamed == whole)
        #expect(streamed.count == 64)
    }

    @Test("同一内容得到相同且为负的曲目 ID，内容不同则 ID 不同")
    func identifierIsContentDerivedAndNegative() throws {
        let hash = try LocalAudioImporter.streamedContentHash(of: fixtureURL(.mp3))
        let id = Track.identifier(forContentHash: hash)
        #expect(id < 0)
        #expect(Track.identifier(forContentHash: hash) == id)

        let otherHash = try LocalAudioImporter.streamedContentHash(of: fixtureURL(.flac))
        #expect(Track.identifier(forContentHash: otherHash) != id)
    }

    @Test("本地曲目 ID 在 32 位手表上也能解码（笼在 Int32 内）")
    func identifierFitsWatchInt32() throws {
        // The watch target is arm64_32: a wider phone-side value would make
        // the manifest undecodable there. Every hash must stay in Int32.
        for attempt in 0..<64 {
            let hash = SHA256.hash(data: Data("go-co-\(attempt)".utf8))
                .map { String(format: "%02x", $0) }.joined()
            let id = Track.identifier(forContentHash: hash)
            #expect(id < 0)
            #expect(id >= Int(Int32.min))
        }
    }

    @Test("重复传输时，正在播放的旧版本留给租约，新版本可再入库")
    func reimportKeepsLeasedVersionUntilRelease() async throws {
        let root = temporaryDirectory("goco-watch-overwrite")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WatchOfflineStore(directory: root, minimumFreeBytes: 0)
        let track = Track.local(id: -9, title: "Reimport", artist: "A", duration: 3)

        func inboxCopy() throws -> URL {
            let inbox = root.deletingLastPathComponent()
                .appendingPathComponent("inbox-\(UUID().uuidString).mp3")
            try FileManager.default.createDirectory(
                at: inbox.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contentsOf: fixtureURL(.mp3)).write(to: inbox)
            return inbox
        }

        let first = try await store.importAudio(
            from: try inboxCopy(), track: track, sourceName: LocalTrackSource.sourceName,
            quality: AudioQuality.standard.rawValue, format: .mp3, duration: 3,
            assetHash: "hash-a", copySource: false, storageLimit: .unlimited)
        let lease = try #require(try await store.acquirePlaybackLease(trackID: track.id))
        #expect(lease.url.path == (await store.audioFileURL(for: first)).path)

        // A re-sent copy of the same track while it is playing: the new
        // version is published, the old bytes stay readable through the lease.
        let second = try await store.importAudio(
            from: try inboxCopy(), track: track, sourceName: LocalTrackSource.sourceName,
            quality: AudioQuality.standard.rawValue, format: .mp3, duration: 3,
            assetHash: "hash-b", copySource: false, storageLimit: .unlimited)
        #expect(second.assetHash == "hash-b")
        #expect(FileManager.default.fileExists(atPath: lease.url.path))
        // The watch still reports the version the player holds, not the newer
        // file it has already stored.
        #expect(try await store.currentAssetVersion(trackID: track.id) == "hash-a")

        // A third copy while the same lease lives must not orphan the
        // intermediate version: every replaced file joins the release list.
        _ = try await store.importAudio(
            from: try inboxCopy(), track: track, sourceName: LocalTrackSource.sourceName,
            quality: AudioQuality.standard.rawValue, format: .mp3, duration: 3,
            assetHash: "hash-c", copySource: false, storageLimit: .unlimited)
        let audio = root.appendingPathComponent("audio")
        #expect(try FileManager.default.contentsOfDirectory(atPath: audio.path).count == 3)

        // Releasing ends the replaced versions' lives; the current file stays.
        try await store.releasePlaybackLease(lease)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
        let replaced = await store.audioFileURL(for: second)
        #expect(FileManager.default.fileExists(atPath: replaced.path) == false)
        let latest = try #require(try await store.item(trackID: track.id))
        #expect(latest.assetHash == "hash-c")
        let remaining = await store.audioFileURL(for: latest)
        #expect(FileManager.default.fileExists(atPath: remaining.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: audio.path)
        #expect(leftovers.count == 1)
        #expect(try await store.currentAssetVersion(trackID: track.id) == "hash-c")
    }

    @Test("重传写库失败后原音频、封面和歌词仍可用，释放租约不删除原件", arguments: [false, true])
    func watchReimportSurvivesDatabaseFailure(leased: Bool) async throws {
        let root = temporaryDirectory("goco-watch-write-failure")
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let store = WatchOfflineStore(directory: root, minimumFreeBytes: 0)
        let track = Track.local(id: -12, title: "Reimport", artist: "A", duration: 3)
        let cover = root.appendingPathComponent("inbox.jpg")
        func saveVersion(_ version: String) async throws -> WatchOfflineItem {
            try Data(version.utf8).write(to: cover)
            let lyrics = LyricResponse(
                lrc: .init(lyric: version), tlyric: nil, romalrc: nil, yrc: nil, ytlrc: nil, yromalrc: nil,
                lyricUser: nil, transUser: nil, nolyric: false, uncollected: false, pureMusic: false
            )
            return try await store.importAudio(
                from: fixtureURL(.mp3), track: track, sourceName: LocalTrackSource.sourceName,
                quality: AudioQuality.standard.rawValue, format: .mp3, duration: 3,
                assetHash: version, lyrics: lyrics, artworkFileURL: cover, storageLimit: .unlimited)
        }
        let original = try await saveVersion("old")
        let audio = await store.audioFileURL(for: original)
        let artwork = try #require(await store.artworkFileURL(for: original))
        var lease: OfflinePlaybackLease?
        if leased {
            lease = try await store.acquirePlaybackLease(trackID: track.id)
            try #require(lease != nil)
        }

        func execute(_ sql: String) throws {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            let path = root.appendingPathComponent("watch-offline.sqlite").path
            try #require(sqlite3_open(path, &db) == SQLITE_OK)
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        try execute("""
            CREATE TRIGGER reject_write BEFORE UPDATE ON watch_assets
            BEGIN SELECT RAISE(ABORT, 'forced write failure'); END
            """)
        await #expect(throws: OfflineAudioError.database("forced write failure")) {
            _ = try await saveVersion("new")
        }
        await #expect(throws: OfflineAudioError.database("forced write failure")) {
            try await store.saveArtwork(from: cover, trackID: track.id, fileName: "cover.jpg", expectedAssetHash: "old")
        }
        try execute("DROP TRIGGER reject_write")
        if let lease {
            #expect(lease.url == audio)
            try await store.releasePlaybackLease(lease)
        }
        #expect(try files.contentsOfDirectory(atPath: audio.deletingLastPathComponent().path) == [audio.lastPathComponent])
        #expect(try files.contentsOfDirectory(atPath: artwork.deletingLastPathComponent().path) == [artwork.lastPathComponent])
        #expect(try files.contentsOfDirectory(atPath: root.appendingPathComponent("staging").path).isEmpty)
        let reopened = WatchOfflineStore(directory: root, minimumFreeBytes: 0)
        #expect(try await reopened.collectOrphans().isEmpty)
        #expect(try await reopened.currentAssetVersion(trackID: track.id) == "old")
        #expect(await reopened.lyrics(for: track.id)?.lrc?.lyric == "old")
        #expect(try Data(contentsOf: artwork) == Data("old".utf8))
        let playback = try #require(try await reopened.acquirePlaybackLease(trackID: track.id))
        #expect(playback.url == audio)
        #expect(try Data(contentsOf: playback.url) == Data(contentsOf: fixtureURL(.mp3)))
        try await reopened.releasePlaybackLease(playback)
    }

    @Test("手表配额不足时保留旧版本和其他缓存，能腾出空间时只淘汰最旧的未固定歌曲", arguments: [false, true])
    func watchImportPlansQuotaBeforePublishing(replacing: Bool) async throws {
        let root = temporaryDirectory("goco-watch-quota")
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let store = WatchOfflineStore(directory: root, minimumFreeBytes: 0, validateAudio: { _, _ in })
        let limit = WatchStorageLimit.oneGB

        func save(_ id: Int, bytes: Int64, pinned: Bool = false, at time: TimeInterval) async throws -> WatchOfflineItem {
            // Move a sparse file so the real 1 GB limit costs only a few disk blocks.
            let inbox = root.appendingPathComponent("inbox.mp3")
            try Data().write(to: inbox)
            let handle = try FileHandle(forWritingTo: inbox)
            try handle.truncate(atOffset: UInt64(bytes))
            try handle.close()
            return try await store.importAudio(
                from: inbox, track: .local(id: id, title: "Track", artist: "A", duration: 3),
                sourceName: LocalTrackSource.sourceName, quality: AudioQuality.standard.rawValue,
                format: .mp3, duration: 3, assetHash: "version-\(time)", isPinned: pinned,
                copySource: false, storageLimit: limit, now: Date(timeIntervalSince1970: time))
        }

        let pinned = try await save(-1, bytes: limit.rawValue - 8, pinned: true, at: 1)
        let oldest = try await save(-2, bytes: 4, at: 2)
        let recent = try await save(-3, bytes: 4, at: 3)
        let incomingID = replacing ? recent.id : -4
        let audio = root.appendingPathComponent("audio")
        let originalFiles = Set([pinned.fileName, oldest.fileName, recent.fileName])

        await #expect(throws: OfflineAudioError.insufficientSpace) {
            _ = try await save(incomingID, bytes: 9, at: 4)
        }
        #expect(try Set(files.contentsOfDirectory(atPath: audio.path)) == originalFiles)
        #expect(try files.contentsOfDirectory(atPath: root.appendingPathComponent("staging").path).isEmpty)
        #expect(try await store.currentAssetVersion(trackID: incomingID) == (replacing ? recent.assetHash : nil))
        #expect(try await store.currentAssetVersion(trackID: oldest.id) == oldest.assetHash)

        let saved = try await save(incomingID, bytes: replacing ? 8 : 4, at: 5)
        #expect(try await store.totalUsedBytes() == limit.rawValue)
        #expect(try await store.item(trackID: oldest.id) == nil)
        #expect(try await store.currentAssetVersion(trackID: saved.id) == saved.assetHash)
        #expect(try await store.currentAssetVersion(trackID: pinned.id) == pinned.assetHash)
        var expectedFiles = Set([pinned.fileName, saved.fileName])
        if !replacing { expectedFiles.insert(recent.fileName) }
        #expect(try Set(files.contentsOfDirectory(atPath: audio.path)) == expectedFiles)
    }

    @Test("播放中删除后旧文件随租约清理，记录不再留下残片")
    func deletionDuringPlaybackFinishesOnRelease() async throws {
        let root = temporaryDirectory("goco-watch-delete")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WatchOfflineStore(directory: root, minimumFreeBytes: 0)
        let track = Track.local(id: -10, title: "Delete", artist: "A", duration: 3)
        let inbox = root.deletingLastPathComponent()
            .appendingPathComponent("inbox-\(UUID().uuidString).mp3")
        try FileManager.default.createDirectory(
            at: inbox.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contentsOf: fixtureURL(.mp3)).write(to: inbox)
        let saved = try await store.importAudio(
            from: inbox, track: track, sourceName: LocalTrackSource.sourceName,
            quality: AudioQuality.standard.rawValue, format: .mp3, duration: 3,
            copySource: false, storageLimit: .unlimited)
        let lease = try #require(try await store.acquirePlaybackLease(trackID: track.id))

        // Deleting while playing defers the removal to the lease's release.
        try await store.removeTrack(trackID: track.id)
        let deferred = try await store.item(trackID: track.id)
        #expect(deferred == nil)
        #expect(FileManager.default.fileExists(atPath: lease.url.path))

        try await store.releasePlaybackLease(lease)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
        let finished = try await store.item(trackID: track.id)
        #expect(finished == nil)
        let leftovers = try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("audio").path)
        #expect(leftovers.isEmpty)
    }

    @Test("导入同字节文件只保留一份，改动字节后资产指纹变化")
    func reimportDeduplicatesAndHashTracksContent() async throws {
        let root = temporaryDirectory("goco-library")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalTrackLibrary(directory: root)
        let importer = LocalAudioImporter(libraryDirectory: root)

        let source = fixtureURL(.mp3)
        let imported = try await importer.importFile(at: source)
        #expect(imported.track.platformSong == nil)
        #expect(imported.track.id < 0)
        #expect(FileManager.default.fileExists(atPath: imported.fileURL.path))
        let first = await library.recordImport(imported, format: .mp3)

        // Same bytes again: same record, same asset hash, one audio file.
        let again = try await importer.importFile(at: source)
        let second = await library.recordImport(again, format: .mp3)
        #expect(first.id == second.id)
        #expect(first.assetHash == second.assetHash)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("audio").path)
        #expect(files.count == 1)

        // Different bytes: a different asset hash, so the watch overwrites.
        let changed = root.appendingPathComponent("changed.mp3")
        try (OfflineAudioFixture(.mp3).data + Data([0x00])).write(to: changed)
        let different = try await importer.importFile(at: changed)
        #expect(different.contentHash != imported.contentHash)
    }

    @Test("资料库索引可往返读写，删除会带走音频与封面")
    func libraryIndexRoundTripsAndRemovesFiles() async throws {
        let root = temporaryDirectory("goco-index")
        defer { try? FileManager.default.removeItem(at: root) }

        let importer = LocalAudioImporter(libraryDirectory: root)
        let imported = try await importer.importFile(at: fixtureURL(.m4a))
        let record = await LocalTrackLibrary(directory: root).recordImport(imported, format: .m4a)

        // A fresh instance reads the same index from disk.
        let reopened = LocalTrackLibrary(directory: root)
        let loaded = await reopened.all()
        #expect(loaded.map(\.id) == [record.id])
        #expect(loaded.first?.assetHash == record.contentHash)
        #expect(loaded.first?.audioURL(in: root).lastPathComponent == imported.fileURL.lastPathComponent)

        try await reopened.remove(trackID: record.id)
        #expect(await reopened.all().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: imported.fileURL.path))
    }

    @Test("不支持的文件格式给出可读的失败原因")
    func unsupportedFormatFailsReadably() async throws {
        let root = temporaryDirectory("goco-bad")
        defer { try? FileManager.default.removeItem(at: root) }
        let text = root.appendingPathComponent("notes.txt")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: text)
        await #expect(throws: LocalAudioImporter.Failure.unsupportedFormat("TXT")) {
            try await LocalAudioImporter(libraryDirectory: root).importFile(at: text)
        }
    }

    // MARK: - Manifest, receipt and inventory

    @Test("传表清单携带本地来源与资产指纹，并能从 transfer metadata 往返")
    func manifestCarriesSourceAndAssetHash() throws {
        let hash = String(repeating: "3", count: 64)
        let track = Track.local(id: -42, title: "Ocean", artist: "A", albumTitle: "B", duration: 200)
        let manifest = WatchOfflineTransferManifest(
            track: track,
            sourceName: LocalTrackSource.sourceName,
            assetHash: hash,
            format: .flac,
            byteCount: 12_345,
            duration: 200
        )
        #expect(manifest.sourceName == "local")
        #expect(manifest.assetHash == hash)

        let metadata = try manifest.toTransferMetadata()
        let decoded = WatchOfflineTransferManifest.fromTransferMetadata(metadata)
        #expect(decoded?.sourceName == "local")
        #expect(decoded?.assetHash == hash)
        #expect(decoded?.track.id == track.id)
        #expect(decoded?.track.platformSong == nil)
    }

    @Test("没有来源与指纹的旧清单仍能解码")
    func legacyManifestDecodesWithProviderSource() throws {
        let track = Track.local(id: -7, title: "Old", artist: "", duration: 60)
        var manifest = WatchOfflineTransferManifest(track: track, format: .mp3, byteCount: 100, duration: 60)
        // Simulate an older sender: provider.source was the only source field.
        manifest = WatchOfflineTransferManifest(
            track: track, format: .mp3, byteCount: 100, duration: 60, sentAt: manifest.sentAt)
        #expect(manifest.sourceName == MusicProvider.netease.rawValue)
        #expect(manifest.assetHash == nil)
        let decoded = try JSONDecoder().decode(
            WatchOfflineTransferManifest.self, from: JSONEncoder().encode(manifest))
        #expect(decoded.sourceName == MusicProvider.netease.rawValue)
    }

    @Test("手表回执与库存清单经 v2 信封往返，回执可区分成功与失败")
    func receiptAndInventoryRoundTrip() throws {
        let stored = WatchOfflineReceipt(
            trackID: -42, sourceName: LocalTrackSource.sourceName,
            assetHash: "abc123", status: .stored, byteCount: 4096)
        let envelope = WatchWireEnvelope.offlineReceipt(stored)
        #expect(try WatchWireEnvelope.decode(try envelope.encoded()) == envelope)

        let failed = WatchOfflineReceipt(
            trackID: -42, sourceName: "local", assetHash: "abc123",
            status: .failed, failureReason: "存储空间不足")
        #expect(failed.status == .failed)
        #expect(try WatchWireEnvelope.decode(try WatchWireEnvelope.offlineReceipt(failed).encoded())
                == .offlineReceipt(failed))

        let inventory = WatchOfflineInventorySummary(
            storedHashes: [-42: "abc123", -43: "def456"],
            usedBytes: 900, availableBytes: 1_000_000)
        let inventoryEnvelope = WatchWireEnvelope.offlineInventory(inventory)
        #expect(try WatchWireEnvelope.decode(try inventoryEnvelope.encoded()) == inventoryEnvelope)
    }

    @Test("手表存储接受本地来源并保留资产指纹，重建描述符后仍可验证")
    func watchStoreAcceptsLocalSource() async throws {
        let root = temporaryDirectory("goco-watch")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WatchOfflineStore(directory: root, minimumFreeBytes: 0)

        // The watch receives a private copy in its inbox, never the bundle fixture.
        let inbox = root.deletingLastPathComponent().appendingPathComponent("inbox-\(UUID().uuidString).mp3")
        try FileManager.default.createDirectory(at: inbox.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contentsOf: fixtureURL(.mp3)).write(to: inbox)
        let track = Track.local(id: -42, title: "Local", artist: "A", duration: 3)
        let hash = try LocalAudioImporter.streamedContentHash(of: inbox)
        let saved = try await store.importAudio(
            from: inbox,
            track: track,
            sourceName: LocalTrackSource.sourceName,
            quality: AudioQuality.standard.rawValue,
            format: .mp3,
            duration: 3,
            assetHash: hash,
            copySource: false,
            storageLimit: .unlimited
        )

        #expect(saved.sourceName == "local")
        #expect(saved.assetHash == hash)
        #expect(saved.makeDescriptor().identity.source == "local")
        try saved.makeDescriptor().validateForWatch()
        // The file was moved out of the inbox into Application Support.
        #expect(!FileManager.default.fileExists(atPath: inbox.path))
        let stored = await store.audioFileURL(for: saved)
        #expect(FileManager.default.fileExists(atPath: stored.path))
        #expect(try stored.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let loaded = try await store.item(trackID: track.id)
        #expect(loaded?.sourceName == "local")
        #expect(loaded?.assetHash == hash)
    }

    @Test("本地曲目不进入平台播放解析，也不请求联网歌词")
    func localTracksSkipPlatformResolution() async throws {
        let track = Track.local(id: -5, title: "Offline", artist: "A", duration: 10)
        let official = await PlaybackSourceResolver.official(track)
        // No file was imported for this ID, so the answer is a readable failure
        // rather than a platform request.
        #expect(official.data == nil)
        #expect(official.error is PlaybackSourceResolver.LocalFileError)
        #expect(await PlaybackSourceResolver.platformName(track) == "本地文件")
        #expect(await PlaybackSourceResolver.localFileURL(for: track) == nil)
    }

    // MARK: - Tag edit identity decoupling & playlist refresh

    @Test("编辑标签后保留曲目 ID、逻辑身份与手表标识，同时更新资产指纹与封面文件")
    func updateAfterTagEditPreservesIdentityAndUpdatesArtwork() async throws {
        let root = temporaryDirectory("goco-tag-edit")
        defer { try? FileManager.default.removeItem(at: root) }

        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0x03])
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        struct StubMetadataReader: LocalAudioMetadataReader {
            let metadata: LocalAudioImporter.FileMetadata
            func readMetadata(from url: URL, fallbackTitle: String) async -> LocalAudioImporter.FileMetadata {
                metadata
            }
        }

        let importer = LocalAudioImporter(
            libraryDirectory: root,
            metadataReader: StubMetadataReader(metadata: .init(
                title: "Original Title",
                artist: "Original Artist",
                album: "Original Album",
                duration: 120,
                artwork: jpegBytes
            ))
        )
        let imported = try await importer.importFile(at: fixtureURL(.mp3))
        let library = LocalTrackLibrary(directory: root)
        let original = await library.recordImport(imported, format: .mp3)
        let oldArtworkURL = try #require(original.artworkURL(in: root))
        #expect(FileManager.default.fileExists(atPath: oldArtworkURL.path))
        #expect(oldArtworkURL.pathExtension == "jpg")

        let newHash = String(repeating: "b", count: 64)
        let updated = try #require(await library.updateAfterTagEdit(
            trackID: original.id,
            newContentHash: newHash,
            byteCount: original.byteCount + 512,
            duration: 125,
            title: "Edited Title",
            artist: "Edited Artist",
            albumTitle: "Edited Album",
            artworkData: pngBytes,
            replaceArtwork: true
        ))

        #expect(updated.id == original.id)
        #expect(updated.identityHash == original.contentHash)
        #expect(updated.logicalIdentityHash == original.contentHash)
        #expect(updated.assetHash == newHash)
        #expect(updated.track.watchIdentityKey == "local:\(original.contentHash)")
        #expect(updated.track.name == "Edited Title")
        #expect(updated.track.artistNames == "Edited Artist")
        #expect(updated.track.album.name == "Edited Album")
        #expect(updated.byteCount == original.byteCount + 512)
        #expect(updated.duration == 125)

        let newArtworkURL = try #require(updated.artworkURL(in: root))
        #expect(newArtworkURL.pathExtension == "png")
        #expect(FileManager.default.fileExists(atPath: newArtworkURL.path))
        #expect(!FileManager.default.fileExists(atPath: oldArtworkURL.path))

        #expect(await library.record(forContentHash: original.contentHash) == nil)
        #expect(await library.record(forContentHash: newHash)?.id == original.id)

        // Clearing artwork removes the superseded PNG file.
        let cleared = try #require(await library.updateAfterTagEdit(
            trackID: original.id,
            newContentHash: newHash,
            byteCount: updated.byteCount,
            duration: 0,
            title: "Edited Title 2",
            artist: "Edited Artist",
            albumTitle: "Edited Album",
            artworkData: nil,
            replaceArtwork: true
        ))
        #expect(cleared.duration == 125)
        #expect(cleared.artworkFileName == nil)
        #expect(!FileManager.default.fileExists(atPath: newArtworkURL.path))

        // Reopening from disk retains the decoupled logical identity.
        let reopened = LocalTrackLibrary(directory: root)
        let persisted = try #require(await reopened.record(for: original.id))
        #expect(persisted.identityHash == original.contentHash)
        #expect(persisted.assetHash == newHash)
        #expect(persisted.track.name == "Edited Title 2")
    }

    @Test("标签编辑后的本地曲目可覆盖手表上的旧版本而不触发歌曲标识冲突")
    func watchStoreOverwritesTagEditedLocalTrackWithoutConflict() async throws {
        let root = temporaryDirectory("goco-watch-tag-edit")
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryDir = root.appendingPathComponent("library", isDirectory: true)
        let watchDir = root.appendingPathComponent("watch", isDirectory: true)
        let store = WatchOfflineStore(directory: watchDir, minimumFreeBytes: 0)

        func makeInboxCopy() throws -> URL {
            let inbox = root.appendingPathComponent("inbox-\(UUID().uuidString).mp3")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(contentsOf: fixtureURL(.mp3)).write(to: inbox)
            return inbox
        }

        let importer = LocalAudioImporter(libraryDirectory: libraryDir)
        let imported = try await importer.importFile(at: fixtureURL(.mp3))
        let library = LocalTrackLibrary(directory: libraryDir)
        let original = await library.recordImport(imported, format: .mp3)

        let first = try await store.importAudio(
            from: try makeInboxCopy(),
            track: original.track.projectedForWatch(localContentHash: original.identityHash),
            sourceName: LocalTrackSource.sourceName,
            quality: AudioQuality.standard.rawValue,
            format: .mp3,
            duration: original.duration,
            assetHash: original.assetHash,
            copySource: false,
            storageLimit: .unlimited
        )
        #expect(first.assetHash == original.contentHash)

        let editedHash = String(repeating: "c", count: 64)
        let updated = try #require(await library.updateAfterTagEdit(
            trackID: original.id,
            newContentHash: editedHash,
            byteCount: original.byteCount,
            duration: original.duration,
            title: "Renamed Local Track",
            artist: "Updated Artist",
            albumTitle: "Updated Album",
            artworkData: nil,
            replaceArtwork: false
        ))

        let overwritten = try await store.importAudio(
            from: try makeInboxCopy(),
            track: updated.track.projectedForWatch(localContentHash: updated.identityHash),
            sourceName: LocalTrackSource.sourceName,
            quality: AudioQuality.standard.rawValue,
            format: .mp3,
            duration: updated.duration,
            assetHash: updated.assetHash,
            copySource: false,
            storageLimit: .unlimited
        )

        #expect(overwritten.track.id == original.id)
        #expect(overwritten.assetHash == editedHash)
        #expect(overwritten.track.name == "Renamed Local Track")
        #expect(overwritten.track.watchIdentityKey == "local:\(original.identityHash)")
    }

    @Test("缺少 logicalIdentityHash 的旧版 library.json 仍可解码并回退到 contentHash")
    func legacyLibrarySnapshotDecodesWithoutLogicalIdentityHash() async throws {
        let root = temporaryDirectory("goco-legacy-library")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let hash = String(repeating: "a", count: 64)
        let track = Track.local(id: -101, title: "Legacy", artist: "Artist", duration: 90, watchIdentityKey: "local:\(hash)")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let trackJSON = try String(decoding: encoder.encode(track), as: UTF8.self)
        let legacyJSON = """
        {
          "tracks": [-101],
          "records": [
            {
              "track": \(trackJSON),
              "contentHash": "\(hash)",
              "format": "mp3",
              "byteCount": 4096,
              "duration": 90,
              "audioFileName": "-101.mp3",
              "artworkFileName": null,
              "addedAt": "2026-01-01T00:00:00Z"
            }
          ]
        }
        """
        try Data(legacyJSON.utf8).write(to: root.appendingPathComponent("library.json"))

        let library = LocalTrackLibrary(directory: root)
        let loaded = try #require(await library.record(for: -101))
        #expect(loaded.logicalIdentityHash == nil)
        #expect(loaded.identityHash == hash)
        #expect(loaded.assetHash == hash)
    }

    @Test("refreshLocalMember 更新本地歌单成员信息与 assetHash，同时保留 trackID 与 stableKey")
    func playlistStoreRefreshesLocalMemberPreservingStableKey() async throws {
        let root = temporaryDirectory("goco-playlist-refresh")
        defer { try? FileManager.default.removeItem(at: root) }

        let library = LocalTrackLibrary(directory: root.appendingPathComponent("lib", isDirectory: true))
        let importer = LocalAudioImporter(libraryDirectory: library.directory)
        let imported = try await importer.importFile(at: fixtureURL(.mp3))
        let original = await library.recordImport(imported, format: .mp3)

        let store = GoCoPlaylistStore(directory: root.appendingPathComponent("playlists", isDirectory: true))
        let affected = await store.create(name: "有本地曲目", members: [GoCoPlaylistMember(record: original)])
        let unaffected = await store.create(name: "空歌单", members: [])
        #expect(affected.members.first?.stableKey == "local:\(original.identityHash)")

        let newHash = String(repeating: "d", count: 64)
        let updated = try #require(await library.updateAfterTagEdit(
            trackID: original.id,
            newContentHash: newHash,
            byteCount: original.byteCount,
            duration: original.duration,
            title: "Updated Song",
            artist: "Updated Singer",
            albumTitle: "Updated Album",
            artworkData: nil,
            replaceArtwork: false
        ))

        let modifiedIDs = await store.refreshLocalMember(updated)
        #expect(modifiedIDs == [affected.id])

        let reloaded = GoCoPlaylistStore(directory: store.directory)
        let refreshedPlaylist = try #require(await reloaded.playlist(id: affected.id))
        let untouchedPlaylist = try #require(await reloaded.playlist(id: unaffected.id))
        #expect(refreshedPlaylist.version == affected.version + 1)
        #expect(untouchedPlaylist.version == unaffected.version)

        let member = try #require(refreshedPlaylist.members.first)
        #expect(member.trackID == original.id)
        #expect(member.stableKey == "local:\(original.identityHash)")
        #expect(member.title == "Updated Song")
        #expect(member.artistNames == "Updated Singer")
        #expect(member.assetHash == newHash)
    }
}
