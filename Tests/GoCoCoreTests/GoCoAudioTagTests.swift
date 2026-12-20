// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import GoCoAudioTag

@Suite("GoCo AudioTag Engine")
struct GoCoAudioTagTests {
    private static let minimalJPEG = Data([
        0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01,
        0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0xFF, 0xD9,
    ])

    private static let alternateJPEG = Data([
        0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01,
        0x01, 0x01, 0x00, 0x48, 0x00, 0x48, 0x00, 0x00, 0xFF, 0xD9,
    ])

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-audiotag-\(UUID().uuidString)", isDirectory: true)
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

    private func makeTruncatedWAV() -> Data {
        // Valid RIFF/WAVE header declaring a 1024-byte data chunk, but only 16 bytes follow.
        var data = Data()
        func appendLE32(_ v: UInt32) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }
        func appendLE16(_ v: UInt16) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 2))
        }
        data.append("RIFF".data(using: .ascii)!)
        appendLE32(36 + 1024)
        data.append("WAVE".data(using: .ascii)!)
        data.append("fmt ".data(using: .ascii)!)
        appendLE32(16)
        appendLE16(1) // PCM
        appendLE16(1) // mono
        appendLE32(44100)
        appendLE32(88200)
        appendLE16(2)
        appendLE16(16)
        data.append("data".data(using: .ascii)!)
        appendLE32(1024) // declared 1024 bytes
        data.append(Data(repeating: 0, count: 16)) // truncated!
        return data
    }

    @Test("MP3 / M4A / FLAC 完整标签、歌词与封面读写往返", arguments: ["mp3", "m4a", "flac"])
    func fullTagRoundTrip(ext: String) throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = try copyFixture(named: ext, to: dir)

        let cover = AudioPicture(
            data: Self.minimalJPEG,
            mimeType: "image/jpeg",
            description: "",
            pictureType: "Front Cover"
        )
        let lyrics = "[00:00.00]测试第一句\n[00:05.50]Second line"

        try AudioTagWriter.write(
            url: fileURL,
            updates: [
                "TITLE": "夜航船",
                "ARTIST": "GoCo 乐队",
                "ALBUM": "星海辑",
                "ALBUMARTIST": "GoCo 合辑",
                "GENRE": "Ambient",
                "DATE": "2026",
                "TRACKNUMBER": "3",
                "DISCNUMBER": "2",
                "COMMENT": "Round-trip test",
                "COMPOSER": "作曲人",
                "LYRICS": lyrics,
            ],
            pictures: [cover]
        )

        let tag = try AudioTagReader.read(url: fileURL)
        #expect(tag.title == "夜航船")
        #expect(tag.artist == "GoCo 乐队")
        #expect(tag.album == "星海辑")
        #expect(tag.albumArtist == "GoCo 合辑")
        #expect(tag.genre == "Ambient")
        #expect(tag.date == "2026")
        #expect(tag.trackNumber == "3")
        #expect(tag.discNumber == 2)
        #expect(tag.comment == "Round-trip test")
        #expect(tag.composer == "作曲人")
        #expect(tag.lyrics == lyrics)
        #expect(tag.sampleRate > 0)
        #expect(tag.channels > 0)

        let readCover = try #require(tag.frontCover)
        #expect(readCover.data == Self.minimalJPEG)

        let expectedSupport: AudioPictureSupport = (ext == "m4a") ? .coverOnly : .typed
        #expect(tag.pictureSupport == expectedSupport)

        // Reading without pictures returns empty pictures array.
        let withoutPictures = try AudioTagReader.read(url: fileURL, readPictures: false)
        #expect(withoutPictures.pictures.isEmpty)
        #expect(withoutPictures.title == "夜航船")
    }

    @Test("按魔数识别文件格式，忽略错误扩展名")
    func magicByteDetectionIgnoresWrongExtension() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let disguisedFlac = try copyFixture(named: "flac", to: dir, as: "actually-flac.mp3")
        try AudioTagWriter.write(url: disguisedFlac, updates: ["TITLE": "FLAC Disguised"])
        let flacTag = try AudioTagReader.read(url: disguisedFlac)
        #expect(flacTag.title == "FLAC Disguised")
        #expect(flacTag.pictureSupport == .typed)

        let disguisedM4a = try copyFixture(named: "m4a", to: dir, as: "actually-m4a.flac")
        try AudioTagWriter.write(url: disguisedM4a, updates: ["TITLE": "M4A Disguised"])
        let m4aTag = try AudioTagReader.read(url: disguisedM4a)
        #expect(m4aTag.title == "M4A Disguised")
        #expect(m4aTag.pictureSupport == .coverOnly)
    }

    @Test("帧级局部修补保留未修改的自定义标签", arguments: ["mp3", "flac"])
    func frameLevelPatchPreservesUntouchedCustomTag(ext: String) throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = try copyFixture(named: ext, to: dir)

        try AudioTagWriter.write(
            url: fileURL,
            updates: [
                "TITLE": "Initial Title",
                "GOCO_CUSTOM_NOTE": "keep-me-42",
            ]
        )
        // Patch only TITLE; GOCO_CUSTOM_NOTE must remain untouched.
        try AudioTagWriter.write(url: fileURL, updates: ["TITLE": "Patched Title"])

        let tag = try AudioTagReader.read(url: fileURL)
        #expect(tag.title == "Patched Title")
        let custom = try #require(tag.customFields.first(where: { $0.key == "GOCO_CUSTOM_NOTE" }))
        #expect(custom.value == "keep-me-42")
    }

    @Test("别名清理：写入 LYRICS 会清除 USLT 与 UNSYNCED LYRICS")
    func aliasCleanupClearsLegacyLyricsKeys() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let flacURL = try copyFixture(named: "flac", to: dir)

        // Seed legacy keys directly via expandUpdates bypass? Actually AudioTagWriter expands
        // LYRICS aliases, while writing raw custom aliases directly is allowed.
        let expanded = AudioTagKeys.expandUpdates(["LYRICS": "new lyrics"])
        #expect(expanded["LYRICS"] == "new lyrics")
        #expect(expanded["USLT"] == "")
        #expect(expanded["UNSYNCED LYRICS"] == "")
        #expect(expanded["LYRIC"] == "")
        #expect(expanded["LYRICSENG"] == "")

        // Also verify end-to-end on FLAC when UNSYNCED LYRICS / USLT exist as Vorbis comments.
        try AudioTagWriter.write(
            url: flacURL,
            updates: [
                "UNSYNCED LYRICS": "legacy unsynced",
                "USLT": "legacy uslt",
            ]
        )
        let before = try AudioTagReader.read(url: flacURL)
        #expect(before.rawProperties["UNSYNCED LYRICS"] != nil || before.rawProperties["USLT"] != nil)

        try AudioTagWriter.write(url: flacURL, updates: ["LYRICS": "canonical lyrics"])
        let after = try AudioTagReader.read(url: flacURL)
        #expect(after.lyrics == "canonical lyrics")
        #expect(after.rawProperties["UNSYNCED LYRICS"] == nil)
        #expect(after.rawProperties["USLT"] == nil)
    }

    @Test("MP4 仅允许单张无描述封面，拒绝多图或非封面类型")
    func mp4CoverOnlyConstraint() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let m4aURL = try copyFixture(named: "m4a", to: dir)
        let originalBytes = try Data(contentsOf: m4aURL)

        let front = AudioPicture(data: Self.minimalJPEG, mimeType: "image/jpeg", description: "", pictureType: "Front Cover")
        let back = AudioPicture(data: Self.alternateJPEG, mimeType: "image/jpeg", description: "", pictureType: "Back Cover")
        let described = AudioPicture(data: Self.minimalJPEG, mimeType: "image/jpeg", description: "Artist", pictureType: "Front Cover")

        #expect(throws: AudioTagError.self) {
            try AudioTagWriter.write(url: m4aURL, updates: [:], pictures: [front, back])
        }
        #expect(throws: AudioTagError.self) {
            try AudioTagWriter.write(url: m4aURL, updates: [:], pictures: [back])
        }
        #expect(throws: AudioTagError.self) {
            try AudioTagWriter.write(url: m4aURL, updates: [:], pictures: [described])
        }
        #expect(try Data(contentsOf: m4aURL) == originalBytes)
    }

    @Test("FLAC 拒绝超过 16MB 的封面，且所有格式拒绝空图片")
    func rejectsOversizedFlacCoverAndEmptyPicture() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let flacURL = try copyFixture(named: "flac", to: dir)
        let originalBytes = try Data(contentsOf: flacURL)

        let oversized = AudioPicture(
            data: Data(count: 0x100_0000), // 16 MB exact -> header + payload > 0xFFFFFF
            mimeType: "image/jpeg",
            description: "",
            pictureType: "Front Cover"
        )
        #expect(throws: AudioTagError.self) {
            try AudioTagWriter.write(url: flacURL, updates: [:], pictures: [oversized])
        }

        let empty = AudioPicture(data: Data(), mimeType: "image/jpeg", description: "", pictureType: "Front Cover")
        #expect(throws: AudioTagError.emptyPicture) {
            try AudioTagWriter.write(url: flacURL, updates: [:], pictures: [empty])
        }

        #expect(try Data(contentsOf: flacURL) == originalBytes)
    }

    @Test("截断的 WAV 拒绝写入，原子写入失败保持原文件字节不变且不留临时文件")
    func truncatedWavRejectedAtomically() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wavURL = dir.appendingPathComponent("truncated.wav")
        let originalBytes = makeTruncatedWAV()
        try originalBytes.write(to: wavURL)

        #expect(throws: AudioTagError.self) {
            try AudioTagWriter.write(url: wavURL, updates: ["TITLE": "Should Fail"])
        }

        #expect(try Data(contentsOf: wavURL) == originalBytes)
        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries == ["truncated.wav"])
    }

    @Test("评分往返：ID3v2 POPM 与 Vorbis RATING，并拒绝非法评分与文本评分键")
    func ratingRoundTripAndValidation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mp3URL = try copyFixture(named: "mp3", to: dir)
        try AudioTagWriter.write(url: mp3URL, updates: [:], rating: 4)
        #expect(try AudioTagReader.read(url: mp3URL).rating == 4)
        try AudioTagWriter.write(url: mp3URL, updates: [:], rating: 0)
        #expect(try AudioTagReader.read(url: mp3URL).rating == nil)

        let flacURL = try copyFixture(named: "flac", to: dir)
        try AudioTagWriter.write(url: flacURL, updates: [:], rating: 5)
        let flacTag = try AudioTagReader.read(url: flacURL)
        #expect(flacTag.rating == 5)
        #expect(flacTag.rawProperties["RATING"] == ["100"])
        try AudioTagWriter.write(url: flacURL, updates: [:], rating: 0)
        #expect(try AudioTagReader.read(url: flacURL).rating == nil)

        #expect(throws: AudioTagError.invalidRating(6)) {
            try AudioTagWriter.write(url: mp3URL, updates: [:], rating: 6)
        }
        #expect(throws: AudioTagError.ratingKeyNotAllowed("RATING")) {
            try AudioTagWriter.write(url: mp3URL, updates: ["RATING": "5"])
        }
        #expect(throws: AudioTagError.ratingKeyNotAllowed("popm")) {
            try AudioTagWriter.write(url: mp3URL, updates: ["popm": "255"])
        }
    }

    @Test("ID3v1 流派索引查询")
    func id3GenreLookup() {
        #expect(AudioTagReader.id3GenreName(index: 0) == "Blues")
        #expect(AudioTagReader.id3GenreName(index: -1) == nil)
        #expect(AudioTagReader.id3GenreName(index: 9999) == nil)
    }
}
