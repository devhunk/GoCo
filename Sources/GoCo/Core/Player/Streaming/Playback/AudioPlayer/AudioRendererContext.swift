#if os(iOS) || GOCO_STREAMING_TESTS
//
//  Created by Dimitrios Chatzieleftheriou on 10/06/2020.
//  Copyright © 2020 Decimal. All rights reserved.
//

import AVFoundation
import CoreAudio

var maxFramesPerSlice: AVAudioFrameCount = 8192

final class AudioRendererContext {
    let waiting = Atomic<Bool>(false)
    private let waitCondition = NSCondition()
    private var waitingCount = 0

    let lock = UnfairLock()

    let bufferContext: BufferContext

    let audioBuffer: AudioBuffer
    let inOutAudioBufferList: UnsafeMutablePointer<AudioBufferList>

    let inputAudioBufferList: UnsafeMutablePointer<AudioBufferList>
    let inputFrameCapacity: AVAudioFrameCount = maxFramesPerSlice * 4

    let framesRequiredToStartPlaying: Double
    let framesRequiredAfterRebuffering: Double
    let framesRequiredForDataAfterSeekPlaying: Double

    let waitingForDataAfterSeekFrameCount = Atomic<Int32>(0)

    private let configuration: AudioPlayerConfiguration

    init(configuration: AudioPlayerConfiguration, outputAudioFormat: AVAudioFormat) {
        self.configuration = configuration

        let canonicalStream = outputAudioFormat.basicStreamDescription

        framesRequiredToStartPlaying = Double(canonicalStream.mSampleRate) * Double(configuration.secondsRequiredToStartPlaying)
        framesRequiredAfterRebuffering = Double(canonicalStream.mSampleRate) * Double(configuration.secondsRequiredToStartPlayingAfterBufferUnderrun)
        framesRequiredForDataAfterSeekPlaying = Double(canonicalStream.mSampleRate) * Double(configuration.gracePeriodAfterSeekInSeconds)

        let dataByteSize = Int(canonicalStream.mSampleRate * configuration.bufferSizeInSeconds) * Int(canonicalStream.mBytesPerFrame)
        inOutAudioBufferList = allocateBufferList(dataByteSize: dataByteSize)

        inOutAudioBufferList[0].mBuffers.mNumberChannels = canonicalStream.mChannelsPerFrame
        audioBuffer = inOutAudioBufferList[0].mBuffers

        inputAudioBufferList = allocateBufferList(
            dataByteSize: Int(inputFrameCapacity) * Int(canonicalStream.mBytesPerFrame))
        inputAudioBufferList[0].mBuffers.mNumberChannels = canonicalStream.mChannelsPerFrame

        let bufferTotalFrameCount = UInt32(dataByteSize) / canonicalStream.mBytesPerFrame

        bufferContext = BufferContext(sizeInBytes: canonicalStream.mBytesPerFrame,
                                      totalFrameCount: bufferTotalFrameCount)
    }

    func fillSilenceAudioBuffer() {
        let count = Int(bufferContext.totalFrameCount * bufferContext.sizeInBytes)
        memset(audioBuffer.mData, 0, count)
    }

    /// Deallocates buffer resources
    func clean() {
        inOutAudioBufferList.deallocate()
        audioBuffer.mData?.deallocate()
        inputAudioBufferList[0].mBuffers.mData?.deallocate()
        inputAudioBufferList.deallocate()
    }

    enum BufferWaitResult {
        case available(start: UInt32, end: UInt32, generation: UInt64)
        case aborted
        case seekRequested
    }

    func waitForBufferSpace(playerContext: AudioPlayerContext) -> BufferWaitResult {
        waitCondition.lock()
        waitingCount += 1
        waiting.write { $0 = true }
        defer {
            waitingCount -= 1
            if waitingCount == 0 {
                waiting.write { $0 = false }
            }
            waitCondition.unlock()
        }

        while true {
            lock.lock()
            let used = bufferContext.frameUsedCount
            let total = bufferContext.totalFrameCount
            let start = bufferContext.frameStartIndex
            let end = total > 0 ? (start + used) % total : 0
            let generation = bufferContext.resetGeneration
            let framesLeft = total > used ? total - used : 0
            lock.unlock()

            if framesLeft > 0 {
                return .available(start: start, end: end, generation: generation)
            }

            let state = playerContext.internalState
            if state == .disposed || state == .pendingNext || state == .stopped {
                return .aborted
            }

            playerContext.entriesLock.lock()
            let playingEntry = playerContext.audioPlayingEntry
            playerContext.entriesLock.unlock()
            if let playingEntry {
                let seekRequested = playingEntry.seekRequest.lock.withLock {
                    playingEntry.seekRequest.requested
                }
                if seekRequested, playingEntry.calculatedBitrate() > 0 {
                    return .seekRequested
                }
            }

            waitCondition.wait()
        }
    }

    func signalRenderWaiters() {
        waitCondition.lock()
        waitCondition.broadcast()
        waitCondition.unlock()
    }

    func signalRenderWaitersIfWaiting() {
        guard waiting.value else { return }
        signalRenderWaiters()
    }

    /// Resets the `BufferContext`
    func resetBuffers() {
        lock.lock()
        bufferContext.reset()
        lock.unlock()
        signalRenderWaitersIfWaiting()
    }
}

/// Allocates a buffer list
///
/// - parameter dataByteSize: An `Int` value indicating the size that the buffer will hold
/// - Returns: An `UnsafeMutablePointer<AudioBufferList>` object
private func allocateBufferList(dataByteSize: Int) -> UnsafeMutablePointer<AudioBufferList> {
    let _bufferList = AudioBufferList.allocate(maximumBuffers: 1)

    _bufferList[0].mDataByteSize = UInt32(dataByteSize)
    let alignment = MemoryLayout<UInt8>.alignment
    let mData = UnsafeMutableRawPointer.allocate(byteCount: dataByteSize, alignment: alignment)
    _bufferList[0].mData = mData
    _bufferList[0].mNumberChannels = 2

    return _bufferList.unsafeMutablePointer
}
#endif
