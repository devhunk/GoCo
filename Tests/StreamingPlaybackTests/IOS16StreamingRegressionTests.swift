import AVFoundation
import AudioToolbox
import XCTest
@testable import DeckHarness

final class IOS16StreamingRegressionTests: XCTestCase {
    func testAudioPlaybackFormatRejectsInvalidURL() async {
        let missing = URL(fileURLWithPath: "/tmp/goco-does-not-exist-\(UUID().uuidString).mp3")
        let format = await AudioPlaybackFormat.load(from: missing)
        XCTAssertNil(format)
    }

    func testAudioPlaybackFormatClampsMultiChannelToStereo() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-multich-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }

        guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A) else {
            throw XCTSkip("Cannot construct 5.1 AVAudioChannelLayout on this host")
        }
        let sourceFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            interleaved: false,
            channelLayout: layout
        )
        guard let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: 1024) else {
            throw XCTSkip("Cannot allocate 5.1 AVAudioPCMBuffer on this host")
        }
        buffer.frameLength = 1024
        let file = try AVAudioFile(
            forWriting: url,
            settings: sourceFormat.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        try file.write(from: buffer)

        let loaded = await AudioPlaybackFormat.load(from: url)
        XCTAssertNotNil(loaded)
        XCTAssertLessThanOrEqual(loaded?.channelCount ?? 99, 2)
        XCTAssertEqual(loaded?.sampleRate, 48_000)
    }

    func testAudioRendererContextCapsHiResBufferAndClampsThresholds() throws {
        let hiRes = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 192_000,
            channels: 2,
            interleaved: true
        ))
        let config = AudioPlayerConfiguration(
            flushQueueOnSeek: true,
            bufferSizeInSeconds: 16,
            secondsRequiredToStartPlaying: 12,
            gracePeriodAfterSeekInSeconds: 10,
            secondsRequiredToStartPlayingAfterBufferUnderrun: 15,
            enableLogs: false
        )
        let context = AudioRendererContext(configuration: config, outputAudioFormat: hiRes)
        defer { context.clean() }

        let totalBytes = Int(context.bufferContext.totalFrameCount) * Int(context.bufferContext.sizeInBytes)
        #if os(iOS)
        XCTAssertLessThanOrEqual(totalBytes, 12 * 1_024 * 1_024)
        #else
        XCTAssertLessThanOrEqual(totalBytes, 24 * 1_024 * 1_024)
        #endif
        let maxThreshold = Double(context.bufferContext.totalFrameCount) * 0.75 + 0.001
        XCTAssertLessThanOrEqual(context.framesRequiredToStartPlaying, maxThreshold)
        XCTAssertLessThanOrEqual(context.framesRequiredAfterRebuffering, maxThreshold)
        XCTAssertLessThanOrEqual(context.framesRequiredForDataAfterSeekPlaying, maxThreshold)
    }

    func testFileAudioSourceDeinitClosesStreamCleanly() throws {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-file-src-\(UUID().uuidString).mp3")
        try Data(repeating: 0x55, count: 4096).write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }

        let queue = DispatchQueue(label: "test.file.source.deinit")
        autoreleasepool {
            let source = FileAudioSource(url: temp, underlyingQueue: queue)
            source.seek(at: 0)
            // Intentionally drop without calling close() manually.
            _ = source.length
        }
        queue.sync {}
    }
}
