import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Prepares a track for the watch: AAC (`256` or `128` kbps) or the original
/// bytes, plus a 300×300 JPEG artwork sidecar.
///
/// Encoding happens only on the iPhone. `AVAssetWriter`,
/// `AVAssetReader` and `AVAssetImageGenerator` are unavailable on watchOS,
/// so this type lives in ComusicCore (`#if os(iOS)`) and ComusicMusicKit
/// stays free of encoding APIs the watch target would have to stub out.
///
/// `AVAudioFile` + `AVAudioConverter` + an AAC `AVAudioFile(forWriting:)`
/// are used instead of `AVAssetExportSession`: export presets cannot pin
/// the bitrate, and the same pattern (`OfflineTransitionRenderer`,
/// `PlaybackEngine`) already compiles on both iOS and macOS.
#if os(iOS) || os(macOS)
public enum WatchTransferPreprocessor {
    public struct Prepared: Sendable {
        public let audioURL: URL
        public let format: OfflineAudioFormat
        public let byteCount: Int64
        public let duration: TimeInterval
        public let assetHash: String
        /// 300×300 JPEG when artwork was available and the source is not
        /// already a pass-through with its own embedded cover.
        public let artworkURL: URL?
        /// A stable version string folded from the output hash and the
        /// encoding, so switching 256k→128k re-sends rather than being
        /// mistaken for "already on the watch".
        public let versionHash: String
        public let isTranscoded: Bool
    }

    public enum Failure: LocalizedError {
        case unreadable
        case emptyTrack
        case encodeFailed(String)
        case artworkFailed

        public var errorDescription: String? {
            switch self {
            case .unreadable: return String(localized: "无法读取音频文件")
            case .emptyTrack: return String(localized: "音频轨为空，无法转码")
            case .encodeFailed(let reason): return String(localized: "转码失败：\(reason)")
            case .artworkFailed: return String(localized: "封面处理失败")
            }
        }
    }

    /// `sourceURL` is the file on disk the bridge would otherwise send as is.
    /// `artworkURL` is the local artwork JPEG/PNG, when the track has one.
    /// The caller owns the returned URLs and must delete them when done.
    public static func prepare(
        sourceURL: URL,
        encoding: WatchTransferEncoding,
        artworkURL: URL?,
        outputDirectory: URL
    ) async throws -> Prepared {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let artwork = try? artworkSidecar(from: artworkURL, in: outputDirectory)

        switch encoding {
        case .original:
            let hash = try LocalAudioImporter.streamedContentHash(of: sourceURL)
            let size = (try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            let duration = await decodeDuration(sourceURL)
            let format = OfflineAudioFormat(rawValue: sourceURL.pathExtension.lowercased()) ?? .m4a
            return Prepared(
                audioURL: sourceURL,
                format: format,
                byteCount: size,
                duration: duration,
                assetHash: hash,
                artworkURL: artwork,
                versionHash: "p-\(hash)",
                isTranscoded: false
            )

        case .aac256, .aac128:
            guard let bitRate = encoding.bitRate else { throw Failure.unreadable }
            let output = outputDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
            do {
                try await transcode(sourceURL, to: output, bitRate: bitRate)
            } catch let failure as Failure {
                throw failure
            } catch {
                throw Failure.encodeFailed(error.localizedDescription)
            }
            let hash = try LocalAudioImporter.streamedContentHash(of: output)
            let size = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            let duration = await decodeDuration(output)
            return Prepared(
                audioURL: output,
                format: .m4a,
                byteCount: size,
                duration: duration,
                assetHash: hash,
                artworkURL: artwork,
                // The quality is part of the version: identical bytes at a
                // different bitrate are different files the watch must take.
                versionHash: "a\(bitRate / 1000)-\(hash)",
                isTranscoded: true
            )
        }
    }

    /// Drops a previously prepared version, never the source library file.
    /// Pass-through returns the source URL itself, so it is left alone.
    public static func discard(_ prepared: Prepared, sourceURL: URL) {
        guard prepared.audioURL != sourceURL else { return }
        try? FileManager.default.removeItem(at: prepared.audioURL)
        if let artwork = prepared.artworkURL {
            try? FileManager.default.removeItem(at: artwork)
        }
    }

    /// Removes artifact directories older than one hour so a crashed push
    /// cannot grow the temporary folder without bound.
    public static func cleanUpStaleArtifacts(in directory: URL, olderThan age: TimeInterval = 3600) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < cutoff {
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }

    // MARK: - Encoding

    private static func transcode(_ source: URL, to output: URL, bitRate: Int) async throws {
        try await Task.detached(priority: .userInitiated) {
            try Self.encodeAAC(source, to: output, bitRate: bitRate)
        }.value
    }

    private static func encodeAAC(_ source: URL, to output: URL, bitRate: Int) throws {
        let input: AVAudioFile
        do {
            input = try AVAudioFile(forReading: source)
        } catch {
            throw Failure.unreadable
        }
        let format = input.processingFormat
        guard format.channelCount > 0, input.length > 0 else { throw Failure.emptyTrack }

        // AAC accepts 1–2 channels; mono stays mono, anything wider is mixed
        // to stereo. Sample rate is kept so lyrics timing and duration do not
        // drift from the source.
        let channels: AVAudioChannelCount = format.channelCount == 1 ? 1 : 2
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: bitRate
        ]
        // MPEG-4 audio only carries a bitrate within its legal range for the
        // channel count; the encoder clamps the rest.
        let writer: AVAudioFile
        do {
            writer = try AVAudioFile(forWriting: output, settings: settings)
        } catch {
            // A 24-bit 44.1 kHz source can still fail the settings; retry at
            // 44.1 kHz stereo before giving up.
            settings[AVSampleRateKey] = 44_100.0
            do {
                writer = try AVAudioFile(forWriting: output, settings: settings)
            } catch {
                throw Failure.encodeFailed(error.localizedDescription)
            }
        }

        guard let converter = AVAudioConverter(from: format, to: writer.processingFormat) else {
            throw Failure.encodeFailed(String(localized: "无法创建音频转换器"))
        }
        converter.bitRate = bitRate

        let chunkFrames: AVAudioFrameCount = 16_384
        let ratio = writer.processingFormat.sampleRate / format.sampleRate
        let outputCapacity = AVAudioFrameCount(Double(chunkFrames) * ratio) + 512

        try input.loop(chunkFrames: chunkFrames) { buffer in
            try Self.convert(buffer, converter: converter, into: writer, capacity: outputCapacity)
        }
        // Flush the tail the converter is still holding.
        try Self.convert(nil, converter: converter, into: writer, capacity: outputCapacity)
    }

    private static func convert(
        _ buffer: AVAudioPCMBuffer?,
        converter: AVAudioConverter,
        into writer: AVAudioFile,
        capacity: AVAudioFrameCount
    ) throws {
        let output = AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: capacity)
        guard let output else { throw Failure.encodeFailed(String(localized: "无法分配音频缓冲区")) }
        var inputProvided = false
        let status = converter.convert(to: output, error: nil) { _, outStatus in
            if let buffer, !inputProvided {
                inputProvided = true
                outStatus.pointee = .haveData
                return buffer
            }
            outStatus.pointee = buffer == nil ? .endOfStream : .noDataNow
            return nil
        }
        switch status {
        case .haveData, .inputRanDry:
            if output.frameLength > 0 { try writer.write(from: output) }
        case .endOfStream:
            if output.frameLength > 0 { try writer.write(from: output) }
        case .error:
            throw Failure.encodeFailed(String(localized: "音频编码器返回错误"))
        @unknown default:
            throw Failure.encodeFailed(String(localized: "未知的音频编码状态"))
        }
    }

    private static func decodeDuration(_ url: URL) async -> TimeInterval {
        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration))?.seconds ?? 0
        return duration > 0 ? duration : 0
    }

    // MARK: - Artwork

    private static func artworkSidecar(from source: URL?, in directory: URL) throws -> URL? {
        guard let source, let data = try? Data(contentsOf: source) else { return nil }
        let output = directory.appendingPathComponent("\(UUID().uuidString)-300.jpg")
        guard let thumbnail = downsample(data, to: 300),
              let jpeg = encodeJPEG(thumbnail, quality: 0.7) else {
            throw Failure.artworkFailed
        }
        try jpeg.write(to: output, options: .atomic)
        return output
    }

    /// Crops the shorter side to a square and scales it to `side` pixels, so
    /// the watch receives a predictable 300×300 cover rather than a stretched
    /// rectangle.
    private static func downsample(_ data: Data, to side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        guard let square = thumbnail.cropping(to: squareRect(for: thumbnail)) else { return thumbnail }
        guard square.width != side, square.height != side else { return square }
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.interpolationQuality = .high
        context?.draw(square, in: CGRect(x: 0, y: 0, width: side, height: side))
        return context?.makeImage() ?? square
    }

    private static func squareRect(for image: CGImage) -> CGRect {
        let width = image.width
        let height = image.height
        let edge = min(width, height)
        return CGRect(x: (width - edge) / 2, y: (height - edge) / 2, width: edge, height: edge)
    }

    private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination, image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

private extension AVAudioFile {
    /// Reads `AVAudioFrameCount` chunks in order, calling `body` with each
    /// buffer; a short final buffer is still delivered.
    func loop(chunkFrames: AVAudioFrameCount, _ body: (AVAudioPCMBuffer) throws -> Void) throws {
        let format = processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else {
            throw WatchTransferPreprocessor.Failure.encodeFailed("无法分配音频缓冲区")
        }
        while true {
            let remaining = length - framePosition
            guard remaining > 0 else { return }
            buffer.frameLength = 0
            let count = AVAudioFrameCount(min(Int64(chunkFrames), remaining))
            try read(into: buffer, frameCount: count)
            guard buffer.frameLength > 0 else { return }
            try body(buffer)
        }
    }
}
#endif
