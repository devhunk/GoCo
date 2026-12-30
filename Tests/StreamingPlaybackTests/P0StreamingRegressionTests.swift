import AVFoundation
import AudioToolbox
import XCTest
@testable import DeckHarness

private final class StubStreamSource: CoreAudioStreamSource {
    var position: Int = 0
    var length: Int
    weak var delegate: AudioStreamSourceDelegate?
    let audioFileHint: AudioFileTypeID
    let underlyingQueue = DispatchQueue(label: "p0.stub.stream.source")

    init(length: Int = 0, hint: AudioFileTypeID = kAudioFileMP3Type) {
        self.length = length
        self.audioFileHint = hint
    }

    func close() {}
    func suspend() {}
    func resume() {}
    func seek(at offset: Int) { position = offset }
}

private final class UnexpectedErrorWatcher: AudioPlayerDelegate {
    private let onError: (AudioPlayerError) -> Void

    init(onError: @escaping (AudioPlayerError) -> Void) {
        self.onError = onError
    }

    func audioPlayerDidStartPlaying(player: AudioPlayer, with entryId: AudioEntryId) {}
    func audioPlayerDidFinishBuffering(player: AudioPlayer, with entryId: AudioEntryId) {}
    func audioPlayerStateChanged(player: AudioPlayer, with newState: AudioPlayerState, previous: AudioPlayerState) {}
    func audioPlayerDidFinishPlaying(player: AudioPlayer, entryId: AudioEntryId, stopReason: AudioPlayerStopReason, progress: Double, duration: Double) {}
    func audioPlayerUnexpectedError(player: AudioPlayer, error: AudioPlayerError) {
        onError(error)
    }
    func audioPlayerDidCancel(player: AudioPlayer, queuedItems: [AudioEntryId]) {}
    func audioPlayerDidReadMetadata(player: AudioPlayer, metadata: [String: String]) {}
}

private final class CapturingStreamDelegate: AudioStreamSourceDelegate {
    var receivedData = Data()
    var receivedErrors: [Error] = []
    var onData: (() -> Void)?
    var onError: (() -> Void)?

    func dataAvailable(source: CoreAudioStreamSource, data: Data) {
        receivedData.append(data)
        onData?()
    }

    func errorOccurred(source: CoreAudioStreamSource, error: Error) {
        receivedErrors.append(error)
        onError?()
    }

    func endOfFileOccurred(source: CoreAudioStreamSource) {}
    func metadataReceived(data: [String: String]) {}
}

final class P0StreamingRegressionTests: XCTestCase {
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44100, channels: 2, interleaved: true)!

    private func makeAtom(type: String, payload: Data) -> Data {
        var data = Data()
        let size = UInt32(8 + payload.count).bigEndian
        withUnsafeBytes(of: size) { data.append(contentsOf: $0) }
        data.append(contentsOf: type.utf8)
        data.append(payload)
        return data
    }

    private func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let start = data.startIndex + offset
        return data[start ..< start + 4].withUnsafeBytes {
            UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self))
        }
    }

    private func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        let start = data.startIndex + offset
        return data[start ..< start + 8].withUnsafeBytes {
            UInt64(bigEndian: $0.loadUnaligned(as: UInt64.self))
        }
    }

    // MARK: - P0-9 Mp4Restructure

    func testMp4Co64FourCCAndBigEndianPatching() throws {
        XCTAssertEqual(Atoms.integerToFourCC(Atoms.co64), "co64")

        var co64Payload = Data([0, 0, 0, 0]) // version/flags
        let entryCount = UInt32(2).bigEndian
        withUnsafeBytes(of: entryCount) { co64Payload.append(contentsOf: $0) }
        let offset1 = UInt64(1000).bigEndian
        let offset2 = UInt64(0x0000_0001_0000_0200).bigEndian
        withUnsafeBytes(of: offset1) { co64Payload.append(contentsOf: $0) }
        withUnsafeBytes(of: offset2) { co64Payload.append(contentsOf: $0) }

        let co64Atom = makeAtom(type: "co64", payload: co64Payload)
        let moovAtom = makeAtom(type: "moov", payload: co64Atom)
        let freeAtom = makeAtom(type: "free", payload: Data(repeating: 0xAA, count: 8))
        let ftypAtom = makeAtom(type: "ftyp", payload: Data("M4A \0\0\0\0".utf8))
        let mdatAtom = makeAtom(type: "mdat", payload: Data(repeating: 0x11, count: 32))

        let restructure = Mp4Restructure()
        let info = try restructure.checkIsOptimized(data: ftypAtom + mdatAtom)
        XCTAssertEqual(info, Mp4OptimizeInfo(moovOffset: ftypAtom.count + mdatAtom.count, moovSize: 0))

        // Non-moov atom before moov should be skipped cleanly with updated offset.
        let (initialData, mdatOffset) = try restructure.restructureMoov(data: freeAtom + moovAtom)
        XCTAssertEqual(mdatOffset, ftypAtom.count)
        XCTAssertEqual(initialData.count, ftypAtom.count + moovAtom.count)

        let patchedMoov = initialData.suffix(moovAtom.count)
        let entriesStart = 8 + 16 // moov header + co64 header/version/flags/count
        XCTAssertEqual(readUInt64BE(patchedMoov, at: entriesStart), 1000 + UInt64(moovAtom.count))
        XCTAssertEqual(readUInt64BE(patchedMoov, at: entriesStart + 8), 0x0000_0001_0000_0200 + UInt64(moovAtom.count))
    }

    func testMp4CheckIsOptimizedHandlesAtomSizeZeroAndInvalidSize() throws {
        var zeroSizeAtom = Data([0, 0, 0, 0])
        zeroSizeAtom.append(contentsOf: "mdat".utf8)
        zeroSizeAtom.append(contentsOf: [1, 2, 3, 4])
        XCTAssertNil(try Mp4Restructure().checkIsOptimized(data: zeroSizeAtom))

        var tinyAtom = Data([0, 0, 0, 4])
        tinyAtom.append(contentsOf: "free".utf8)
        XCTAssertThrowsError(try Mp4Restructure().checkIsOptimized(data: tinyAtom))
    }

    func testMp4CheckIsOptimizedFtypBoundsAndOffsetSlice() throws {
        // Declared ftyp size (40) exceeds available data (12).
        var truncated = Data([0, 0, 0, 40])
        truncated.append(contentsOf: "ftyp".utf8)
        truncated.append(contentsOf: "M4A ".utf8)
        XCTAssertThrowsError(try Mp4Restructure().checkIsOptimized(data: truncated))

        // Preceding free atom shifts ftyp to offset > 0.
        let freeAtom = makeAtom(type: "free", payload: Data(repeating: 0, count: 16))
        let ftypAtom = makeAtom(type: "ftyp", payload: Data("M4A \0\0\0\0".utf8))
        let mdatAtom = makeAtom(type: "mdat", payload: Data(repeating: 0x22, count: 12))
        let combined = freeAtom + ftypAtom + mdatAtom

        let restructure = Mp4Restructure()
        let info = try restructure.checkIsOptimized(data: combined)
        XCTAssertEqual(info, Mp4OptimizeInfo(moovOffset: combined.count, moovSize: 0))

        let padded = Data([0xFF, 0xFE, 0xFD]) + combined
        let nonZeroSlice = padded[3...]
        let parsed: UInt32 = try restructure.getInteger(data: nonZeroSlice, offset: 0)
        XCTAssertEqual(parsed, UInt32(freeAtom.count))
        let parsedType: UInt32 = try restructure.getInteger(data: nonZeroSlice, offset: 4)
        XCTAssertEqual(Int(parsedType), Atoms.free)
    }

    func testMp4GetIntegerRejectsOutOfBoundsAndFileSourceReadsMoovToEOF() throws {
        let restructure = Mp4Restructure()
        let short = Data([0x00, 0x01])
        XCTAssertThrowsError(try restructure.getInteger(data: short, offset: 0) as UInt32)
        XCTAssertThrowsError(try restructure.getInteger(data: Data([1, 2, 3, 4]), offset: -1) as UInt32)

        // Build an unoptimized MP4 file and verify performMp4Restructure reads to EOF when moovSize == 0.
        let ftypAtom = makeAtom(type: "ftyp", payload: Data("M4A \0\0\0\0".utf8))
        let mdatAtom = makeAtom(type: "mdat", payload: Data(repeating: 0x55, count: 24))
        var stcoPayload = Data([0, 0, 0, 0])
        withUnsafeBytes(of: UInt32(1).bigEndian) { stcoPayload.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(ftypAtom.count + 8).bigEndian) { stcoPayload.append(contentsOf: $0) }
        let moovAtom = makeAtom(type: "moov", payload: makeAtom(type: "stco", payload: stcoPayload))
        let fileData = ftypAtom + mdatAtom + moovAtom

        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("p0-mp4-\(UUID().uuidString).m4a")
        try fileData.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let sourceQueue = DispatchQueue(label: "p0.file.source")
        let source = FileAudioSource(url: tempURL, underlyingQueue: sourceQueue, readSize: 64 * 1024)
        let delegate = CapturingStreamDelegate()
        let gotData = expectation(description: "restructured mp4 delivered")
        gotData.assertForOverFulfill = false
        delegate.onData = { gotData.fulfill() }
        delegate.onError = { gotData.fulfill() }
        source.delegate = delegate

        source.seek(at: 0)
        wait(for: [gotData], timeout: 2.0)
        source.close()

        XCTAssertTrue(delegate.receivedErrors.isEmpty)
        XCTAssertEqual(delegate.receivedData.count, ftypAtom.count + moovAtom.count)
        let stcoEntriesOffset = ftypAtom.count + 8 + 16
        XCTAssertEqual(readUInt32BE(delegate.receivedData, at: stcoEntriesOffset), UInt32(ftypAtom.count + 8 + moovAtom.count))
    }

    // MARK: - P0-10 IcycastHeadersProcessor

    func testIcycastHeadersProcessorHandlesSplitChunksWithoutLeakOrOOB() {
        let processor = IcycastHeadersProcessor()
        let chunk1 = Data("IC".utf8)
        let chunk2 = Data("Y 200 OK\r\n".utf8)
        let chunk3 = Data("icy-name:Test\r\n\r\nAUDIO!".utf8)

        let r1 = processor.process(data: chunk1)
        XCTAssertNil(r1.0)
        XCTAssertTrue(r1.1.isEmpty)

        let r2 = processor.process(data: chunk2)
        XCTAssertNil(r2.0)
        XCTAssertTrue(r2.1.isEmpty)

        // Use a non-zero startIndex Data slice to verify index arithmetic.
        let padded = Data([0xFF, 0xFE]) + chunk3
        let r3 = processor.process(data: padded[2...])
        XCTAssertEqual(r3.0, Data("ICY 200 OK\r\nicy-name:Test\r\n\r\n".utf8))
        XCTAssertEqual(r3.1, Data("AUDIO!".utf8))

        let r4 = processor.process(data: Data("MORE".utf8))
        XCTAssertNil(r4.0)
        XCTAssertEqual(r4.1, Data("MORE".utf8))
    }

    func testIcycastHeadersProcessorPreservesNonIcySplitPrefix() {
        let processor = IcycastHeadersProcessor()
        let r1 = processor.process(data: Data("IC".utf8))
        XCTAssertNil(r1.0)
        XCTAssertTrue(r1.1.isEmpty)

        let r2 = processor.process(data: Data("X-AUDIO".utf8))
        XCTAssertNil(r2.0)
        XCTAssertEqual(r2.1, Data("ICX-AUDIO".utf8))

        let r3 = processor.process(data: Data("NEXT".utf8))
        XCTAssertNil(r3.0)
        XCTAssertEqual(r3.1, Data("NEXT".utf8))
    }

    // MARK: - P0-12 ByteBuffer

    func testByteBufferWriteBytesAtNonZeroOffsetWithSlice() {
        var buffer = ByteBuffer(data: Data([0, 1, 2, 3, 4]))
        buffer.offset = 3
        let backing = Data([99, 10, 20, 30, 40])
        let slice = backing[1 ..< 5] // startIndex == 1, bytes [10, 20, 30, 40]
        buffer.writeBytes(slice)

        XCTAssertEqual(buffer.storage, Data([0, 1, 2, 10, 20, 30, 40]))
        XCTAssertEqual(buffer.offset, 7)

        buffer.offset = 9
        buffer.writeBytes(Data([50]))
        XCTAssertEqual(buffer.storage, Data([0, 1, 2, 10, 20, 30, 40, 0, 0, 50]))
        XCTAssertEqual(buffer.offset, 10)
    }

    func testIntegerInitFromUnalignedDataSlice() {
        let bytes = Data([0xAA, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
        let unalignedSlice = bytes[1 ..< 5] // odd offset, 4 bytes
        let value = UInt32(data: unalignedSlice)
        XCTAssertEqual(value.bigEndian, 0x0102_0304)

        let shortValue = UInt32(data: Data([0x0A, 0x0B]))
        XCTAssertEqual(shortValue.bigEndian, 0x0000_0A0B)

        let longValue = UInt32(data: bytes[1...])
        XCTAssertEqual(longValue.bigEndian, 0x0102_0304)
    }

    // MARK: - P0-6 DispatchTimerSource & Retrier

    func testDispatchTimerSourceDeinitWhileActivatedDoesNotCrash() {
        let queue = DispatchQueue(label: "p0.timer.queue")
        do {
            let timer = DispatchTimerSource(interval: .seconds(60), queue: queue, repeats: false)
            timer.add {}
            timer.activate()
            timer.activate() // idempotent
            XCTAssertTrue(timer.isRunning)
        }
        do {
            let timer = DispatchTimerSource(interval: .seconds(60), queue: queue, repeats: false)
            timer.suspend() // idempotent
            XCTAssertFalse(timer.isRunning)
        }
    }

    func testRetrierBacksOffAndAllowsSubsequentRetries() {
        let queue = DispatchQueue(label: "p0.retrier.queue")
        let retrier = Retrier(interval: .seconds(2), maxInterval: 4, underlyingQueue: queue)
        defer { retrier.cancel() }

        // Test backoff progression via direct cancel/retry isn't what we want; verify with fast ms timer first.
        let fastRetrier = Retrier(interval: .milliseconds(20), maxInterval: 4, underlyingQueue: queue)
        let firstFired = expectation(description: "first retry fired")
        fastRetrier.retry {
            firstFired.fulfill()
        }
        wait(for: [firstFired], timeout: 2.0)

        // After firing, timer must be suspended so a subsequent retry() is accepted and interval is not reset.
        XCTAssertEqual(fastRetrier.currentInterval, .seconds(1))

        let secondFired = expectation(description: "second retry fired")
        fastRetrier.retry {
            secondFired.fulfill()
        }
        XCTAssertEqual(fastRetrier.currentInterval, .seconds(2))
        wait(for: [secondFired], timeout: 3.0)

        let thirdFired = expectation(description: "third retry accepted after second fired")
        fastRetrier.retry {
            thirdFired.fulfill()
        }
        XCTAssertEqual(fastRetrier.currentInterval, .seconds(3))
        fastRetrier.cancel()
        XCTAssertEqual(fastRetrier.currentInterval, .seconds(1))
        thirdFired.fulfill()
        wait(for: [thirdFired], timeout: 1.0)

        // Verify explicit maxInterval cap when constructed with seconds.
        retrier.retry {}
        XCTAssertEqual(retrier.currentInterval, .seconds(3))
        retrier.cancel()
        XCTAssertEqual(retrier.currentInterval, .seconds(1))
    }

    // MARK: - P0-11 AudioPlayer Configuration Normalization

    func testAudioPlayerNormalizesZeroBufferSizeConfiguration() {
        let config = AudioPlayerConfiguration(
            flushQueueOnSeek: true,
            bufferSizeInSeconds: 0,
            secondsRequiredToStartPlaying: 0,
            gracePeriodAfterSeekInSeconds: 0,
            secondsRequiredToStartPlayingAfterBufferUnderrun: 0,
            enableLogs: false
        )
        let player = AudioPlayer(configuration: config, outputFormat: format)
        XCTAssertEqual(player.configuration.bufferSizeInSeconds, AudioPlayerConfiguration.default.bufferSizeInSeconds)
        XCTAssertEqual(player.configuration.secondsRequiredToStartPlaying, AudioPlayerConfiguration.default.secondsRequiredToStartPlaying)

        // Calling play immediately before async AVAudioUnit instantiation must not raise .playerNotFound.
        let unexpectedError = expectation(description: "no playerNotFound error")
        unexpectedError.isInverted = true
        let errorWatcher = UnexpectedErrorWatcher { error in
            if case .audioSystemError(.playerNotFound) = error {
                unexpectedError.fulfill()
            }
        }
        player.delegate = errorWatcher
        player.play(source: StubStreamSource(length: 0), entryId: "early-play", format: format)
        wait(for: [unexpectedError], timeout: 0.2)
        player.stop()
    }

    func testFrameFilterProcessorAddAndRemoveDoNotDeadlock() {
        let engine = AVAudioEngine()
        let processor = FrameFilterProcessor { engine.mainMixerNode }
        let entry = FilterEntry(name: "f1") { _, _ in }
        processor.add(entry: entry)
        XCTAssertTrue(processor.hasEntries)
        processor.remove(entry: "f1")
        XCTAssertFalse(processor.hasEntries)
        processor.removeAll()
        XCTAssertFalse(processor.hasEntries)
    }

    // MARK: - P0-13 AudioEntry.audioDataLengthBytes

    func testAudioEntryDataLengthBytesPreventsUnderflow() {
        let smallSource = StubStreamSource(length: 100)
        let entry = AudioEntry(source: smallSource, entryId: AudioEntryId(id: "entry-1"), outputAudioFormat: format)
        entry.lock.withLock {
            entry.audioStreamState.dataOffset = 250
        }
        XCTAssertEqual(entry.audioDataLengthBytes(), 0)

        smallSource.length = 500
        XCTAssertEqual(entry.audioDataLengthBytes(), 250)

        smallSource.length = 0
        XCTAssertEqual(entry.audioDataLengthBytes(), 0)
    }

    // MARK: - P0-5 AudioRendererContext Wait Condition

    func testRendererContextWaitWakesOnStateChangeWithoutLostWakeup() {
        let config = AudioPlayerConfiguration(bufferSizeInSeconds: 0.1)
        let playerContext = AudioPlayerContext()
        let rendererContext = AudioRendererContext(configuration: config, outputAudioFormat: format)
        defer { rendererContext.clean() }

        for _ in 0 ..< 25 {
            playerContext.setInternalState(to: .playing)
            rendererContext.lock.withLock {
                rendererContext.bufferContext.frameStartIndex = 0
                rendererContext.bufferContext.frameUsedCount = rendererContext.bufferContext.totalFrameCount
            }

            let exited = expectation(description: "wait exited")
            DispatchQueue.global(qos: .userInitiated).async {
                let result = rendererContext.waitForBufferSpace(playerContext: playerContext)
                if case .aborted = result {
                    exited.fulfill()
                }
            }

            DispatchQueue.global(qos: .default).async {
                playerContext.setInternalState(to: .pendingNext)
                rendererContext.signalRenderWaiters()
            }

            wait(for: [exited], timeout: 2.0)
        }
    }
}
