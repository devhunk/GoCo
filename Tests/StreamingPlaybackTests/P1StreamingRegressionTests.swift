import AudioToolbox
import AVFoundation
import Foundation
import XCTest
@testable import DeckHarness

private final class SpyDeckPlayer: AudioPlaybackDeckPlayer {
    weak var delegate: AudioPlayerDelegate?
    var volume: Float = 1
    var rate: Float = 1
    var state: AudioPlayerState = .ready
    var isSeeking: Bool = false
    var progress: Double = 0
    var exactDuration: Double = 0
    var playCalls: [URL] = []
    var seekCalls: [Double] = []
    var resumeCalls = 0
    var pauseCalls = 0
    var stopCalls = 0

    func play(url: URL) {
        playCalls.append(url)
        state = .running
    }

    func resume() {
        resumeCalls += 1
    }

    func pause() {
        pauseCalls += 1
        state = .paused
    }

    func seek(to time: Double) {
        seekCalls.append(time)
    }

    func stopPlayback() {
        stopCalls += 1
        state = .stopped
    }

    func addSampleFilter(named _: String, filter _: @escaping FilterCallback) {}
}

private final class SpyStreamSource: CoreAudioStreamSource {
    private let lock = NSLock()
    var position: Int = 0
    var length: Int
    weak var delegate: AudioStreamSourceDelegate?
    let audioFileHint: AudioFileTypeID
    let underlyingQueue = DispatchQueue(label: "p1.spy.source")
    private var _suspendCount = 0
    private var _resumeCount = 0
    private var _seekOffsets: [Int] = []
    var onSeek: ((Int) -> Void)?

    var suspendCount: Int { lock.lock(); defer { lock.unlock() }; return _suspendCount }
    var resumeCount: Int { lock.lock(); defer { lock.unlock() }; return _resumeCount }
    var seekOffsets: [Int] { lock.lock(); defer { lock.unlock() }; return _seekOffsets }

    init(length: Int = 0, hint: AudioFileTypeID = kAudioFileMP3Type) {
        self.length = length
        audioFileHint = hint
    }

    func close() {}

    func suspend() {
        lock.lock()
        _suspendCount += 1
        lock.unlock()
    }

    func resume() {
        lock.lock()
        _resumeCount += 1
        lock.unlock()
    }

    func seek(at offset: Int) {
        lock.lock()
        position = offset
        _seekOffsets.append(offset)
        let callback = onSeek
        lock.unlock()
        callback?(offset)
    }
}

private final class FakeNetStatusProvider: NetStatusProvider {
    private let lock = NSLock()
    private var _isConnected: Bool
    private var handler: ((NetConnectionType) -> Void)?

    init(isConnected: Bool = true) {
        _isConnected = isConnected
    }

    var isConnected: Bool {
        lock.lock(); defer { lock.unlock() }
        return _isConnected
    }

    var connectionType: NetConnectionType {
        .wifi(connected: isConnected)
    }

    func start(connectionChange: @escaping (NetConnectionType) -> Void) {
        lock.lock()
        handler = connectionChange
        lock.unlock()
    }

    func stop() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    func emit(_ status: NetConnectionType) {
        lock.lock()
        _isConnected = status.isConnected
        let cb = handler
        lock.unlock()
        cb?(status)
    }
}

private final class CapturingURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) static var handler: ((URLRequest, CapturingURLProtocol) -> Void)?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var onRequest: ((URLRequest) -> Void)?

    static func reset(handler: @escaping (URLRequest, CapturingURLProtocol) -> Void) {
        lock.lock()
        requests = []
        onRequest = nil
        Self.handler = handler
        lock.unlock()
    }

    static func recordedRequests() -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "p1.fixture.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let currentHandler = Self.handler
        let observer = Self.onRequest
        Self.lock.unlock()
        observer?(request)
        currentHandler?(request, self)
    }

    override func stopLoading() {}
}

final class P1StreamingRegressionTests: XCTestCase {
    private let stereo44k = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: true)!
    private let stereo48k = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)!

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

    private func makeEphemeralClient() -> NetworkingClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CapturingURLProtocol.self]
        return NetworkingClient(configuration: config)
    }

    // MARK: - Bug 1: startAt == 0 double-download & seek before bitrate/format known

    @MainActor
    func testDeckStartAtZeroAndStoppedSeekZeroDoNotTriggerDoubleSeek() async {
        let mock = SpyDeckPlayer()
        let deck = AudioPlaybackDeck()
        deck.playerFactory = { _ in mock }
        let url = Bundle.module.url(forResource: "cbr", withExtension: "mp3", subdirectory: "Fixtures")!

        let loadTask = Task { await deck.load(url, startAt: 0, autoplay: true) }
        let deadline = ContinuousClock.now + .seconds(2)
        while mock.playCalls.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(mock.playCalls.count, 1)
        deck.handlePlayerStartedPlaying(entryId: AudioEntryId(id: "t1"))
        XCTAssertTrue(mock.seekCalls.isEmpty, "startAt: 0 must not issue a redundant seek(to: 0)")

        mock.state = .playing
        deck.handlePlayerStateChange(to: .playing, playerIsSeeking: false, playerState: .playing)
        let loaded = await loadTask.value
        XCTAssertTrue(loaded)

        // Seeking to 0 from .stopped also must not double-seek on start.
        mock.state = .stopped
        deck.seek(to: 0)
        XCTAssertEqual(mock.playCalls.count, 2)
        deck.handlePlayerStartedPlaying(entryId: AudioEntryId(id: "t2"))
        XCTAssertTrue(mock.seekCalls.isEmpty)

        // Non-zero startAt must still seek once.
        let seekLoad = Task { await deck.load(url, startAt: 12.5, autoplay: true) }
        let deadline2 = ContinuousClock.now + .seconds(2)
        while mock.playCalls.count < 3, ContinuousClock.now < deadline2 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        deck.handlePlayerStartedPlaying(entryId: AudioEntryId(id: "t3"))
        XCTAssertEqual(mock.seekCalls, [12.5])
        mock.state = .playing
        deck.handlePlayerStateChange(to: .playing, playerIsSeeking: false, playerState: .playing)
        _ = await seekLoad.value
        deck.clear()
    }

    func testPlayerSeekBeforeFormatKnownDoesNotSuspendSource() {
        let player = AudioPlayer(outputFormat: stereo44k)
        defer { player.stop() }
        let source = SpyStreamSource(length: 1024, hint: kAudioFileMP3Type)
        let opened = expectation(description: "source opened")
        source.onSeek = { _ in opened.fulfill() }

        player.play(source: source, entryId: "early-seek", format: stereo44k)
        wait(for: [opened], timeout: 2.0)

        player.seek(to: 5.0)
        let drained = expectation(description: "sourceQueue drained")
        player.sourceQueue.async { drained.fulfill() }
        wait(for: [drained], timeout: 2.0)

        XCTAssertEqual(source.suspendCount, 0, "seek before bitrate/format is known must not suspend stream queue")
    }

    // MARK: - Bug 2: setInternalState stopReason guard

    func testSetInternalStatePreservesEOFWhenWhenGuardFailsOrStateUnchanged() {
        let context = AudioPlayerContext()
        var stateChanges: [(AudioPlayerState, AudioPlayerState)] = []
        context.stateChanged = { old, new in
            stateChanges.append((old, new))
        }

        context.setInternalState(to: .playing)
        XCTAssertEqual(context.stopReason.value, .none)

        context.stopReason.write { $0 = .eof }
        context.setInternalState(to: .stopped)
        XCTAssertEqual(context.state.value, .stopped)
        XCTAssertEqual(context.stopReason.value, .eof)

        // Render-thread guarded transitions must not overwrite .eof when rejected.
        context.setInternalState(to: .playing, when: { $0.contains(.running) && $0 != .paused })
        context.setInternalState(to: .rebuffering, when: { $0.contains(.running) && $0 != .paused })
        XCTAssertEqual(context.state.value, .stopped)
        XCTAssertEqual(context.stopReason.value, .eof)

        // Same-state transition must not overwrite stopReason either.
        context.setInternalState(to: .stopped)
        XCTAssertEqual(context.stopReason.value, .eof)
        XCTAssertEqual(stateChanges.count, 2)
    }

    // MARK: - Bug 3: AudioFileStreamProcessor deinit, format list stride, entry channels

    func testPreferredHEAACFormatFindsNonZeroIndexItems() {
        let aacLC = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1024,
            mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0
        )
        let heAACv2 = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatMPEG4AAC_HE_V2,
            mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 2048,
            mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0
        )
        let list = [
            AudioFormatListItem(mASBD: aacLC, mChannelLayoutTag: kAudioChannelLayoutTag_Stereo),
            AudioFormatListItem(mASBD: heAACv2, mChannelLayoutTag: kAudioChannelLayoutTag_Stereo),
        ]
        let byteCount = list.count * MemoryLayout<AudioFormatListItem>.stride
        let selected = AudioFileStreamProcessor.preferredHEAACFormat(in: list, byteCount: byteCount)
        XCTAssertEqual(selected?.mFormatID, kAudioFormatMPEG4AAC_HE_V2)

        // Truncated byte count must ignore incomplete trailing item.
        let truncated = AudioFileStreamProcessor.preferredHEAACFormat(in: list, byteCount: MemoryLayout<AudioFormatListItem>.stride + 4)
        XCTAssertNil(truncated)
    }

    func testAudioFileStreamProcessorUsesReadingEntryChannelsAndDisposesConverter() throws {
        let context = AudioPlayerContext()
        let renderer = AudioRendererContext(configuration: AudioPlayerConfiguration(bufferSizeInSeconds: 1.0), outputAudioFormat: stereo44k)
        defer { renderer.clean() }

        let monoSource = SpyStreamSource(length: 0, hint: kAudioFileWAVEType)
        let monoPlayingEntry = AudioEntry(source: monoSource, entryId: AudioEntryId(id: "playing-mono"), outputAudioFormat: stereo44k)
        monoPlayingEntry.audioStreamFormat = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )

        let stereoSource = SpyStreamSource(length: 0, hint: kAudioFileMP3Type)
        let stereoReadingEntry = AudioEntry(source: stereoSource, entryId: AudioEntryId(id: "reading-stereo"), outputAudioFormat: stereo44k)
        stereoReadingEntry.audioStreamFormat = stereo44k.basicStreamDescription
        stereoReadingEntry.audioStreamState.processedDataFormat = true

        context.entriesLock.withLock {
            context.audioPlayingEntry = monoPlayingEntry
            context.audioReadingEntry = stereoReadingEntry
        }

        weak var weakProcessor: AudioFileStreamProcessor?
        do {
            let processor = AudioFileStreamProcessor(
                playerContext: context,
                rendererContext: renderer,
                outputAudioFormat: stereo44k.basicStreamDescription
            )
            weakProcessor = processor
            processor.createAudioConverter(from: stereo44k.basicStreamDescription, to: stereo44k.basicStreamDescription)
            XCTAssertNotNil(processor.audioConverter)

            var samples: [Float] = [0.5, -0.5, 0.25, -0.25, 0.1, -0.1, 0.2, -0.2]
            samples.withUnsafeMutableBytes { raw in
                processor.propertyPacketsProc(
                    inNumberBytes: UInt32(raw.count),
                    inNumberPackets: 4,
                    inInputData: raw.baseAddress!,
                    inPacketDescriptions: nil
                )
            }
            XCTAssertEqual(renderer.bufferContext.frameUsedCount, 4)
        }
        XCTAssertNil(weakProcessor)
    }

    // MARK: - Bug 4: EntryFramesState lock, Hi-Res progressInFrames, pause/resume same entry

    func testHiResProgressInFramesUsesOutputSampleRate() {
        let entry = AudioEntry(source: SpyStreamSource(), entryId: AudioEntryId(id: "hires"), outputAudioFormat: stereo48k)
        entry.lock.withLock {
            entry.audioStreamFormat.mSampleRate = 96_000
            entry.seekTime = 10.0
            entry.framesState.played = 48_000
        }
        let progress = Double(entry.progressInFrames()) / stereo48k.sampleRate
        XCTAssertEqual(progress, 11.0, accuracy: 0.001)
    }

    func testConcurrentRenderAndFramesStateUpdatesRemainConsistent() {
        let context = AudioPlayerContext()
        let renderer = AudioRendererContext(configuration: AudioPlayerConfiguration(bufferSizeInSeconds: 0.5), outputAudioFormat: stereo44k)
        defer { renderer.clean() }
        let entry = AudioEntry(source: SpyStreamSource(), entryId: AudioEntryId(id: "race"), outputAudioFormat: stereo44k)
        context.entriesLock.withLock {
            context.audioPlayingEntry = entry
            context.audioReadingEntry = entry
        }
        context.setInternalState(to: .waitingForData)
        let processor = AudioPlayerRenderProcessor(
            playerContext: context,
            rendererContext: renderer,
            outputAudioFormat: stereo44k.basicStreamDescription
        )

        let group = DispatchGroup()
        let done = Atomic<Bool>(false)
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            for i in 1 ... 2_000 {
                entry.lock.withLock {
                    entry.framesState.queued = i * 64
                    entry.framesState.lastFrameQueued = (i % 5 == 0) ? (i * 64) : -1
                }
            }
            done.write { $0 = true }
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            while !done.value {
                _ = processor.inRender(inNumberFrames: 256)
            }
            group.leave()
        }
        group.wait()
        XCTAssertGreaterThan(entry.lock.withLock { entry.framesState.queued }, 0)
    }

    func testPauseAndResumeOperateOnSamePlayingEntry() {
        let player = AudioPlayer(outputFormat: stereo44k)
        defer { player.stop() }
        let playing = SpyStreamSource(length: 1000, hint: kAudioFileMP3Type)
        let upcoming = SpyStreamSource(length: 1000, hint: kAudioFileMP3Type)

        let playingOpened = expectation(description: "playing opened")
        playing.onSeek = { _ in playingOpened.fulfill() }
        player.play(source: playing, entryId: "track-a", format: stereo44k)
        wait(for: [playingOpened], timeout: 2.0)

        let upcomingOpened = expectation(description: "upcoming opened")
        upcoming.onSeek = { _ in upcomingOpened.fulfill() }
        player.queue(source: upcoming, entryId: "track-b", format: stereo44k)
        // Finishing buffering on track A moves audioReadingEntry to track B while track A remains playing.
        playing.delegate?.endOfFileOccurred(source: playing)
        wait(for: [upcomingOpened], timeout: 2.0)

        player.pause()
        XCTAssertEqual(playing.suspendCount, 1)

        player.resume()
        XCTAssertEqual(playing.resumeCount, 1)
        XCTAssertEqual(upcoming.resumeCount, 0)
    }

    // MARK: - Bug 5: BiMap, NetworkDataStream, NetworkingClient, RemoteMp4Restructure, RemoteAudioSource

    func testBiMapHandlesMissingRemovalAndEvictsOnOverwrite() {
        var map = BiMap<String, Int>()
        // Must not trigger assertionFailure on absent keys.
        map["missing"] = nil
        map[999] = nil
        XCTAssertTrue(map.isEmpty)

        map["a"] = 1
        map["b"] = 2
        map["a"] = 2 // evicts ("a", 1) and ("b", 2)

        XCTAssertEqual(map["a"], 2)
        XCTAssertEqual(map[2], "a")
        XCTAssertNil(map["b"])
        XCTAssertNil(map[1])

        // Reverse subscript overwrite must also evict cleanly.
        map[2] = "c"
        XCTAssertNil(map["a"])
        XCTAssertEqual(map["c"], 2)
        XCTAssertEqual(map[2], "c")
    }

    func testNetworkDataStreamCancelBlocksLateEventsAndNetworkingClientCleansTasks() {
        let queue = DispatchQueue(label: "p1.stream.events")
        let stream = NetworkDataStream(id: UUID(), underlyingQueue: queue)
        var events = 0
        var terminationCalls = 0
        stream.onTermination = { terminationCalls += 1 }
        stream.responseStream { _ in events += 1 }
        stream.cancel()
        stream.responseStream { _ in events += 1 }
        stream.didReceive(response: nil)
        stream.didReceive(data: Data([1, 2, 3]), response: nil)
        stream.didComplete(with: nil, response: nil)
        queue.sync {}

        XCTAssertEqual(events, 0)
        XCTAssertEqual(terminationCalls, 1)

        CapturingURLProtocol.reset { request, proto in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Length": "4", "Content-Type": "audio/mpeg"])!
            proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
            proto.client?.urlProtocol(proto, didLoad: Data([1, 2, 3, 4]))
            proto.client?.urlProtocolDidFinishLoading(proto)
        }
        let client = makeEphemeralClient()
        let completed = expectation(description: "stream finished")
        let netStream = client.stream(request: URLRequest(url: URL(string: "https://p1.fixture.invalid/cleanup.mp3")!))
            .responseStream { event in
                if case .complete = event { completed.fulfill() }
            }.resume()
        wait(for: [completed], timeout: 2.0)
        client.networkQueue.sync {}
        withExtendedLifetime(netStream) {}
        XCTAssertTrue(client.tasksLock.withLock { client.tasks.isEmpty })
    }

    func testRemoteMp4RestructureForwardsHeadersAndHandlesShortChunks() throws {
        let ftyp = makeAtom(type: "ftyp", payload: Data("M4A \0\0\0\0".utf8))
        let mdat = makeAtom(type: "mdat", payload: Data(repeating: 0x33, count: 16))
        var stcoPayload = Data([0, 0, 0, 0])
        withUnsafeBytes(of: UInt32(1).bigEndian) { stcoPayload.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(ftyp.count + 8).bigEndian) { stcoPayload.append(contentsOf: $0) }
        let moov = makeAtom(type: "moov", payload: makeAtom(type: "stco", payload: stcoPayload))
        let fullFile = ftyp + mdat + moov

        CapturingURLProtocol.reset { request, proto in
            let range = request.value(forHTTPHeaderField: "Range") ?? ""
            if range == "bytes=0-" {
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "audio/mp4",
                        "Content-Range": "bytes 0-\(fullFile.count - 1)/\(fullFile.count)",
                        "Content-Length": "\(fullFile.count)",
                    ]
                )!
                proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                // Deliver short fragmented chunks before mdat arrives.
                proto.client?.urlProtocol(proto, didLoad: fullFile.subdata(in: 0 ..< 4))
                proto.client?.urlProtocol(proto, didLoad: fullFile.subdata(in: 4 ..< ftyp.count))
                proto.client?.urlProtocol(proto, didLoad: fullFile.subdata(in: ftyp.count ..< ftyp.count + 8))
                proto.client?.urlProtocol(proto, didLoad: fullFile.subdata(in: ftyp.count + 8 ..< ftyp.count + mdat.count))
                proto.client?.urlProtocolDidFinishLoading(proto)
            } else {
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "audio/mp4",
                        "Content-Range": "bytes \(ftyp.count + mdat.count)-\(fullFile.count - 1)/\(fullFile.count)",
                        "Content-Length": "\(moov.count)",
                    ]
                )!
                proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                proto.client?.urlProtocol(proto, didLoad: moov)
                proto.client?.urlProtocolDidFinishLoading(proto)
            }
        }

        let headers = ["Authorization": "Bearer test-token", "Referer": "https://example.test/"]
        let restructurer = RemoteMp4Restructure(
            url: URL(string: "https://p1.fixture.invalid/short.m4a")!,
            networking: makeEphemeralClient(),
            httpHeaders: headers
        )
        let done = expectation(description: "mp4 restructured")
        var restructured: RemoteMp4Restructure.RestructuredData?
        restructurer.optimizeIfNeeded { result in
            switch result {
            case let .success(data):
                restructured = data
            case let .failure(error):
                XCTFail("Unexpected failure: \(error)")
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 3.0)

        let data = try XCTUnwrap(restructured)
        XCTAssertEqual(data.mdatOffset, ftyp.count)
        XCTAssertEqual(data.initialData.count, ftyp.count + moov.count)
        XCTAssertEqual(readUInt32BE(data.initialData, at: ftyp.count + 8 + 16), UInt32(ftyp.count + 8 + moov.count))

        let requests = CapturingURLProtocol.recordedRequests()
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://example.test/")
        }
    }

    func testRemoteAudioSourceCallbacksRunOnSourceQueueAndDoNotResurrectAfterClose() {
        let sourceQueue = DispatchQueue(label: "p1.remote.source.queue")
        let retrierQueue = DispatchQueue(label: "p1.remote.retrier.queue")
        let netStatus = FakeNetStatusProvider(isConnected: false)
        let retrier = Retrier(interval: .milliseconds(20), maxInterval: 1, underlyingQueue: retrierQueue)

        CapturingURLProtocol.reset { request, proto in
            proto.client?.urlProtocol(proto, didFailWithError: URLError(.notConnectedToInternet))
        }

        let source = RemoteAudioSource(
            networking: makeEphemeralClient(),
            metadataStreamSource: MetadataStreamProcessor(parser: MetadataParser().eraseToAnyParser()),
            icycastHeadersProcessor: IcycastHeadersProcessor(),
            netStatusProvider: netStatus,
            retrier: retrier,
            url: URL(string: "https://p1.fixture.invalid/offline.mp3")!,
            httpMethod: nil,
            httpBody: nil,
            underlyingQueue: sourceQueue,
            httpHeaders: [:]
        )

        let firstFailed = expectation(description: "initial offline probe attempted")
        CapturingURLProtocol.onRequest = { _ in firstFailed.fulfill() }
        source.seek(at: 0)
        wait(for: [firstFailed], timeout: 2.0)

        // Allow handleFailedStreamEvent to mark waitingForNetwork = true.
        let settled = expectation(description: "network queue settled")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { settled.fulfill() }
        wait(for: [settled], timeout: 1.0)

        // Reconnect from a background queue: must dispatch onto sourceQueue and reopen.
        let reconnected = expectation(description: "reconnected on sourceQueue")
        reconnected.assertForOverFulfill = false
        CapturingURLProtocol.onRequest = { _ in
            reconnected.fulfill()
        }
        DispatchQueue.global().async {
            netStatus.emit(.wifi(connected: true))
        }
        wait(for: [reconnected], timeout: 2.0)

        // Now close the source and verify neither netStatus nor retrier resurrects it.
        source.close()
        let countAfterClose = CapturingURLProtocol.recordedRequests().count
        let noResurrect = expectation(description: "no request after close")
        noResurrect.isInverted = true
        CapturingURLProtocol.onRequest = { _ in noResurrect.fulfill() }
        source.waitingForNetwork = true
        netStatus.emit(.wifi(connected: true))
        wait(for: [noResurrect], timeout: 0.25)
        XCTAssertEqual(CapturingURLProtocol.recordedRequests().count, countAfterClose)

        // Verify suspend() stays suspended even if a delayed .response arrives.
        source.suspend()
        XCTAssertTrue(source.streamOperationQueue.isSuspended)
    }

    // MARK: - Bug 6: audio/x-flac, case-insensitive lookup, FLAC magic sniffing

    func testAudioFileTypeSupportsXFLACCaseInsensitivityAndMagicSniffing() throws {
        XCTAssertEqual(audioFileType(mimeType: "audio/x-flac"), kAudioFileFLACType)
        XCTAssertEqual(audioFileType(mimeType: "AUDIO/X-FLAC; codecs=flac"), kAudioFileFLACType)
        XCTAssertEqual(audioFileType(mimeType: "AUDIO/FLAC"), kAudioFileFLACType)
        XCTAssertEqual(audioFileType(mimeType: " audio/MPEG "), kAudioFileMP3Type)

        XCTAssertEqual(audioFileType(fileExtension: "FLAC"), kAudioFileFLACType)
        XCTAssertEqual(audioFileType(fileExtension: ".FlAc"), kAudioFileFLACType)
        XCTAssertEqual(audioFileType(fileExtension: "MP3"), kAudioFileMP3Type)

        let flacURL = try XCTUnwrap(Bundle.module.url(forResource: "audio-seektable", withExtension: "flac", subdirectory: "Fixtures"))
        let flacData = try Data(contentsOf: flacURL)
        XCTAssertEqual(audioFileType(sniffing: flacData), kAudioFileFLACType)
        XCTAssertEqual(audioFileType(sniffing: Data([0x66, 0x4C])), 0)
        XCTAssertEqual(audioFileType(sniffing: Data([0xFF, 0xFB, 0x90, 0x00])), 0)

        // ID3v2-prefixed FLAC (empty 10-byte ID3 header + "fLaC").
        var id3Flac = Data([0x49, 0x44, 0x33, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        id3Flac.append(contentsOf: "fLaC".utf8)
        let padded = Data([0xAA, 0xBB]) + id3Flac
        XCTAssertEqual(audioFileType(sniffing: padded[2...]), kAudioFileFLACType)

        // Opaque URL (hint == 0) must still collect FLACSeekTable, even across split header chunks.
        let opaqueEntry = AudioEntry(source: SpyStreamSource(length: flacData.count, hint: 0),
                                     entryId: AudioEntryId(id: "opaque-flac"),
                                     outputAudioFormat: stereo44k)
        opaqueEntry.noteStreamBytes(flacData.prefix(2))
        XCTAssertNil(opaqueEntry.flacSeekTable)
        opaqueEntry.noteStreamBytes(flacData.dropFirst(2).prefix(16_384))
        let table = try XCTUnwrap(opaqueEntry.flacSeekTable)
        XCTAssertNotNil(table.point(atOrBefore: 4.125))
    }
}
