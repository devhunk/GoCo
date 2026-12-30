// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation
import os
import Testing
@testable import GoCoAudioTag
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite("P1 AudioTag and Coordinator Regressions")
struct P1AudioTagRegressionTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func copyFixture(named ext: String, to dir: URL, as fileName: String? = nil) throws -> URL {
        let source = try #require(
            Bundle.module.url(forResource: "offline", withExtension: ext, subdirectory: "Fixtures")
        )
        let dest = dir.appendingPathComponent(fileName ?? "sample.\(ext)")
        try FileManager.default.copyItem(at: source, to: dest)
        return dest
    }

    private func posixMode(of url: URL) throws -> mode_t {
        var st = stat()
        let ok = url.path.withCString { Darwin.lstat($0, &st) == 0 }
        #expect(ok)
        return st.st_mode & 0o7777
    }

    private func makeChunklessWAV(declaredSize: UInt32) -> Data {
        var data = Data()
        data.append("RIFF".data(using: .ascii)!)
        var le = declaredSize.littleEndian
        data.append(Data(bytes: &le, count: 4))
        data.append("WAVE".data(using: .ascii)!)
        return data
    }

    private func doubleEncodedUTF8Bytes(_ string: String) -> Data {
        // Simulates interpreting UTF-8 bytes as Latin-1 code points and re-encoding as UTF-8.
        let utf8Bytes = Array(string.utf8)
        let mojibake = String(utf8Bytes.map { Character(UnicodeScalar($0)) })
        return Data(mojibake.utf8)
    }

    @Test("MP4 free-form UTF-8 非 ASCII 键不双重编码且保留含冒号的自定义键")
    func mp4FreeFormUtf8AndColonKeysRoundTrip() throws {
        let dir = try makeTempDir("goco-p1-mp4-freeform")
        defer { try? FileManager.default.removeItem(at: dir) }
        let m4aURL = try copyFixture(named: "m4a", to: dir)

        let latinExtKey = "X_CAFÉ"
        let cjkKey = "X_标签"
        let colonKey = "CUSTOM:KEY"
        let multiColonKey = "MULTI:A:B"

        try AudioTagWriter.write(
            url: m4aURL,
            updates: [
                "TITLE": "夜航船",
                latinExtKey: "拿铁☕",
                cjkKey: "中文值",
                colonKey: "a:b:c",
                multiColonKey: "值1:值2",
            ]
        )

        let tag = try AudioTagReader.read(url: m4aURL)
        #expect(tag.title == "夜航船")
        #expect(tag.rawProperties[latinExtKey] == ["拿铁☕"])
        #expect(tag.rawProperties[colonKey] == ["a:b:c"])
        #expect(tag.rawProperties[multiColonKey] == ["值1:值2"])

        let bytesAfterWrite = try Data(contentsOf: m4aURL)
        #expect(bytesAfterWrite.range(of: Data(latinExtKey.utf8)) != nil)
        #expect(bytesAfterWrite.range(of: doubleEncodedUTF8Bytes(latinExtKey)) == nil)
        #expect(bytesAfterWrite.range(of: Data(cjkKey.utf8)) != nil)
        #expect(bytesAfterWrite.range(of: doubleEncodedUTF8Bytes(cjkKey)) == nil)
        #expect(bytesAfterWrite.range(of: Data(colonKey.utf8)) != nil)
        #expect(bytesAfterWrite.range(of: Data(multiColonKey.utf8)) != nil)

        // Unrelated patch must preserve both ':' keys and UTF-8 free-form atoms.
        try AudioTagWriter.write(url: m4aURL, updates: ["TITLE": "新标题"])
        let afterTitlePatch = try AudioTagReader.read(url: m4aURL)
        #expect(afterTitlePatch.title == "新标题")
        #expect(afterTitlePatch.rawProperties[latinExtKey] == ["拿铁☕"])
        #expect(afterTitlePatch.rawProperties[colonKey] == ["a:b:c"])
        #expect(afterTitlePatch.rawProperties[multiColonKey] == ["值1:值2"])
        let bytesAfterPatch = try Data(contentsOf: m4aURL)
        #expect(bytesAfterPatch.range(of: Data(cjkKey.utf8)) != nil)
        #expect(bytesAfterPatch.range(of: doubleEncodedUTF8Bytes(cjkKey)) == nil)

        // Updating a mixed-case non-ASCII free-form key (matching TagLib's ASCII-only
        // PropertyMap::upper()) must replace cleanly without duplicating.
        try AudioTagWriter.write(url: m4aURL, updates: ["x_cafÉ": "美式"])
        let afterUpdate = try AudioTagReader.read(url: m4aURL)
        #expect(afterUpdate.rawProperties["X_CAFÉ"] == ["美式"])
        #expect(afterUpdate.rawProperties[colonKey] == ["a:b:c"])
        let bytesAfterUpdate = try Data(contentsOf: m4aURL)
        #expect(bytesAfterUpdate.range(of: Data("拿铁☕".utf8)) == nil)
        #expect(bytesAfterUpdate.range(of: Data("美式".utf8)) != nil)
    }

    @Test("AudioTagKeys.expandUpdates 结果确定且大小写与别名优先级一致")
    func expandUpdatesIsDeterministicWithCleanPrecedence() {
        let baseline = AudioTagKeys.expandUpdates([
            " title ": "padded",
            "title": "lower",
            "TITLE": "UPPER",
            "uslt": "lower-legacy",
            "USLT": "upper-legacy",
            "lyrics": "lower-lyrics",
            "LYRICS": "canonical-lyrics",
            "custom": "lower-custom",
            "CUSTOM": "UPPER-custom",
            "   ": "ignored",
        ])

        #expect(baseline["TITLE"] == "UPPER")
        #expect(baseline["TIT2"] == "")
        #expect(baseline["LYRICS"] == "canonical-lyrics")
        #expect(baseline["USLT"] == "")
        #expect(baseline["uslt"] == nil)
        #expect(baseline["UNSYNCED LYRICS"] == "")
        #expect(baseline["LYRIC"] == "")
        #expect(baseline["LYRICSENG"] == "")
        #expect(baseline["CUSTOM"] == "UPPER-custom")
        #expect(baseline["custom"] == nil)
        #expect(baseline[""] == nil)

        // Standalone legacy alias without canonical key remains intact.
        let standaloneAlias = AudioTagKeys.expandUpdates([
            "UNSYNCED LYRICS": "legacy-1",
            "USLT": "legacy-2",
        ])
        #expect(standaloneAlias["UNSYNCED LYRICS"] == "legacy-1")
        #expect(standaloneAlias["USLT"] == "legacy-2")

        // Repeated runs with freshly constructed dictionaries must match identically.
        let inputs: [(String, String)] = [
            ("title", "lower"),
            ("Title", "mixed"),
            (" title ", "padded"),
            ("LYRICS", "main"),
            ("uslt", "stale"),
            ("customKey", "v1"),
            ("CUSTOMKEY", "v2"),
        ]
        let expected = AudioTagKeys.expandUpdates(Dictionary(uniqueKeysWithValues: inputs))
        #expect(expected["TITLE"] == "mixed")
        #expect(expected["LYRICS"] == "main")
        #expect(expected["USLT"] == "")
        #expect(expected["uslt"] == nil)
        #expect(expected["CUSTOMKEY"] == "v2")
        #expect(expected["customKey"] == nil)

        for _ in 0..<50 {
            let shuffled = inputs.shuffled()
            let actual = AudioTagKeys.expandUpdates(Dictionary(uniqueKeysWithValues: shuffled))
            #expect(actual == expected)
        }
    }

    @Test("无 chunk 的畸形 WAV 拒绝写入且不修改原文件", arguments: [UInt32(4), UInt32(36)])
    func chunklessWavRejectedLoudly(declaredSize: UInt32) throws {
        let dir = try makeTempDir("goco-p1-wav-chunkless")
        defer { try? FileManager.default.removeItem(at: dir) }
        let wavURL = dir.appendingPathComponent("chunkless.wav")
        let originalBytes = makeChunklessWAV(declaredSize: declaredSize)
        try originalBytes.write(to: wavURL)

        #expect(throws: AudioTagError.writeFailed(path: wavURL.path)) {
            try AudioTagWriter.write(url: wavURL, updates: ["TITLE": "Should Fail"])
        }
        #expect(try Data(contentsOf: wavURL) == originalBytes)
        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries == ["chunkless.wav"])
    }

    @Test("0444 只读音频文件可写入标签并恢复原权限", arguments: ["mp3", "flac", "m4a"])
    func readOnly0444FileWriteAndRestoreMode(ext: String) throws {
        let dir = try makeTempDir("goco-p1-readonly-\(ext)")
        defer {
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
                for name in entries {
                    let path = dir.appendingPathComponent(name).path
                    path.withCString { _ = Darwin.chmod($0, 0o644) }
                }
            }
            try? FileManager.default.removeItem(at: dir)
        }

        let fileURL = try copyFixture(named: ext, to: dir)
        let chmodOK = fileURL.path.withCString { Darwin.chmod($0, 0o444) == 0 }
        #expect(chmodOK)
        #expect(try posixMode(of: fileURL) == 0o444)

        try AudioTagWriter.write(
            url: fileURL,
            updates: [
                "TITLE": "只读写入测试",
                "ARTIST": "GoCo 回归",
            ]
        )

        #expect(try posixMode(of: fileURL) == 0o444)
        let tag = try AudioTagReader.read(url: fileURL)
        #expect(tag.title == "只读写入测试")
        #expect(tag.artist == "GoCo 回归")
        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries == ["sample.\(ext)"])
    }

    @Test("并发写入 0444 只读文件保持 Darwin.rename 原子性且无死锁")
    func concurrentReadOnlyWritesDoNotDeadlock() throws {
        let dir = try makeTempDir("goco-p1-readonly-concurrent")
        defer {
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
                for name in entries {
                    let path = dir.appendingPathComponent(name).path
                    path.withCString { _ = Darwin.chmod($0, 0o644) }
                }
            }
            try? FileManager.default.removeItem(at: dir)
        }

        let formats = ["mp3", "flac", "m4a"]
        let fileURLs = try (0..<8).map { index in
            let ext = formats[index % formats.count]
            let url = try copyFixture(named: ext, to: dir, as: "ro-\(index).\(ext)")
            #expect(url.path.withCString { Darwin.chmod($0, 0o444) == 0 })
            return url
        }

        let condition = NSCondition()
        var ready = 0
        var finished = 0
        var errors = [Error]()
        let total = fileURLs.count

        for (index, url) in fileURLs.enumerated() {
            Thread {
                condition.lock()
                ready += 1
                if ready == total {
                    condition.broadcast()
                } else {
                    while ready < total {
                        condition.wait()
                    }
                }
                condition.unlock()

                var captured: Error?
                do {
                    try AudioTagWriter.write(url: url, updates: ["TITLE": "并发只读-\(index)"])
                    #expect(try self.posixMode(of: url) == 0o444)
                    #expect(try AudioTagReader.read(url: url).title == "并发只读-\(index)")
                } catch {
                    captured = error
                }

                condition.lock()
                if let captured { errors.append(captured) }
                finished += 1
                if finished == total { condition.broadcast() }
                condition.unlock()
            }.start()
        }

        let deadline = Date().addingTimeInterval(30)
        condition.lock()
        while finished < total && condition.wait(until: deadline) {}
        let done = finished == total
        let firstError = errors.first
        condition.unlock()

        #expect(done)
        if let firstError { throw firstError }
    }

    @Test("LocalTagEditCoordinator 按 trackID 串行化并发编辑并在异常或取消后释放队列")
    func localTagEditCoordinatorSerializesPerTrackAndCleansUp() async throws {
        let root = try makeTempDir("goco-p1-coordinator")
        defer { try? FileManager.default.removeItem(at: root) }

        let libraryDir = root.appendingPathComponent("library", isDirectory: true)
        let playlistDir = root.appendingPathComponent("playlists", isDirectory: true)
        let sourceURL = try #require(
            Bundle.module.url(forResource: "offline", withExtension: "mp3", subdirectory: "Fixtures")
        )

        let importer = LocalAudioImporter(libraryDirectory: libraryDir, metadataReader: TagLibMetadataReader())
        let imported = try await importer.importFile(at: sourceURL)
        let library = LocalTrackLibrary(directory: libraryDir)
        let original = await library.recordImport(imported, format: .mp3)

        let playlistStore = GoCoPlaylistStore(directory: playlistDir)
        let playlist = await playlistStore.create(
            name: "Serialized Edits",
            members: [GoCoPlaylistMember(record: original)]
        )

        let eventOrder = OSAllocatedUnfairLock<[String]>(initialState: [])
        let updatedRecords = try await withThrowingTaskGroup(of: LocalTrackRecord.self) { group in
            for i in 1...5 {
                group.addTask {
                    try await LocalTagEditCoordinator.apply(
                        trackID: original.id,
                        updates: ["TITLE": "并发标题-\(i)"],
                        library: library,
                        playlistStore: playlistStore,
                        onPlaylistsUpdated: { ids in
                            eventOrder.withLock { $0.append("done-\(i):\(ids)") }
                        }
                    )
                }
            }
            var results = [LocalTrackRecord]()
            for try await record in group {
                results.append(record)
            }
            return results
        }

        #expect(updatedRecords.count == 5)
        #expect(eventOrder.withLock { $0.count } == 5)

        let audioURL = original.audioURL(in: libraryDir)
        let onDiskHash = try LocalAudioImporter.streamedContentHash(of: audioURL)
        let onDiskTag = try AudioTagReader.read(url: audioURL)
        let persistedRecord = try #require(await library.record(for: original.id))
        let persistedPlaylist = try #require(await playlistStore.playlist(id: playlist.id))
        let persistedMember = try #require(persistedPlaylist.members.first)

        #expect(persistedRecord.assetHash == onDiskHash)
        #expect(persistedMember.assetHash == onDiskHash)
        #expect(persistedRecord.track.name == onDiskTag.title)
        #expect(persistedMember.title == onDiskTag.title)
        #expect(persistedPlaylist.version == playlist.version + 5)

        // Throwing call (invalid trackID) must release its slot cleanly.
        await #expect(throws: LocalTagEditError.trackNotFound(-999999)) {
            _ = try await LocalTagEditCoordinator.apply(
                trackID: -999999,
                updates: ["TITLE": "Missing"],
                library: library,
                playlistStore: playlistStore
            )
        }

        // Pre-cancelled task must fail with CancellationError without blocking later edits.
        let cancelledTask = Task {
            try await LocalTagEditCoordinator.apply(
                trackID: original.id,
                updates: ["TITLE": "ShouldNotApply"],
                library: library,
                playlistStore: playlistStore
            )
        }
        cancelledTask.cancel()
        do {
            _ = try await cancelledTask.value
            Issue.record("Expected cancelled task to throw CancellationError")
        } catch is CancellationError {
            // Expected.
        }

        let afterCleanup = try await LocalTagEditCoordinator.apply(
            trackID: original.id,
            updates: ["TITLE": "最终标题"],
            library: library,
            playlistStore: playlistStore
        )
        #expect(afterCleanup.track.name == "最终标题")
        #expect(afterCleanup.assetHash == (try LocalAudioImporter.streamedContentHash(of: audioURL)))
    }
}
