import AVFoundation
import Foundation
import ImageIO
import Testing
@testable import ComusicCore
@testable import ComusicMusicKit

/// The iPhone-side half of the transfer pipeline: AAC encoding for the watch
/// and the 300×300 cover sidecar. These use the real fixtures the offline
/// tests already ship; nothing goes near a device or a network.
#if os(macOS) || os(iOS)
@Suite("Watch transfer preprocessing (AAC + artwork)")
struct WatchTransferPreprocessorTests {
    private func fixtureURL(_ format: OfflineAudioFormat) throws -> URL {
        try #require(Bundle.module.url(forResource: "offline", withExtension: format.rawValue, subdirectory: "Fixtures"))
    }

    private func makeOutputDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-xfer-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("256 kbps transcodes to a playable AAC file whose duration matches the source")
    func transcode256() async throws {
        let source = try fixtureURL(.mp3)
        let outputDirectory = makeOutputDirectory()
        defer { try? FileManager.default.removeItem(at: outputDirectory) }

        let prepared = try await WatchTransferPreprocessor.prepare(
            sourceURL: source, encoding: .aac256, artworkURL: nil, outputDirectory: outputDirectory
        )
        defer { WatchTransferPreprocessor.discard(prepared, sourceURL: source) }

        #expect(prepared.isTranscoded)
        #expect(prepared.format == .m4a)
        #expect(prepared.byteCount > 0)
        #expect(prepared.audioURL != source)
        #expect(prepared.versionHash.hasPrefix("a256-"))

        let asset = AVURLAsset(url: prepared.audioURL)
        let playable = try await asset.load(.isPlayable)
        #expect(playable)
        let loadedDuration = try await asset.load(.duration)
        let seconds = CMTimeGetSeconds(loadedDuration)
        // The fixture is 3 seconds; the AAC encoder must keep that, not
        // produce an empty or runaway file.
        #expect(abs(seconds - 3) < 0.75)
        #expect(abs(prepared.duration - 3) < 0.75)

        // The version folds the encoding in, so the same bytes at another
        // bitrate are a different version.
        #expect(!prepared.versionHash.hasPrefix("p-"))
    }

    @Test("128 kbps is a smaller file than 256 kbps, at the same duration")
    func transcode128IsSmaller() async throws {
        let source = try fixtureURL(.m4a)
        let outputDirectory = makeOutputDirectory()
        defer { try? FileManager.default.removeItem(at: outputDirectory) }

        let high = try await WatchTransferPreprocessor.prepare(
            sourceURL: source, encoding: .aac256, artworkURL: nil, outputDirectory: outputDirectory
        )
        defer { WatchTransferPreprocessor.discard(high, sourceURL: source) }
        let low = try await WatchTransferPreprocessor.prepare(
            sourceURL: source, encoding: .aac128, artworkURL: nil, outputDirectory: outputDirectory
        )
        defer { WatchTransferPreprocessor.discard(low, sourceURL: source) }

        #expect(low.byteCount < high.byteCount)
        #expect(low.versionHash.hasPrefix("a128-"))
        #expect(abs(low.duration - high.duration) < 0.5)
    }

    @Test("Original bytes pass through untouched, with a prefix that marks them as such")
    func originalPassThrough() async throws {
        let source = try fixtureURL(.m4a)
        let outputDirectory = makeOutputDirectory()
        defer { try? FileManager.default.removeItem(at: outputDirectory) }

        let prepared = try await WatchTransferPreprocessor.prepare(
            sourceURL: source, encoding: .original, artworkURL: nil, outputDirectory: outputDirectory
        )
        // Pass-through hands back the source itself; cleanup must not delete
        // the user's library file.
        #expect(prepared.audioURL == source)
        #expect(!prepared.isTranscoded)
        #expect(prepared.format == .m4a)
        let sourceSize = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize
        #expect(prepared.byteCount == Int64(try #require(sourceSize)))
        #expect(prepared.versionHash.hasPrefix("p-"))
        WatchTransferPreprocessor.discard(prepared, sourceURL: source)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test("A cover is downsampled to a 300×300 JPEG square, whatever its aspect ratio")
    func artworkDownsample() async throws {
        let source = try fixtureURL(.mp3)
        let outputDirectory = makeOutputDirectory()
        defer { try? FileManager.default.removeItem(at: outputDirectory) }

        // A wide, 1200-px-wide source: the sidecar is a square thumbnail at
        // half of 600, and the long side must shrink to 300.
        let coverURL = outputDirectory.appendingPathComponent("cover.png")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try writeCover(to: coverURL, width: 1200, height: 400)

        let prepared = try await WatchTransferPreprocessor.prepare(
            sourceURL: source, encoding: .aac256, artworkURL: coverURL, outputDirectory: outputDirectory
        )
        defer { WatchTransferPreprocessor.discard(prepared, sourceURL: source) }

        let artwork = try #require(prepared.artworkURL)
        #expect(artwork.pathExtension == "jpg")

        let imageSource = try #require(CGImageSourceCreateWithURL(artwork as CFURL, nil))
        #expect(CGImageSourceGetType(imageSource) as String? == "public.jpeg")
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 300)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 300)
        let dataSize = try Data(contentsOf: artwork).count
        #expect(dataSize > 0)
    }

    @Test("A broken artwork file never blocks the audio transfer")
    func artworkFailureIsTolerated() async throws {
        let source = try fixtureURL(.mp3)
        let outputDirectory = makeOutputDirectory()
        defer { try? FileManager.default.removeItem(at: outputDirectory) }

        let broken = outputDirectory.appendingPathComponent("broken.jpg")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try Data("not an image".utf8).write(to: broken)

        let prepared = try await WatchTransferPreprocessor.prepare(
            sourceURL: source, encoding: .aac128, artworkURL: broken, outputDirectory: outputDirectory
        )
        defer { WatchTransferPreprocessor.discard(prepared, sourceURL: source) }
        #expect(prepared.artworkURL == nil)
        #expect(prepared.byteCount > 0)
    }

    /// Draws a solid image at `width`×`height` so the cropper has a real
    /// non-square aspect ratio to handle.
    private func writeCover(to url: URL, width: Int, height: Int) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw WatchTransferPreprocessor.Failure.artworkFailed
        }
        context.setFillColor(red: 0.4, green: 0.62, blue: 0.75, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw WatchTransferPreprocessor.Failure.artworkFailed
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw WatchTransferPreprocessor.Failure.artworkFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw WatchTransferPreprocessor.Failure.artworkFailed
        }
    }
}
#endif
