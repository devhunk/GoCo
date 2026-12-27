import AVFoundation
import AudioToolbox
import XCTest
@testable import DeckHarness

private final class DummyStreamSource: CoreAudioStreamSource {
    var position: Int = 0
    var length: Int = 0
    weak var delegate: AudioStreamSourceDelegate?
    let audioFileHint: AudioFileTypeID = kAudioFileMP3Type
    let underlyingQueue = DispatchQueue(label: "dummy.stream.source")

    func close() {}
    func suspend() {}
    func resume() {}
    func seek(at offset: Int) { position = offset }
}

final class AudioConcurrencyRegressionTests: XCTestCase {
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44100, channels: 2, interleaved: true)!

    private func makeHarness(bufferSeconds: Double = 1.0) -> (AudioPlayerContext, AudioRendererContext, AudioPlayerRenderProcessor) {
        let config = AudioPlayerConfiguration(bufferSizeInSeconds: bufferSeconds)
        let playerContext = AudioPlayerContext()
        let rendererContext = AudioRendererContext(configuration: config, outputAudioFormat: format)
        let processor = AudioPlayerRenderProcessor(
            playerContext: playerContext,
            rendererContext: rendererContext,
            outputAudioFormat: format.basicStreamDescription
        )
        playerContext.setInternalState(to: .playing)
        return (playerContext, rendererContext, processor)
    }

    private func makeEntry(_ id: String, lastFrameQueued: Int, queued: Int? = nil) -> AudioEntry {
        let entry = AudioEntry(source: DummyStreamSource(), entryId: AudioEntryId(id: id), outputAudioFormat: format)
        entry.lock.withLock {
            entry.framesState.queued = queued ?? lastFrameQueued
            entry.framesState.lastFrameQueued = lastFrameQueued
            entry.framesState.played = 0
        }
        return entry
    }

    /// Critical #3: If `audioFinishedPlaying` does not synchronously replace
    /// `audioPlayingEntry`, `inRender` must NOT spin forever on the RT thread.
    func testInRenderBreaksWhenFinishedCallbackLeavesSameEntry() {
        let (playerContext, rendererContext, processor) = makeHarness()
        defer { rendererContext.clean() }

        let entry = makeEntry("track-1", lastFrameQueued: 100)
        playerContext.entriesLock.withLock { playerContext.audioPlayingEntry = entry }
        rendererContext.lock.withLock {
            rendererContext.bufferContext.frameStartIndex = 0
            rendererContext.bufferContext.frameUsedCount = 256
        }

        var finishCalls = 0
        processor.audioFinishedPlaying = { _ in
            finishCalls += 1
            // Intentionally leave playerContext.audioPlayingEntry unchanged.
        }

        let result = processor.inRender(inNumberFrames: 256)
        XCTAssertNotNil(result)
        XCTAssertEqual(finishCalls, 1)
        XCTAssertEqual(entry.framesPlayed, 100)
    }

    /// Critical #3: If the next entry swapped in by `audioFinishedPlaying` has
    /// zero remaining frames, `inRender` must break instead of looping forever.
    func testInRenderBreaksWhenNextEntryHasZeroRemainingFrames() {
        let (playerContext, rendererContext, processor) = makeHarness()
        defer { rendererContext.clean() }

        let first = makeEntry("track-1", lastFrameQueued: 64)
        let emptyNext = makeEntry("track-2", lastFrameQueued: 0)
        playerContext.entriesLock.withLock { playerContext.audioPlayingEntry = first }
        rendererContext.lock.withLock {
            rendererContext.bufferContext.frameStartIndex = 0
            rendererContext.bufferContext.frameUsedCount = 256
        }

        var finishedIDs: [String] = []
        processor.audioFinishedPlaying = { finished in
            guard let finished else { return }
            finishedIDs.append(finished.id.id)
            playerContext.entriesLock.withLock {
                if finished === first {
                    playerContext.audioPlayingEntry = emptyNext
                } else {
                    playerContext.audioPlayingEntry = nil
                }
            }
        }

        let result = processor.inRender(inNumberFrames: 256)
        XCTAssertNotNil(result)
        XCTAssertEqual(finishedIDs, ["track-1"])
        XCTAssertEqual(first.framesPlayed, 64)
        XCTAssertEqual(emptyNext.framesPlayed, 0)
    }

    /// Critical #3: Extra frames carry over across back-to-back tracks and
    /// trigger `audioFinishedPlaying` for the second track when it also ends.
    func testInRenderCarriesExtraFramesAcrossGaplessTracks() {
        let (playerContext, rendererContext, processor) = makeHarness()
        defer { rendererContext.clean() }

        let first = makeEntry("track-1", lastFrameQueued: 100)
        let second = makeEntry("track-2", lastFrameQueued: 100)
        let third = makeEntry("track-3", lastFrameQueued: 500)
        playerContext.entriesLock.withLock { playerContext.audioPlayingEntry = first }
        rendererContext.lock.withLock {
            rendererContext.bufferContext.frameStartIndex = 0
            rendererContext.bufferContext.frameUsedCount = 256
        }

        var finishedIDs: [String] = []
        processor.audioFinishedPlaying = { finished in
            guard let finished else { return }
            finishedIDs.append(finished.id.id)
            playerContext.entriesLock.withLock {
                if finished === first {
                    playerContext.audioPlayingEntry = second
                } else if finished === second {
                    playerContext.audioPlayingEntry = third
                } else {
                    playerContext.audioPlayingEntry = nil
                }
            }
        }

        let result = processor.inRender(inNumberFrames: 256)
        XCTAssertNotNil(result)
        XCTAssertEqual(finishedIDs, ["track-1", "track-2"])
        XCTAssertEqual(first.framesPlayed, 100)
        XCTAssertEqual(second.framesPlayed, 100)
        XCTAssertEqual(third.framesPlayed, 56)
    }

    /// Critical #4: Resetting buffers increments `resetGeneration` and clears indices.
    func testResetBuffersIncrementsGeneration() {
        let (_, rendererContext, _) = makeHarness()
        defer { rendererContext.clean() }

        XCTAssertEqual(rendererContext.bufferContext.resetGeneration, 0)
        rendererContext.lock.withLock {
            rendererContext.bufferContext.frameStartIndex = 123
            rendererContext.bufferContext.frameUsedCount = 456
        }

        rendererContext.resetBuffers()
        rendererContext.lock.withLock {
            XCTAssertEqual(rendererContext.bufferContext.frameStartIndex, 0)
            XCTAssertEqual(rendererContext.bufferContext.frameUsedCount, 0)
            XCTAssertEqual(rendererContext.bufferContext.resetGeneration, 1)
        }

        rendererContext.resetBuffers()
        rendererContext.lock.withLock {
            XCTAssertEqual(rendererContext.bufferContext.resetGeneration, 2)
        }
    }

    /// Critical #4: Concurrent `resetBuffers()` during `inRender()` must never
    /// underflow `frameUsedCount` or corrupt ring-buffer indices.
    func testConcurrentResetBuffersAndInRenderNeverUnderflows() {
        let (playerContext, rendererContext, processor) = makeHarness(bufferSeconds: 0.25)
        defer { rendererContext.clean() }

        let entry = makeEntry("stress-track", lastFrameQueued: -1, queued: 100_000)
        playerContext.entriesLock.withLock { playerContext.audioPlayingEntry = entry }
        let total = rendererContext.bufferContext.totalFrameCount

        let group = DispatchGroup()
        let stopQueue = DispatchQueue(label: "stress.stop")
        var done = false

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            for i in 0..<2_000 {
                if i % 3 == 0 {
                    rendererContext.resetBuffers()
                } else {
                    rendererContext.lock.withLock {
                        let capacity = rendererContext.bufferContext.totalFrameCount
                        let used = rendererContext.bufferContext.frameUsedCount
                        if used < capacity {
                            let add = min(UInt32(512), capacity - used)
                            rendererContext.bufferContext.frameUsedCount += add
                        }
                    }
                }
            }
            stopQueue.sync { done = true }
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            while true {
                if stopQueue.sync(execute: { done }) { break }
                _ = processor.inRender(inNumberFrames: 256)
                rendererContext.lock.withLock {
                    XCTAssertLessThan(rendererContext.bufferContext.frameStartIndex, total)
                    XCTAssertLessThanOrEqual(rendererContext.bufferContext.frameUsedCount, total)
                }
            }
            group.leave()
        }

        group.wait()
        rendererContext.lock.withLock {
            XCTAssertLessThan(rendererContext.bufferContext.frameStartIndex, total)
            XCTAssertLessThanOrEqual(rendererContext.bufferContext.frameUsedCount, total)
        }
    }
}
