import Foundation
import Testing
import zlib
@testable import GoCoMusicKit

@Suite("Watch arm64_32 Numeric & ID Safety")
struct WatchArm64_32SafetyTests {

    @Test("roundedNonNegativeInt clamps non-finite, negative and oversized values")
    func roundedNonNegativeIntClampsValues() {
        #expect(SafeNumericConversion.roundedNonNegativeInt(42.4) == 42)
        #expect(SafeNumericConversion.roundedNonNegativeInt(42.5) == 43)
        #expect(SafeNumericConversion.roundedNonNegativeInt(0) == 0)
        #expect(SafeNumericConversion.roundedNonNegativeInt(-1.9) == 0)
        #expect(SafeNumericConversion.roundedNonNegativeInt(.nan) == 0)
        #expect(SafeNumericConversion.roundedNonNegativeInt(.infinity) == 0)
        #expect(SafeNumericConversion.roundedNonNegativeInt(-.infinity) == 0)
        #expect(SafeNumericConversion.roundedNonNegativeInt(Double(Int32.max)) == SafeNumericConversion.maxInt32CompatibleValue)
        #expect(SafeNumericConversion.roundedNonNegativeInt(Double(Int32.max) - 0.4) == SafeNumericConversion.maxInt32CompatibleValue)
        #expect(SafeNumericConversion.roundedNonNegativeInt(1e15) == SafeNumericConversion.maxInt32CompatibleValue)
        #expect(SafeNumericConversion.roundedNonNegativeInt(.greatestFiniteMagnitude) == SafeNumericConversion.maxInt32CompatibleValue)
    }

    @Test("clampedInt clamps non-finite and oversized signed values")
    func clampedIntBoundsValues() {
        #expect(SafeNumericConversion.clampedInt(42.9) == 42)
        #expect(SafeNumericConversion.clampedInt(-42.9) == -42)
        #expect(SafeNumericConversion.clampedInt(0) == 0)
        #expect(SafeNumericConversion.clampedInt(.nan) == 0)
        #expect(SafeNumericConversion.clampedInt(.infinity) == 0)
        #expect(SafeNumericConversion.clampedInt(-.infinity) == 0)
        #expect(SafeNumericConversion.clampedInt(1e15) == SafeNumericConversion.maxInt32CompatibleValue)
        #expect(SafeNumericConversion.clampedInt(-1e15) == -SafeNumericConversion.maxInt32CompatibleValue)
        #expect(SafeNumericConversion.clampedInt(.greatestFiniteMagnitude) == SafeNumericConversion.maxInt32CompatibleValue)
        #expect(SafeNumericConversion.clampedInt(-.greatestFiniteMagnitude) == -SafeNumericConversion.maxInt32CompatibleValue)
    }

    @Test("roundedInt rounds finite values and clamps non-finite and oversized values")
    func roundedIntBoundsValues() {
        #expect(SafeNumericConversion.roundedInt(42.4) == 42)
        #expect(SafeNumericConversion.roundedInt(42.6) == 43)
        #expect(SafeNumericConversion.roundedInt(-5.4) == -5)
        #expect(SafeNumericConversion.roundedInt(-5.6) == -6)
        #expect(SafeNumericConversion.roundedInt(0) == 0)
        #expect(SafeNumericConversion.roundedInt(.nan) == 0)
        #expect(SafeNumericConversion.roundedInt(.infinity) == 0)
        #expect(SafeNumericConversion.roundedInt(-.infinity) == 0)
        #expect(SafeNumericConversion.roundedInt(1e15) == SafeNumericConversion.maxInt32CompatibleValue)
        #expect(SafeNumericConversion.roundedInt(-1e15) == -SafeNumericConversion.maxInt32CompatibleValue)
    }

    @Test("int64Seconds clamps non-finite and extreme dates")
    func int64SecondsClampsDates() {
        let normal = Date(timeIntervalSince1970: 1_767_320_000.8)
        #expect(SafeNumericConversion.int64Seconds(from: normal) == 1_767_320_000)
        #expect(SafeNumericConversion.int64Seconds(from: Date(timeIntervalSince1970: -12.9)) == -12)
        #expect(SafeNumericConversion.int64Seconds(from: Date(timeIntervalSinceReferenceDate: .nan)) == 0)
        #expect(SafeNumericConversion.int64Seconds(from: Date(timeIntervalSinceReferenceDate: .infinity)) == 0)
        #expect(SafeNumericConversion.int64Seconds(from: Date(timeIntervalSinceReferenceDate: -.infinity)) == 0)
        #expect(SafeNumericConversion.int64Seconds(from: Date(timeIntervalSince1970: 1e30)) == 9_000_000_000_000_000_000)
        #expect(SafeNumericConversion.int64Seconds(from: Date(timeIntervalSince1970: -1e30)) == -9_000_000_000_000_000_000)
    }

    @Test("mapInt64ID simulates 32-bit Int32 bounds")
    func mapInt64IDSimulatesInt32Bounds() {
        let min32 = Int64(Int32.min)
        let max32 = Int64(Int32.max)
        var fallbackInputs: [Int64] = []

        let insideValues: [Int64] = [min32, -123, 0, 12345, max32]
        for value in insideValues {
            let mapped = SafeNumericConversion.mapInt64ID(
                value,
                maxExactInt: max32,
                minExactInt: min32
            ) { raw in
                fallbackInputs.append(raw)
                return -1
            }
            #expect(mapped == Int(value))
        }
        #expect(fallbackInputs.isEmpty)

        let outsideValues: [Int64] = [max32 + 1, 5_000_000_000, min32 - 1]
        for value in outsideValues {
            let expected = PlatformMusicAPI.watchIdentifier(key: "netease:song:\(value)")
            let mapped = SafeNumericConversion.mapInt64ID(
                value,
                maxExactInt: max32,
                minExactInt: min32
            ) { raw in
                fallbackInputs.append(raw)
                return PlatformMusicAPI.watchIdentifier(key: "netease:song:\(raw)")
            }
            #expect(mapped == expected)
            #expect(Int32(exactly: mapped) != nil)
        }
        #expect(fallbackInputs == outsideValues)
    }

    @Test("Formatters.duration and longDuration handle non-finite, extreme, positive and negative values")
    func formattersHandleEdgeCases() {
        #expect(Formatters.duration(.nan) == "0:00")
        #expect(Formatters.duration(.infinity) == "0:00")
        #expect(Formatters.duration(-.infinity) == "0:00")
        #expect(Formatters.duration(125.6) == "2:06")
        #expect(Formatters.duration(-5) == "0:-5")
        #expect(Formatters.duration(1e15) == "35791394:07")

        #expect(Formatters.longDuration(.nan).contains("0"))
        #expect(Formatters.longDuration(.infinity).contains("0"))
        #expect(Formatters.longDuration(-.infinity).contains("0"))
        let hugeLong = Formatters.longDuration(1e15)
        let normalizedHugeLong = hugeLong
            .replacingOccurrences(of: Locale.current.groupingSeparator ?? ",", with: "")
            .replacingOccurrences(of: ",", with: "")
        #expect(normalizedHugeLong.contains("596523"))
        #expect(hugeLong.contains("14"))
        #expect(Formatters.longDuration(3665).contains("1"))
        #expect(Formatters.longDuration(-120).contains("-2"))
    }

    @Test("Track and PlaylistSummary decode normal and 64-bit IDs without error")
    func decodeNormalAndInt64IDs() throws {
        let decoder = JSONDecoder()

        let normalTrackJSON = #"{"id":12345,"name":"Normal","dt":180000,"ar":[{"id":10,"name":"A"}],"al":{"id":20,"name":"B"}}"#
        let normalTrack = try decoder.decode(Track.self, from: Data(normalTrackJSON.utf8))
        #expect(normalTrack.id == 12345)
        #expect(normalTrack.artists.first?.id == 10)
        #expect(normalTrack.album.id == 20)

        let hugeTrackID: Int64 = 5_000_000_000
        let hugeTrackJSON = #"{"id":\#(hugeTrackID),"name":"Huge","dt":180000,"ar":[{"id":5000000001,"name":"A"}],"al":{"id":5000000002,"name":"B"}}"#
        let hugeTrack = try decoder.decode(Track.self, from: Data(hugeTrackJSON.utf8))
        #expect(hugeTrack.id == Int(exactly: hugeTrackID) ?? PlatformMusicAPI.watchIdentifier(key: "netease:song:\(hugeTrackID)"))

        let normalPlaylistJSON = #"{"id":67890,"name":"Normal PL","trackCount":5}"#
        let normalPlaylist = try decoder.decode(PlaylistSummary.self, from: Data(normalPlaylistJSON.utf8))
        #expect(normalPlaylist.id == 67890)

        let hugePlaylistID: Int64 = 9_876_543_210
        let hugePlaylistJSON = #"{"id":\#(hugePlaylistID),"name":"Huge PL","trackCount":10}"#
        let hugePlaylist = try decoder.decode(PlaylistSummary.self, from: Data(hugePlaylistJSON.utf8))
        #expect(hugePlaylist.id == Int(exactly: hugePlaylistID) ?? PlatformMusicAPI.watchPlaylistIdentifier(hugePlaylistID))
    }

    @Test("QQMusicCollectionTransport.qimeiTimestamps avoids 32-bit timestamp * 1000 overflow")
    func qimeiTimestampsAvoidOverflow() {
        let crashDate = Date(timeIntervalSince1970: 1_798_884_883.9672)
        let normal = QQMusicCollectionTransport.qimeiTimestamps(for: crashDate)
        #expect(normal.seconds == 1_798_884_883)
        #expect(normal.milliseconds == 1_798_884_883_000)

        let nanResult = QQMusicCollectionTransport.qimeiTimestamps(for: Date(timeIntervalSinceReferenceDate: .nan))
        #expect(nanResult.seconds == 0)
        #expect(nanResult.milliseconds == 0)

        let futureResult = QQMusicCollectionTransport.qimeiTimestamps(for: .distantFuture)
        #expect(futureResult.seconds > 0)
        #expect(futureResult.milliseconds > 0)
    }

    @Test("QQMusicLyricDecoder.decompressZlib succeeds without Int(uInt.max) trap")
    func qqMusicLyricDecompressZlibWorks() {
        let payload = Data("hello goco watchOS arm64_32".utf8)
        var destLen = compressBound(uLong(payload.count))
        var compressed = Data(count: Int(destLen))
        let status = compressed.withUnsafeMutableBytes { destPtr in
            payload.withUnsafeBytes { srcPtr in
                compress(
                    destPtr.bindMemory(to: Bytef.self).baseAddress,
                    &destLen,
                    srcPtr.bindMemory(to: Bytef.self).baseAddress,
                    uLong(payload.count)
                )
            }
        }
        #expect(status == Z_OK)
        compressed.count = Int(destLen)
        #expect(QQMusicLyricDecoder.decompressZlib(compressed) == payload)
    }

    @Test("QishuiPlayedMedia handles NaN, infinity and oversized positions safely")
    func qishuiPlayedMediaHandlesExtremeValues() {
        let song = ProviderSong(
            id: 1,
            name: "Qishui",
            artists: "Artist",
            album: "Album",
            coverURL: nil,
            duration: 1e15,
            source: .qishui,
            qishui: QishuiTrackReference(trackID: "q1")
        )
        let track = Track(id: 1, song: song, artists: [ArtistRef(id: 1, name: "Artist")], album: AlbumRef(id: 1, name: "Album", picUrl: nil))

        #expect(QishuiPlayedMedia(track: track, position: .nan) == nil)
        #expect(QishuiPlayedMedia(track: track, position: .infinity) == nil)

        let huge = QishuiPlayedMedia(track: track, position: 1e15)
        #expect(huge != nil)
        #expect(huge?.duration == SafeNumericConversion.nonNegativeInt(track.duration))
        #expect(huge?.milliseconds == SafeNumericConversion.maxInt32CompatibleValue)
    }

    @Test("EmbeddedLyricsConverter handles huge LRC timestamps without overflow")
    func embeddedLyricsConverterHandlesHugeTimestamps() {
        let result = EmbeddedLyricsConverter.convert("[99999:00.00]test")
        #expect(result?.lrc?.lyric?.contains("test") == true)
    }
}
