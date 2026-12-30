// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import GoCoAudioTag
@testable import GoCoCore
@testable import GoCoMusicKit

@Suite("P0 Storage and AudioTag Fixes")
struct P0StorageAndAudioTagTests {
    private static func makeSyntheticJPEG(size: Int) -> Data {
        precondition(size >= 22)
        var data = Data([
            0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01,
            0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
        ])
        let payloadCount = size - data.count - 2
        var payload = Data(count: payloadCount)
        for index in 0..<payloadCount {
            payload[index] = UInt8(truncatingIfNeeded: (index * 31 + 17) & 0xFF)
        }
        data.append(payload)
        data.append(contentsOf: [0xFF, 0xD9])
        return data
    }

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

    @Test("P0-1: localLibrary 不可删除且与 library 路径分离")
    @MainActor
    func localLibraryIsProtectedFromLibraryClear() throws {
        #expect(AppDataKind.localLibrary.isDeletable == false)
        #expect(StorageItem.appData(.localLibrary).isDeletable == false)
        #expect(AppDataKind.library.isDeletable == true)
        #expect(AppDataKind.visible.contains(.localLibrary))

        let locations = StorageSpaceModel.appDataLocations
        let kindByName = Dictionary(
            locations.map { ($0.url.lastPathComponent, $0.kind) },
            uniquingKeysWith: { first, _ in first }
        )
        #expect(kindByName["playlists"] == .library)
        #expect(kindByName["platform-catalog.json"] == .library)
        #expect(kindByName["LocalLibrary"] == .localLibrary)
        #expect(kindByName["GoCoPlaylists"] == .localLibrary)

        // Verify deleting .library paths leaves LocalLibrary and GoCoPlaylists intact.
        let support = try makeTempDir("goco-p0-storage")
        defer { try? FileManager.default.removeItem(at: support) }
        let playlists = support.appendingPathComponent("playlists")
        let catalog = support.appendingPathComponent("platform-catalog.json")
        let localLibrary = support.appendingPathComponent("LocalLibrary")
        let gocoPlaylists = support.appendingPathComponent("GoCoPlaylists")

        for dir in [playlists, localLibrary, gocoPlaylists] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let snapshotFile = playlists.appendingPathComponent("snapshot.json")
        let localSong = localLibrary.appendingPathComponent("imported.flac")
        let userPlaylist = gocoPlaylists.appendingPathComponent("favorites.json")
        for file in [snapshotFile, catalog, localSong, userPlaylist] {
            try Data("payload".utf8).write(to: file)
        }

        let libraryRelativeNames = locations
            .filter { $0.kind == .library }
            .map { $0.url.lastPathComponent }
        let libraryTargets = libraryRelativeNames.map { support.appendingPathComponent($0) }
        let failed = StorageSpaceModel.remove(libraryTargets)

        #expect(!failed)
        #expect(!FileManager.default.fileExists(atPath: snapshotFile.path))
        #expect(!FileManager.default.fileExists(atPath: catalog.path))
        #expect(FileManager.default.fileExists(atPath: localSong.path))
        #expect(FileManager.default.fileExists(atPath: userPlaylist.path))
    }

    @Test("P0-15: CheckedFdIOStream 大块插入、缩减、截断与重写往返", arguments: ["mp3", "flac", "m4a"])
    func checkedStreamMultiChunkInsertRemoveTruncateRoundTrip(ext: String) throws {
        let dir = try makeTempDir("goco-p0-stream-\(ext)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = try copyFixture(named: ext, to: dir)

        let baseline = try AudioTagReader.read(url: fileURL)
        #expect(baseline.sampleRate > 0)
        #expect(baseline.channels > 0)

        // > 2x 64 KB buffer to exercise multi-chunk backward-shift insert().
        let largeCover = AudioPicture(
            data: Self.makeSyntheticJPEG(size: 160 * 1024),
            mimeType: "image/jpeg",
            description: "",
            pictureType: "Front Cover"
        )
        let smallCover = AudioPicture(
            data: Self.makeSyntheticJPEG(size: 1024),
            mimeType: "image/jpeg",
            description: "",
            pictureType: "Front Cover"
        )

        try AudioTagWriter.write(
            url: fileURL,
            updates: [
                "TITLE": "大封面测试",
                "ARTIST": "GoCo 回归",
                "LYRICS": "[00:00.00]第一行\n[00:03.00]第二行",
            ],
            pictures: [largeCover]
        )
        let afterInsert = try AudioTagReader.read(url: fileURL)
        #expect(afterInsert.title == "大封面测试")
        #expect(afterInsert.artist == "GoCo 回归")
        #expect(afterInsert.sampleRate == baseline.sampleRate)
        #expect(afterInsert.channels == baseline.channels)
        #expect(afterInsert.frontCover?.data == largeCover.data)

        // Shrink cover to exercise insert(data.size < replace) -> removeBlock() + truncate().
        try AudioTagWriter.write(
            url: fileURL,
            updates: ["TITLE": "缩减封面测试"],
            pictures: [smallCover]
        )
        let afterShrink = try AudioTagReader.read(url: fileURL)
        #expect(afterShrink.title == "缩减封面测试")
        #expect(afterShrink.artist == "GoCo 回归")
        #expect(afterShrink.sampleRate == baseline.sampleRate)
        #expect(afterShrink.channels == baseline.channels)
        #expect(afterShrink.frontCover?.data == smallCover.data)

        // Remove cover entirely and rewrite title.
        try AudioTagWriter.write(
            url: fileURL,
            updates: ["TITLE": "清空封面测试"],
            pictures: []
        )
        let afterClear = try AudioTagReader.read(url: fileURL)
        #expect(afterClear.title == "清空封面测试")
        #expect(afterClear.artist == "GoCo 回归")
        #expect(afterClear.sampleRate == baseline.sampleRate)
        #expect(afterClear.channels == baseline.channels)
        #expect(afterClear.pictures.isEmpty)
    }

    @Test("P0-16: 并发读写压力测试（TagLib 静态预热安全）")
    func concurrentReadWriteStressTest() throws {
        let dir = try makeTempDir("goco-p0-concurrent")
        defer { try? FileManager.default.removeItem(at: dir) }

        let formats = ["mp3", "flac", "m4a"]
        let cover = AudioPicture(
            data: Self.makeSyntheticJPEG(size: 4 * 1024),
            mimeType: "image/jpeg",
            description: "",
            pictureType: "Front Cover"
        )
        let fileURLs = try (0..<12).map { index in
            let ext = formats[index % formats.count]
            return try copyFixture(named: ext, to: dir, as: "track-\(index).\(ext)")
        }

        // Spawn 12 dedicated OS threads (with an NSCondition barrier) so all readers
        // and writers truly contend on TagLib initialization without starving GCD or
        // Swift's cooperative pool (where Foundation.FileManager.replaceItemAt can stall).
        let condition = NSCondition()
        var readyCount = 0
        var finishedCount = 0
        var errors = [Error]()
        let total = fileURLs.count

        for (index, url) in fileURLs.enumerated() {
            let thread = Thread {
                condition.lock()
                readyCount += 1
                if readyCount == total {
                    condition.broadcast()
                } else {
                    while readyCount < total {
                        condition.wait()
                    }
                }
                condition.unlock()

                var capturedError: Error?
                do {
                    let title = "并发曲目-\(index)"
                    let artist = "艺术家-\(index)"
                    _ = try AudioTagReader.read(url: url, readPictures: false)
                    try AudioTagWriter.write(
                        url: url,
                        updates: [
                            "TITLE": title,
                            "ARTIST": artist,
                            "ALBUM": "压力测试专辑",
                        ],
                        pictures: [cover]
                    )
                    let readBack = try AudioTagReader.read(url: url)
                    #expect(readBack.title == title)
                    #expect(readBack.artist == artist)
                    #expect(readBack.frontCover?.data == cover.data)
                } catch {
                    capturedError = error
                }

                condition.lock()
                if let capturedError {
                    errors.append(capturedError)
                }
                finishedCount += 1
                if finishedCount == total {
                    condition.broadcast()
                }
                condition.unlock()
            }
            thread.start()
        }

        let deadline = Date().addingTimeInterval(30)
        condition.lock()
        while finishedCount < total && condition.wait(until: deadline) {}
        let allFinished = finishedCount == total
        let firstError = errors.first
        condition.unlock()

        #expect(allFinished)
        if let firstError {
            throw firstError
        }
    }
}
