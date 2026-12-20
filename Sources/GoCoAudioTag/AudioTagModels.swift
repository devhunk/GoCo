// SPDX-License-Identifier: Apache-2.0
// Adapted from Replica0110/Lyrico (AudioTagData.kt, NativeMetadata.kt).
import Foundation

public enum AudioPictureSupport: Int32, Equatable, Sendable {
    case coverOnly = 0
    case frontAndBack = 1
    case typed = 2
}

public struct CustomTagField: Equatable, Sendable {
    public let key: String
    public let value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public struct AudioPicture: Equatable, Sendable {
    public let data: Data
    public let mimeType: String
    public let description: String
    public let pictureType: String

    public init(
        data: Data,
        mimeType: String = "image/jpeg",
        description: String = "",
        pictureType: String = "Front Cover"
    ) {
        self.data = data
        self.mimeType = mimeType
        self.description = description
        self.pictureType = pictureType
    }
}

public struct AudioTagData: Equatable, Sendable {
    public let title: String?
    public let artist: String?
    public let album: String?
    public let albumArtist: String?
    public let genre: String?
    public let date: String?
    public let language: String?
    public let trackNumber: String?
    public let discNumber: Int?

    public let composer: String?
    public let lyricist: String?
    public let comment: String?
    public let lyrics: String?
    public let copyright: String?
    public let rating: Int?

    public let replayGainTrackGain: String?
    public let replayGainTrackPeak: String?
    public let replayGainAlbumGain: String?
    public let replayGainAlbumPeak: String?
    public let replayGainReferenceLoudness: String?

    public let fileName: String
    public let durationMilliseconds: Int
    public let bitrate: Int
    public let sampleRate: Int
    public let channels: Int

    public let rawProperties: [String: [String]]
    public let customFields: [CustomTagField]

    public let pictures: [AudioPicture]
    public let pictureSupport: AudioPictureSupport

    public var supportsTypedPictures: Bool {
        pictureSupport == .typed
    }

    public var frontCover: AudioPicture? {
        if let front = pictures.first(where: {
            !$0.data.isEmpty && $0.pictureType.caseInsensitiveCompare("Front Cover") == .orderedSame
        }) {
            return front
        }
        if let untyped = pictures.first(where: { !$0.data.isEmpty && $0.pictureType.isEmpty }) {
            return untyped
        }
        return pictures.first(where: { !$0.data.isEmpty })
    }

    public init(
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        albumArtist: String? = nil,
        genre: String? = nil,
        date: String? = nil,
        language: String? = nil,
        trackNumber: String? = nil,
        discNumber: Int? = nil,
        composer: String? = nil,
        lyricist: String? = nil,
        comment: String? = nil,
        lyrics: String? = nil,
        copyright: String? = nil,
        rating: Int? = nil,
        replayGainTrackGain: String? = nil,
        replayGainTrackPeak: String? = nil,
        replayGainAlbumGain: String? = nil,
        replayGainAlbumPeak: String? = nil,
        replayGainReferenceLoudness: String? = nil,
        fileName: String = "",
        durationMilliseconds: Int = 0,
        bitrate: Int = 0,
        sampleRate: Int = 0,
        channels: Int = 0,
        rawProperties: [String: [String]] = [:],
        customFields: [CustomTagField] = [],
        pictures: [AudioPicture] = [],
        pictureSupport: AudioPictureSupport = .coverOnly
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.genre = genre
        self.date = date
        self.language = language
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.composer = composer
        self.lyricist = lyricist
        self.comment = comment
        self.lyrics = lyrics
        self.copyright = copyright
        self.rating = rating
        self.replayGainTrackGain = replayGainTrackGain
        self.replayGainTrackPeak = replayGainTrackPeak
        self.replayGainAlbumGain = replayGainAlbumGain
        self.replayGainAlbumPeak = replayGainAlbumPeak
        self.replayGainReferenceLoudness = replayGainReferenceLoudness
        self.fileName = fileName
        self.durationMilliseconds = durationMilliseconds
        self.bitrate = bitrate
        self.sampleRate = sampleRate
        self.channels = channels
        self.rawProperties = rawProperties
        self.customFields = customFields
        self.pictures = pictures
        self.pictureSupport = pictureSupport
    }

    static func make(
        fileName: String,
        durationMilliseconds: Int,
        bitrate: Int,
        sampleRate: Int,
        channels: Int,
        nativeRating: Int,
        pictureSupportRaw: Int32,
        properties: [String: [String]],
        pictures: [AudioPicture],
        multiValueSeparator: String
    ) -> AudioTagData {
        func text(_ key: String) -> String? {
            for candidate in AudioTagKeys.readKeys(key) {
                guard let values = properties[candidate], !values.isEmpty else { continue }
                if values.count == 1 {
                    let trimmed = values[0].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                } else {
                    let parts = values
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    if !parts.isEmpty { return parts.joined(separator: multiValueSeparator) }
                }
            }
            return nil
        }

        func number(_ key: String) -> Int? {
            for candidate in AudioTagKeys.readKeys(key) {
                guard let first = properties[candidate]?.first else { continue }
                let head = first.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first
                if let value = head.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
                    return value
                }
            }
            return nil
        }

        let customFields = properties
            .compactMap { key, values -> CustomTagField? in
                AudioTagKeys.isReserved(key)
                    ? nil
                    : CustomTagField(key: key, value: values.joined(separator: "; "))
            }
            .sorted { $0.key.uppercased() < $1.key.uppercased() }

        let resolvedRating: Int?
        if nativeRating >= 0 {
            resolvedRating = (1...5).contains(nativeRating) ? nativeRating : nil
        } else {
            resolvedRating = legacyRating(from: properties)
        }

        let support = AudioPictureSupport(rawValue: pictureSupportRaw) ?? .coverOnly

        return AudioTagData(
            title: text("TITLE"),
            artist: text("ARTIST"),
            album: text("ALBUM"),
            albumArtist: text("ALBUMARTIST"),
            genre: text("GENRE"),
            date: text("DATE"),
            language: text("LANGUAGE"),
            trackNumber: number("TRACKNUMBER").map(String.init),
            discNumber: number("DISCNUMBER"),
            composer: text("COMPOSER"),
            lyricist: text("LYRICIST"),
            comment: text("COMMENT"),
            lyrics: text("LYRICS"),
            copyright: text("COPYRIGHT"),
            rating: resolvedRating,
            replayGainTrackGain: text("REPLAYGAIN_TRACK_GAIN"),
            replayGainTrackPeak: text("REPLAYGAIN_TRACK_PEAK"),
            replayGainAlbumGain: text("REPLAYGAIN_ALBUM_GAIN"),
            replayGainAlbumPeak: text("REPLAYGAIN_ALBUM_PEAK"),
            replayGainReferenceLoudness: text("REPLAYGAIN_REFERENCE_LOUDNESS"),
            fileName: fileName,
            durationMilliseconds: durationMilliseconds,
            bitrate: bitrate,
            sampleRate: sampleRate,
            channels: channels,
            rawProperties: properties,
            customFields: customFields,
            pictures: pictures,
            pictureSupport: support
        )
    }

    static func legacyRating(from properties: [String: [String]]) -> Int? {
        var rawValue: String?
        for key in AudioTagKeys.readKeys("RATING") {
            if let first = properties[key]?.first?.trimmingCharacters(in: .whitespacesAndNewlines),
               !first.isEmpty {
                rawValue = first
                break
            }
        }
        guard let raw = rawValue else { return nil }
        if let pipeIndex = raw.firstIndex(of: "|") {
            let afterFirst = raw[raw.index(after: pipeIndex)...]
            let ratingPart = afterFirst.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first
            guard let value = ratingPart.flatMap({ Int($0) }) else { return nil }
            if value >= 255 { return 5 }
            if value >= 196 { return 4 }
            if value >= 128 { return 3 }
            if value >= 64 { return 2 }
            if value > 0 { return 1 }
            return nil
        }
        guard let value = Int(raw) else { return nil }
        if value <= 0 { return nil }
        if value <= 5 { return value }
        return min(max(value / 20, 1), 5)
    }
}
