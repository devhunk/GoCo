#if os(iOS) || GOCO_STREAMING_TESTS
//
//  Created by Dimitrios Chatzieleftheriou on 18/06/2020.
//  Copyright © 2020 Decimal. All rights reserved.
//
//  Inspired by Thong Nguyen's StreamingKit. All rights reserved.
//

import AVFoundation

final class AudioPlayerRenderProcessor: NSObject {
    /// The AVAudioEngine's `AVAudioEngineManualRenderingBlock` render block from manual rendering
    var renderBlock: AVAudioEngineManualRenderingBlock?

    /// A block that notifies if the audio entry has finished playing
    var audioFinishedPlaying: ((_ entry: AudioEntry?) -> Void)?

    private let playerContext: AudioPlayerContext
    private let rendererContext: AudioRendererContext
    private let outputAudioFormat: AudioStreamBasicDescription

    init(playerContext: AudioPlayerContext,
         rendererContext: AudioRendererContext,
         outputAudioFormat: AudioStreamBasicDescription)
    {
        self.playerContext = playerContext
        self.rendererContext = rendererContext
        self.outputAudioFormat = outputAudioFormat
    }

    func attachCallback(on player: AVAudioUnit, audioFormat: AVAudioFormat) {
        if player.auAudioUnit.inputBusses.count > 0 {
            do {
                try player.auAudioUnit.inputBusses[0].setFormat(audioFormat)
            } catch {
                StreamingLogger.error("Player auAudioUnit inputbus failure %@",
                             category: .audioRendering,
                             args: error.localizedDescription)
            }
        }
        // set the max frames to render
        player.auAudioUnit.maximumFramesToRender = maxFramesPerSlice

        // sets the render provider callback
        player.auAudioUnit.outputProvider = renderProvider
    }

    /// Provides data to the audio engine
    ///
    /// - parameter inNumberFrames: An `AVAudioFrameCount` provided by the `AudioEngine` instance
    /// - returns An optional `UnsafePointer` of `AudioBufferList`
    func inRender(inNumberFrames: AVAudioFrameCount) -> UnsafePointer<AudioBufferList>? {
        guard inNumberFrames <= rendererContext.inputFrameCapacity else { return nil }
        playerContext.entriesLock.lock()
        let playingEntry = playerContext.audioPlayingEntry
        let readingEntry = playerContext.audioReadingEntry
        playerContext.entriesLock.unlock()
        let isMuted = playerContext.muted.value
        let state = playerContext.internalState

        rendererContext.lock.lock()
        var waitForBuffer = false
        let audioBuffer = rendererContext.audioBuffer
        var bufferList = rendererContext.inputAudioBufferList[0]
        let bufferContext = rendererContext.bufferContext
        let frameSizeInBytes = bufferContext.sizeInBytes
        let used = bufferContext.frameUsedCount
        let start = bufferContext.frameStartIndex
        let totalFrames = bufferContext.totalFrameCount
        let end = totalFrames > 0 ? (bufferContext.frameStartIndex + bufferContext.frameUsedCount) % totalFrames : 0
        let generation = bufferContext.resetGeneration
        var shouldSignalSpace = totalFrames > 0 && used < totalFrames / 2

        if let playingEntry = playingEntry {
            playingEntry.lock.lock()
            let framesState = playingEntry.framesState
            playingEntry.lock.unlock()

            if state == .waitingForData {
                var requiredFramesToStart = rendererContext.framesRequiredToStartPlaying
                if framesState.lastFrameQueued >= 0 {
                    requiredFramesToStart = min(requiredFramesToStart, Double(framesState.lastFrameQueued))
                }

                if readingEntry === playingEntry, framesState.queued < Int(requiredFramesToStart)
                {
                    waitForBuffer = true
                }
            } else if state == .rebuffering {
                var requiredFramesToStart = rendererContext.framesRequiredAfterRebuffering
                if framesState.lastFrameQueued >= 0 {
                    requiredFramesToStart = min(requiredFramesToStart, Double(framesState.lastFrameQueued - framesState.queued))
                }
                if used < Int(requiredFramesToStart) {
                    waitForBuffer = true
                }
            } else if state == .waitingForDataAfterSeek {
                var requiredFramesToStart = 1024
                if framesState.lastFrameQueued >= 0 {
                    requiredFramesToStart = min(requiredFramesToStart, framesState.lastFrameQueued - framesState.queued)
                }
                if used < requiredFramesToStart {
                    waitForBuffer = true
                }
            }
        }
        rendererContext.lock.unlock()

        var totalFramesCopied: UInt32 = 0
        var discardedDueToReset = false
        if used > 0 && !waitForBuffer && playingEntry != nil && state.contains(.running) && state != .paused {
            if end > start {
                let framesToCopy = min(inNumberFrames, used)
                bufferList.mBuffers.mNumberChannels = outputAudioFormat.mChannelsPerFrame
                bufferList.mBuffers.mDataByteSize = frameSizeInBytes * framesToCopy

                if isMuted {
                    if let mData = bufferList.mBuffers.mData {
                        memset(mData, 0, Int(bufferList.mBuffers.mDataByteSize))
                    }
                } else {
                    if let mDataBuffer = audioBuffer.mData {
                        memcpy(bufferList.mBuffers.mData, mDataBuffer + Int(start * frameSizeInBytes), Int(bufferList.mBuffers.mDataByteSize))
                    }
                }
                totalFramesCopied = framesToCopy
            } else {
                let frameToCopy = min(inNumberFrames, bufferContext.totalFrameCount - start)
                bufferList.mBuffers.mNumberChannels = outputAudioFormat.mChannelsPerFrame
                bufferList.mBuffers.mDataByteSize = frameSizeInBytes * frameToCopy

                if isMuted {
                    if let mData = bufferList.mBuffers.mData {
                        memset(mData, 0, Int(bufferList.mBuffers.mDataByteSize))
                    }
                } else {
                    if let mDataBuffer = audioBuffer.mData {
                        memcpy(bufferList.mBuffers.mData, mDataBuffer + Int(start * frameSizeInBytes), Int(bufferList.mBuffers.mDataByteSize))
                    }
                }

                var moreFramesToCopy: UInt32 = 0
                let delta = inNumberFrames - frameToCopy
                if delta > 0 {
                    moreFramesToCopy = min(delta, end)
                    bufferList.mBuffers.mNumberChannels = outputAudioFormat.mChannelsPerFrame
                    bufferList.mBuffers.mDataByteSize += frameSizeInBytes * moreFramesToCopy
                    if let ioBufferData = bufferList.mBuffers.mData {
                        if isMuted {
                            memset(ioBufferData + Int(frameToCopy * frameSizeInBytes), 0, Int(frameSizeInBytes * moreFramesToCopy))
                        } else {
                            if let mDataBuffer = audioBuffer.mData {
                                memcpy(ioBufferData + Int(frameToCopy * frameSizeInBytes), mDataBuffer, Int(frameSizeInBytes * moreFramesToCopy))
                            }
                        }
                    }
                }
                totalFramesCopied = frameToCopy + moreFramesToCopy
            }

            var usedAfterConsume = used
            rendererContext.lock.lock()
            if bufferContext.resetGeneration == generation {
                let framesToConsume = min(totalFramesCopied, bufferContext.frameUsedCount)
                bufferContext.frameStartIndex = (bufferContext.frameStartIndex + framesToConsume) % bufferContext.totalFrameCount
                bufferContext.frameUsedCount -= framesToConsume
                usedAfterConsume = bufferContext.frameUsedCount
            } else {
                discardedDueToReset = true
                usedAfterConsume = bufferContext.frameUsedCount
            }
            rendererContext.lock.unlock()
            if totalFrames > 0 && (usedAfterConsume < totalFrames / 2 || usedAfterConsume == 0) {
                shouldSignalSpace = true
            }

            if discardedDueToReset {
                totalFramesCopied = 0
            } else if playerContext.internalState != .playing {
                playerContext.setInternalState(to: .playing, when: { state -> Bool in
                    state.contains(.running) && state != .paused
                })
            }
        }

        if totalFramesCopied < inNumberFrames {
            let delta = inNumberFrames - totalFramesCopied
            if let mData = bufferList.mBuffers.mData {
                memset(mData + Int(totalFramesCopied * frameSizeInBytes), 0, Int(delta * frameSizeInBytes))
            }
            bufferList.mBuffers.mDataByteSize = inNumberFrames * frameSizeInBytes

            if !discardedDueToReset, !(playingEntry == nil || state == .waitingForDataAfterSeek || state == .waitingForData || state == .rebuffering) {
                if playerContext.internalState != .rebuffering {
                    playerContext.setInternalState(to: .rebuffering, when: { state -> Bool in
                        state.contains(.running) && state != .paused
                    })
                }
            }
        }

        guard let currentPlayingEntry = playingEntry else {
            if shouldSignalSpace {
                rendererContext.signalRenderWaitersIfWaiting()
            }
            return nil
        }
        currentPlayingEntry.lock.lock()

        var extraFramesPlayedNotAssigned = 0
        var framesPlayedForCurrent = Int(totalFramesCopied)

        if currentPlayingEntry.framesState.lastFrameQueued >= 0 {
            let playedFrames = max(0, currentPlayingEntry.framesState.lastFrameQueued - currentPlayingEntry.framesState.played)
            framesPlayedForCurrent = min(playedFrames, framesPlayedForCurrent)
        }

        currentPlayingEntry.framesState.played += framesPlayedForCurrent
        extraFramesPlayedNotAssigned = Int(totalFramesCopied) - framesPlayedForCurrent

        let lastFramePlayed = !discardedDueToReset
            && currentPlayingEntry.framesState.lastFrameQueued >= 0
            && currentPlayingEntry.framesState.played == currentPlayingEntry.framesState.lastFrameQueued

        currentPlayingEntry.lock.unlock()
        if lastFramePlayed {
            playerContext.entriesLock.lock()
            let entry = playerContext.audioPlayingEntry
            playerContext.entriesLock.unlock()
            if playingEntry === entry {
                audioFinishedPlaying?(playingEntry)

                var previousEntry = playingEntry
                while extraFramesPlayedNotAssigned > 0 {
                    playerContext.entriesLock.lock()
                    let newEntry = playerContext.audioPlayingEntry
                    playerContext.entriesLock.unlock()
                    guard let newEntry = newEntry, newEntry !== previousEntry else {
                        break
                    }
                    var framesPlayedForCurrent = extraFramesPlayedNotAssigned

                    newEntry.lock.lock()
                    if newEntry.framesState.lastFrameQueued >= 0 {
                        let remaining = max(0, newEntry.framesState.lastFrameQueued - newEntry.framesState.played)
                        framesPlayedForCurrent = min(remaining, framesPlayedForCurrent)
                    }

                    guard framesPlayedForCurrent > 0 else {
                        newEntry.lock.unlock()
                        break
                    }

                    newEntry.framesState.played += framesPlayedForCurrent
                    let newLastFramePlayed = newEntry.framesState.lastFrameQueued >= 0
                        && newEntry.framesState.played == newEntry.framesState.lastFrameQueued
                    newEntry.lock.unlock()

                    extraFramesPlayedNotAssigned -= framesPlayedForCurrent
                    previousEntry = newEntry

                    if newLastFramePlayed {
                        audioFinishedPlaying?(newEntry)
                    }
                }
            }
        }
        if shouldSignalSpace || lastFramePlayed {
            rendererContext.signalRenderWaitersIfWaiting()
        }

        rendererContext.inputAudioBufferList[0].mBuffers.mDataByteSize = bufferList.mBuffers.mDataByteSize
        rendererContext.inputAudioBufferList[0].mBuffers.mNumberChannels = outputAudioFormat.mChannelsPerFrame

        return UnsafePointer(rendererContext.inputAudioBufferList)
    }

    func render(
        inNumberFrames: UInt32,
        ioData: UnsafeMutablePointer<AudioBufferList>,
        flags _: UnsafeMutablePointer<AudioUnitRenderActionFlags>
    ) -> OSStatus {
        var status = noErr

        rendererContext.inOutAudioBufferList[0].mBuffers.mData = ioData.pointee.mBuffers.mData
        rendererContext.inOutAudioBufferList[0].mBuffers.mDataByteSize = ioData.pointee.mBuffers.mDataByteSize
        rendererContext.inOutAudioBufferList[0].mBuffers.mNumberChannels = outputAudioFormat.mChannelsPerFrame

        let renderStatus = renderBlock?(inNumberFrames, rendererContext.inOutAudioBufferList, &status)
        if renderStatus != .success, let data = ioData.pointee.mBuffers.mData {
            memset(data, 0, Int(ioData.pointee.mBuffers.mDataByteSize))
        }

        // Regardless of the returned status code, the output buffer's
        // `mDataByteSize` field will indicate the amount of PCM data bytes
        // rendered by the engine
        let bytesTotal = rendererContext.inOutAudioBufferList[0].mBuffers.mDataByteSize

        if bytesTotal == 0 {
            guard let renderStatus = renderStatus else { return noErr }
            switch renderStatus {
            case .success:
                return noErr
            case .insufficientDataFromInputNode:
                return noErr
            case .cannotDoInCurrentContext:
                StreamingLogger.error("cannotDoInCurrentContext", category: .audioRendering)
                return 0
            case .error:
                StreamingLogger.error("generic error", category: .audioRendering)
                return 0
            @unknown default:
                StreamingLogger.error("unknown error", category: .audioRendering)
                return 0
            }
        }
        return status
    }

    func renderProvider(
        flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        timeStamp _: UnsafePointer<AudioTimeStamp>,
        inNumberFrames: AUAudioFrameCount,
        inputBusNumber: Int,
        inputData: UnsafeMutablePointer<AudioBufferList>
    ) -> AUAudioUnitStatus {
        guard inputBusNumber == 0 else { return noErr }
        return render(
            inNumberFrames: inNumberFrames,
            ioData: inputData,
            flags: flags
        )
    }
}
#endif
