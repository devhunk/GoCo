import Foundation
import GoCoMusicKit
#if canImport(GoCoAudioTag)
import GoCoAudioTag

/// Local audio metadata reader backed by TagLib (`GoCoAudioTag`), falling back
/// to `AVAssetLocalAudioMetadataReader` for missing fields or read failures.
public struct TagLibMetadataReader: LocalAudioMetadataReader {
    private let fallbackReader: AVAssetLocalAudioMetadataReader

    public init(fallbackReader: AVAssetLocalAudioMetadataReader = AVAssetLocalAudioMetadataReader()) {
        self.fallbackReader = fallbackReader
    }

    public func readMetadata(from url: URL, fallbackTitle: String) async -> LocalAudioImporter.FileMetadata {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let tag = try? AudioTagReader.read(url: url, readPictures: true)
        guard let tag else {
            return await fallbackReader.readMetadata(from: url, fallbackTitle: fallbackTitle)
        }

        let tagTitle = Self.trimmedNonEmpty(tag.title)
        let tagArtist = Self.trimmedNonEmpty(tag.artist)
        let tagAlbum = Self.trimmedNonEmpty(tag.album)
        let tagDuration = tag.durationMilliseconds > 0 ? Double(tag.durationMilliseconds) / 1000.0 : 0
        let tagArtwork: Data?
        if let data = tag.frontCover?.data, !data.isEmpty {
            tagArtwork = data
        } else {
            tagArtwork = nil
        }

        let needsFallback = tagTitle == nil
            || tagArtist == nil
            || tagAlbum == nil
            || tagDuration <= 0
            || tagArtwork == nil

        let fallback = needsFallback
            ? await fallbackReader.readMetadata(from: url, fallbackTitle: fallbackTitle)
            : nil

        let resolvedTitle = tagTitle ?? Self.trimmedNonEmpty(fallback?.title) ?? fallbackTitle
        let resolvedArtist = tagArtist ?? Self.trimmedNonEmpty(fallback?.artist) ?? ""
        let resolvedAlbum = tagAlbum ?? Self.trimmedNonEmpty(fallback?.album)
        let resolvedDuration: TimeInterval
        if tagDuration > 0 {
            resolvedDuration = tagDuration
        } else if let fallbackDuration = fallback?.duration, fallbackDuration.isFinite, fallbackDuration > 0 {
            resolvedDuration = fallbackDuration
        } else {
            resolvedDuration = 0
        }
        let resolvedArtwork = tagArtwork ?? fallback?.artwork

        return LocalAudioImporter.FileMetadata(
            title: resolvedTitle,
            artist: resolvedArtist,
            album: resolvedAlbum,
            duration: resolvedDuration,
            artwork: resolvedArtwork
        )
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
#endif

/// Idempotent bootstrapper that registers `TagLibMetadataReader` as the
/// default reader for `LocalAudioImporter` on platforms with `GoCoAudioTag`.
public enum LocalAudioTagBootstrap {
    private static let installOnce: Void = {
        #if canImport(GoCoAudioTag)
        LocalAudioImporter.setDefaultMetadataReader(TagLibMetadataReader())
        #endif
    }()

    public static func install() {
        _ = installOnce
    }
}
