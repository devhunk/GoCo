#if canImport(GoCoAudioTag)
import Foundation
import GoCoAudioTag
import GoCoMusicKit

public enum LocalTagEditError: Error, LocalizedError, Equatable {
    case trackNotFound(Int)
    case audioFileMissing(URL)

    public var errorDescription: String? {
        switch self {
        case let .trackNotFound(trackID):
            return "未找到本地曲目（ID: \(trackID)）。"
        case let .audioFileMissing(url):
            return "本地音频文件不存在：\(url.lastPathComponent)。"
        }
    }
}

/// Coordinates safe in-place editing of tags for an imported local track:
/// atomic TagLib write + verify, backup-exclusion re-application, SHA-256
/// rehash, library update (preserving logical identity), and playlist refresh.
public enum LocalTagEditCoordinator {
    public static func apply(
        trackID: Int,
        updates: [String: String],
        rating: Int? = nil,
        pictures: [AudioPicture]? = nil,
        library: LocalTrackLibrary = .shared,
        playlistStore: GoCoPlaylistStore = .shared,
        onPlaylistsUpdated: (@Sendable ([Int]) -> Void)? = nil
    ) async throws -> LocalTrackRecord {
        guard let existing = await library.record(for: trackID) else {
            throw LocalTagEditError.trackNotFound(trackID)
        }
        let audioURL = existing.audioURL(in: library.directory)
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            throw LocalTagEditError.audioFileMissing(audioURL)
        }

        try AudioTagWriter.write(
            url: audioURL,
            updates: updates,
            rating: rating,
            pictures: pictures
        )

        // `replaceItemAt` may reset extended attributes such as backup exclusion.
        var mutableURL = audioURL
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(resourceValues)

        let newHash = try LocalAudioImporter.streamedContentHash(of: audioURL)
        let byteCount = (try? audioURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
            ?? existing.byteCount

        let tag = try? AudioTagReader.read(url: audioURL, readPictures: true)
        let tagDuration = (tag?.durationMilliseconds ?? 0) > 0
            ? Double(tag?.durationMilliseconds ?? 0) / 1000.0
            : 0
        let normalizedUpdateKeys = Set(updates.keys.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        })

        let needsFallback = tag == nil
            || tagDuration <= 0
            || (trimmedNonEmpty(tag?.title) == nil && !normalizedUpdateKeys.contains("TITLE"))
            || (trimmedNonEmpty(tag?.artist) == nil && !normalizedUpdateKeys.contains("ARTIST"))
            || (trimmedNonEmpty(tag?.album) == nil && !normalizedUpdateKeys.contains("ALBUM"))

        let fallback = needsFallback
            ? await AVAssetLocalAudioMetadataReader().readMetadata(
                from: audioURL,
                fallbackTitle: existing.track.name
            )
            : nil

        let resolvedTitle = trimmedNonEmpty(tag?.title)
            ?? trimmedNonEmpty(fallback?.title)
            ?? existing.track.name

        let resolvedArtist: String
        if let artist = trimmedNonEmpty(tag?.artist) ?? trimmedNonEmpty(fallback?.artist) {
            resolvedArtist = artist
        } else if normalizedUpdateKeys.contains("ARTIST") {
            resolvedArtist = ""
        } else {
            resolvedArtist = existing.track.artists.first?.name == "未知歌手" ? "" : existing.track.artistNames
        }

        let resolvedAlbum: String?
        if let album = trimmedNonEmpty(tag?.album) ?? trimmedNonEmpty(fallback?.album) {
            resolvedAlbum = album
        } else if normalizedUpdateKeys.contains("ALBUM") {
            resolvedAlbum = nil
        } else {
            resolvedAlbum = existing.track.album.name == "本地文件" ? nil : existing.track.album.name
        }

        let resolvedDuration: TimeInterval
        if tagDuration > 0 {
            resolvedDuration = tagDuration
        } else if let fallbackDuration = fallback?.duration, fallbackDuration.isFinite, fallbackDuration > 0 {
            resolvedDuration = fallbackDuration
        } else {
            resolvedDuration = existing.duration
        }

        let replaceArtwork = pictures != nil
        let resolvedArtworkData: Data?
        if replaceArtwork {
            if let readBack = tag?.frontCover?.data, !readBack.isEmpty {
                resolvedArtworkData = readBack
            } else if let data = pictures?.first?.data, !data.isEmpty {
                resolvedArtworkData = data
            } else {
                resolvedArtworkData = nil
            }
        } else {
            resolvedArtworkData = nil
        }

        guard let updated = await library.updateAfterTagEdit(
            trackID: trackID,
            newContentHash: newHash,
            byteCount: byteCount,
            duration: resolvedDuration,
            title: resolvedTitle,
            artist: resolvedArtist,
            albumTitle: resolvedAlbum,
            artworkData: resolvedArtworkData,
            replaceArtwork: replaceArtwork
        ) else {
            throw LocalTagEditError.trackNotFound(trackID)
        }

        let affectedPlaylistIDs = await playlistStore.refreshLocalMember(updated)
        if let onPlaylistsUpdated {
            onPlaylistsUpdated(affectedPlaylistIDs)
        } else if !affectedPlaylistIDs.isEmpty {
            #if os(iOS)
            Task { @MainActor in
                for id in affectedPlaylistIDs {
                    WatchCompanionBridge.shared.markPlaylistDirty(id)
                }
            }
            #endif
        }

        return updated
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
#endif
