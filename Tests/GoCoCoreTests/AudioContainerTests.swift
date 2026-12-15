import Foundation
import Testing
@testable import GoCoMusicKit

@Suite("Audio container and quality validation")
struct AudioContainerTests {
    private func flac(sampleRate: UInt64, bitDepth: Int) -> Data {
        let info = (sampleRate << 44) | (UInt64(2 - 1) << 41)
            | (UInt64(bitDepth - 1) << 36)
        var header = Data("fLaC".utf8)
        header.append(contentsOf: [0, 0, 0, 34])
        header.append(Data(repeating: 0, count: 10))
        for shift in stride(from: 56, through: 0, by: -8) {
            header.append(UInt8((info >> UInt64(shift)) & 0xFF))
        }
        header.append(Data(repeating: 0, count: 16))
        return header
    }

    private func tagged(_ payload: Data, size: Int = 20) -> Data {
        var data = Data("ID3".utf8)
        data.append(contentsOf: [4, 0, 0, 0, 0, 0, UInt8(size)])
        data.append(Data(count: size))
        data.append(payload)
        return data
    }

    @Test func leadingBytesIdentifyEverySupportedContainer() {
        #expect(AudioContainer.sniff(Data("fLaC".utf8)) == .flac)
        #expect(AudioContainer.sniff(Data("ID3".utf8)) == .mp3)
        #expect(AudioContainer.sniff(Data([0xFF, 0xFB, 0x90, 0x00])) == .mp3)
        #expect(AudioContainer.sniff(Data([0xFF, 0xF1, 0x50, 0x80])) == .aac)
        #expect(AudioContainer.sniff(Data([0, 0, 0, 0x20]) + Data("ftypM4A ".utf8)) == .m4a)
        #expect(AudioContainer.sniff(Data("OggS".utf8)) == .ogg)
        #expect(AudioContainer.sniff(Data("RIFF".utf8) + Data(count: 4) + Data("WAVE".utf8)) == .wav)
        #expect(AudioContainer.sniff(Data("{\"code\":403}".utf8)) == nil)
    }

    @Test func id3TagBeforeFlacDoesNotHideRealFormat() {
        let payload = flac(sampleRate: 96_000, bitDepth: 24)
        let file = tagged(payload)
        #expect(AudioContainer.sniff(file) == .flac)
        #expect(AudioContainer.id3End([UInt8](file)) == 30)
        #expect(AudioQualityCheck.flacTier(header: file) == .hires)
    }

    @Test func flacResolutionComesFromStreamInfo() {
        #expect(AudioQualityCheck.flacTier(header: flac(sampleRate: 44_100, bitDepth: 16)) == .lossless)
        #expect(AudioQualityCheck.flacTier(header: flac(sampleRate: 48_000, bitDepth: 24)) == .hires)
        #expect(AudioQualityCheck.tier(
            header: flac(sampleRate: 96_000, bitDepth: 24),
            mimeType: "audio/x-ogg"
        ) == .hires)
    }

    @Test func trustedMimeDoesNotTurnErrorPageIntoTier() {
        #expect(AudioQualityCheck.tier(
            header: Data("<html>expired</html>".utf8),
            mimeType: "audio/mpeg",
            bitrate: 320_000
        ) == nil)
    }

    @Test func localHeaderSkipsTagForWholeFileFallback() throws {
        let payload = flac(sampleRate: 96_000, bitDepth: 24)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try tagged(payload).write(to: url)
        let header = try AudioContainer.audioHeader(from: url)
        #expect(AudioContainer.sniff(header) == .flac)
    }
}
