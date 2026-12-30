// SPDX-License-Identifier: Apache-2.0
// Swift wrapper over GoCoAudioTagC (TagLib + Lyrico frame-patching engine).
import Foundation
import Darwin
import GoCoAudioTagC

public enum AudioTagError: Error, LocalizedError, Equatable {
    case openFailed(path: String, errnoCode: Int32)
    case readFailed(path: String)
    case invalidRating(Int)
    case ratingKeyNotAllowed(String)
    case emptyPicture
    case writeFailed(path: String)
    case verificationFailed(path: String)

    public var errorDescription: String? {
        switch self {
        case let .openFailed(path, errnoCode):
            return "Unable to open audio file '\(path)' (errno \(errnoCode))."
        case let .readFailed(path):
            return "Unable to read audio tags from '\(path)'."
        case let .invalidRating(rating):
            return "Rating must be within 0...5, got \(rating)."
        case let .ratingKeyNotAllowed(key):
            return "Rating key '\(key)' must be passed via the rating parameter."
        case .emptyPicture:
            return "Embedded picture data must not be empty."
        case let .writeFailed(path):
            return "Unable to write audio tags to '\(path)'."
        case let .verificationFailed(path):
            return "Written audio file '\(path)' failed post-write readability verification."
        }
    }
}

public enum AudioTagReader {
    public static func read(
        url: URL,
        readPictures: Bool = true,
        multiValueSeparator: String = "/"
    ) throws -> AudioTagData {
        let fd = url.path.withCString { path in
            Darwin.open(path, O_RDONLY)
        }
        guard fd >= 0 else {
            throw AudioTagError.openFailed(path: url.path, errnoCode: errno)
        }
        defer { Darwin.close(fd) }

        var metadata = GoCoTagMetadata()
        guard goco_tag_read_fd(fd, readPictures, &metadata) else {
            throw AudioTagError.readFailed(path: url.path)
        }
        defer { goco_tag_free_metadata(&metadata) }

        var properties = [String: [String]]()
        if let propPtr = metadata.properties, metadata.property_count > 0 {
            properties.reserveCapacity(metadata.property_count)
            for i in 0..<metadata.property_count {
                let prop = propPtr[i]
                guard let keyPtr = prop.key else { continue }
                let key = String(cString: keyPtr)
                var values = [String]()
                if let valArray = prop.values, prop.value_count > 0 {
                    values.reserveCapacity(prop.value_count)
                    for j in 0..<prop.value_count {
                        if let valPtr = valArray[j] {
                            values.append(String(cString: valPtr))
                        }
                    }
                }
                properties[key] = values
            }
        }

        var pictures = [AudioPicture]()
        if let picPtr = metadata.pictures, metadata.picture_count > 0 {
            pictures.reserveCapacity(metadata.picture_count)
            for i in 0..<metadata.picture_count {
                let pic = picPtr[i]
                guard let dataPtr = pic.data, pic.data_size > 0 else { continue }
                let data = Data(bytes: dataPtr, count: pic.data_size)
                let mimeType = pic.mime_type.map { String(cString: $0) } ?? ""
                let description = pic.description.map { String(cString: $0) } ?? ""
                let pictureType = pic.picture_type.map { String(cString: $0) } ?? ""
                pictures.append(AudioPicture(
                    data: data,
                    mimeType: mimeType,
                    description: description,
                    pictureType: pictureType
                ))
            }
        }

        return AudioTagData.make(
            fileName: url.lastPathComponent,
            durationMilliseconds: Int(metadata.duration_ms),
            bitrate: Int(metadata.bitrate),
            sampleRate: Int(metadata.sample_rate),
            channels: Int(metadata.channels),
            nativeRating: Int(metadata.rating),
            pictureSupportRaw: metadata.picture_support,
            properties: properties,
            pictures: pictures,
            multiValueSeparator: multiValueSeparator
        )
    }

    public static func id3GenreName(index: Int) -> String? {
        guard let cString = goco_tag_id3_genre_name(Int32(index)) else {
            return nil
        }
        return String(cString: cString)
    }
}

public enum AudioTagWriter {
    public static func write(
        url: URL,
        updates: [String: String],
        rating: Int? = nil,
        pictures: [AudioPicture]? = nil
    ) throws {
        if let rating, !(0...5).contains(rating) {
            throw AudioTagError.invalidRating(rating)
        }
        for key in updates.keys {
            let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if AudioTagKeys.ratingKeys.contains(normalized) {
                throw AudioTagError.ratingKeyNotAllowed(key)
            }
        }
        if let pictures, pictures.contains(where: { $0.data.isEmpty }) {
            throw AudioTagError.emptyPicture
        }

        let expanded = AudioTagKeys.expandUpdates(updates)
        let sortedUpdates = expanded.sorted { $0.key < $1.key }

        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stagingName = ext.isEmpty
            ? ".tagtmp-\(UUID().uuidString)"
            : ".tagtmp-\(UUID().uuidString).\(ext)"
        let stagingURL = directory.appendingPathComponent(stagingName)

        try fileManager.copyItem(at: url, to: stagingURL)
        var didReplace = false
        defer {
            if !didReplace {
                try? fileManager.removeItem(at: stagingURL)
            }
        }

        var statBuf = stat()
        let gotStat = stagingURL.path.withCString { path in
            Darwin.lstat(path, &statBuf) == 0
        }
        guard gotStat else {
            throw AudioTagError.openFailed(path: stagingURL.path, errnoCode: errno)
        }
        let originalMode = statBuf.st_mode & 0o7777
        let needsOwnerWrite = (originalMode & 0o200) == 0
        if needsOwnerWrite {
            let writableMode = originalMode | 0o200
            let chmodOK = stagingURL.path.withCString { path in
                Darwin.chmod(path, writableMode) == 0
            }
            guard chmodOK else {
                throw AudioTagError.openFailed(path: stagingURL.path, errnoCode: errno)
            }
        }

        let fd = stagingURL.path.withCString { path in
            Darwin.open(path, O_RDWR)
        }
        guard fd >= 0 else {
            throw AudioTagError.openFailed(path: stagingURL.path, errnoCode: errno)
        }

        let wrote: Bool
        do {
            wrote = performWrite(
                fd: fd,
                updates: sortedUpdates,
                rating: Int32(rating ?? -1),
                pictures: pictures
            )
        }
        Darwin.close(fd)

        guard wrote else {
            throw AudioTagError.writeFailed(path: url.path)
        }

        // Verify the staged output is still readable before replacing the original.
        let verifyFD = stagingURL.path.withCString { path in
            Darwin.open(path, O_RDONLY)
        }
        guard verifyFD >= 0 else {
            throw AudioTagError.openFailed(path: stagingURL.path, errnoCode: errno)
        }
        var verifyMetadata = GoCoTagMetadata()
        let readable = goco_tag_read_fd(verifyFD, pictures != nil, &verifyMetadata)
        goco_tag_free_metadata(&verifyMetadata)
        Darwin.close(verifyFD)

        guard readable else {
            throw AudioTagError.verificationFailed(path: url.path)
        }

        if needsOwnerWrite {
            let restored = stagingURL.path.withCString { path in
                Darwin.chmod(path, originalMode) == 0
            }
            guard restored else {
                throw AudioTagError.writeFailed(path: url.path)
            }
        }

        // Same-directory rename is POSIX-atomic and avoids Foundation.replaceItemAt
        // deadlocking when multiple writers saturate Swift's cooperative thread pool.
        let replaced = stagingURL.path.withCString { src in
            url.path.withCString { dst in
                Darwin.rename(src, dst) == 0
            }
        }
        guard replaced else {
            throw AudioTagError.writeFailed(path: url.path)
        }
        didReplace = true
    }

    private static func performWrite(
        fd: Int32,
        updates: [(key: String, value: String)],
        rating: Int32,
        pictures: [AudioPicture]?
    ) -> Bool {
        var allocatedStrings = [UnsafeMutablePointer<CChar>]()
        defer {
            for ptr in allocatedStrings {
                free(ptr)
            }
        }

        func dupCString(_ string: String) -> UnsafePointer<CChar> {
            let ptr = strdup(string)!
            allocatedStrings.append(ptr)
            return UnsafePointer(ptr)
        }

        let cUpdates: [GoCoTagUpdate] = updates.map { entry in
            GoCoTagUpdate(
                key: dupCString(entry.key),
                value: dupCString(entry.value)
            )
        }

        guard let pictures else {
            return cUpdates.withUnsafeBufferPointer { updateBuffer in
                goco_tag_write_fd(
                    fd,
                    updateBuffer.baseAddress,
                    updateBuffer.count,
                    rating,
                    nil,
                    0,
                    false
                )
            }
        }

        var allocatedData = [UnsafeMutablePointer<UInt8>]()
        defer {
            for ptr in allocatedData {
                ptr.deallocate()
            }
        }

        let cPictures: [GoCoTagPictureInput] = pictures.map { picture in
            let byteCount = picture.data.count
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(byteCount, 1))
            if byteCount > 0 {
                picture.data.copyBytes(to: buffer, count: byteCount)
            }
            allocatedData.append(buffer)
            return GoCoTagPictureInput(
                data: UnsafePointer(buffer),
                data_size: byteCount,
                mime_type: dupCString(picture.mimeType),
                description: dupCString(picture.description),
                picture_type: dupCString(picture.pictureType)
            )
        }

        return cUpdates.withUnsafeBufferPointer { updateBuffer in
            cPictures.withUnsafeBufferPointer { pictureBuffer in
                goco_tag_write_fd(
                    fd,
                    updateBuffer.baseAddress,
                    updateBuffer.count,
                    rating,
                    pictureBuffer.baseAddress,
                    pictureBuffer.count,
                    true
                )
            }
        }
    }
}
