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
            return "未找到本地歌曲（ID：\(trackID)）。"
        case let .audioFileMissing(url):
            return "找不到本地音频文件：\(url.lastPathComponent)。"
        }
    }
}

/// Coordinates safe in-place editing of tags for an imported local track:
/// atomic TagLib write + verify, backup-exclusion re-application, SHA-256
/// rehash, library update (preserving logical identity), and playlist refresh.
public enum LocalTagEditCoordinator {
    private actor TrackEditSerializer {
        static let shared = TrackEditSerializer()

        private struct Waiter {
            let id: UUID
            let continuation: CheckedContinuation<Void, Error>
        }

        private var activeTrackIDs: Set<Int> = []
        private var waitersByTrackID: [Int: [Waiter]] = [:]

        func acquire(trackID: Int) async throws {
            try Task.checkCancellation()
            if !activeTrackIDs.contains(trackID) {
                activeTrackIDs.insert(trackID)
                return
            }

            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if !activeTrackIDs.contains(trackID) {
                        activeTrackIDs.insert(trackID)
                        continuation.resume()
                        return
                    }
                    waitersByTrackID[trackID, default: []].append(
                        Waiter(id: waiterID, continuation: continuation)
                    )
                }
            } onCancel: {
                Task {
                    await self.cancelWaiter(trackID: trackID, waiterID: waiterID)
                }
            }
        }

        func release(trackID: Int) {
            if var queue = waitersByTrackID[trackID], !queue.isEmpty {
                let next = queue.removeFirst()
                if queue.isEmpty {
                    waitersByTrackID.removeValue(forKey: trackID)
                } else {
                    waitersByTrackID[trackID] = queue
                }
                // Ownership transfers directly to `next`, keeping `trackID` marked active.
                next.continuation.resume()
            } else {
                activeTrackIDs.remove(trackID)
                waitersByTrackID.removeValue(forKey: trackID)
            }
        }

        private func cancelWaiter(trackID: Int, waiterID: UUID) {
            guard var queue = waitersByTrackID[trackID],
                  let index = queue.firstIndex(where: { $0.id == waiterID }) else {
                return
            }
            let waiter = queue.remove(at: index)
            if queue.isEmpty {
                waitersByTrackID.removeValue(forKey: trackID)
            } else {
                waitersByTrackID[trackID] = queue
            }
            waiter.continuation.resume(throwing: CancellationError())
        }
    }

    public static func apply(
        trackID: Int,
        updates: [String: String],
        rating: Int? = nil,
        pictures: [AudioPicture]? = nil,
        library: LocalTrackLibrary = .shared,
        playlistStore: GoCoPlaylistStore = .shared,
        onPlaylistsUpdated: (@Sendable ([Int]) -> Void)? = nil
    ) async throws -> LocalTrackRecord {
        try await TrackEditSerializer.shared.acquire(trackID: trackID)
        do {
            try Task.checkCancellation()
            let updated = try await performApply(
                trackID: trackID,
                updates: updates,
                rating: rating,
                pictures: pictures,
                library: library,
                playlistStore: playlistStore,
                onPlaylistsUpdated: onPlaylistsUpdated
            )
            await TrackEditSerializer.shared.release(trackID: trackID)
            return updated
        } catch {
            await TrackEditSerializer.shared.release(trackID: trackID)
            throw error
        }
    }

    private static func performApply(
        trackID: Int,
        updates: [String: String],
        rating: Int?,
        pictures: [AudioPicture]?,
        library: LocalTrackLibrary,
        playlistStore: GoCoPlaylistStore,
        onPlaylistsUpdated: (@Sendable ([Int]) -> Void)?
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
            resolvedArtist = (existing.track.artists.first?.name == "未知歌手" || existing.track.artists.first?.name == "未知艺人") ? "" : existing.track.artistNames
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
            await MainActor.run {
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
