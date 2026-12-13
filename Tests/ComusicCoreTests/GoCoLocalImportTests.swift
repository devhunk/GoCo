import CryptoKit
import Foundation
import Testing
@testable import ComusicCore
@testable import ComusicMusicKit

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
}
