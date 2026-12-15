import Foundation

/// The container an audio payload actually uses, read from its leading bytes
/// instead of the server's MIME type or URL extension.
public enum AudioContainer: String, CaseIterable, Sendable {
    case flac
    case mp3
    case m4a
    case aac
    case ogg
    case wav

    public var fileExtension: String { rawValue }

    /// Looks past a complete leading ID3 tag when its bytes are available.
    public static func sniff(_ header: Data) -> AudioContainer? {
        let bytes = [UInt8](header)
        if let tagEnd = id3End(bytes), bytes.count > tagEnd {
            let inner = Array(bytes[tagEnd...])
            if let sniffed = plain(inner), sniffed != .mp3 { return sniffed }
            return .mp3
        }
        if bytes.starts(with: [0x49, 0x44, 0x33]) { return .mp3 }
        return plain(bytes)
    }

    /// Byte length of a leading ID3v2 tag, including its optional footer.
    public static func id3End(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 10,
              bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33
        else { return nil }
        let size = (Int(bytes[6] & 0x7F) << 21)
            | (Int(bytes[7] & 0x7F) << 14)
            | (Int(bytes[8] & 0x7F) << 7)
            | Int(bytes[9] & 0x7F)
        return 10 + size + (bytes[5] & 0x10 == 0 ? 0 : 10)
    }

    /// Reads the first audio bytes of a file, skipping an ID3v2 tag when one
    /// precedes the actual container.
    public static func audioHeader(from fileURL: URL, count: Int = 64) throws -> Data {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        let prefix = try handle.read(upToCount: max(10, count)) ?? Data()
        guard let tagEnd = id3End([UInt8](prefix)), tagEnd < 128 * 1024 * 1024 else {
            return prefix
        }
        try handle.seek(toOffset: UInt64(tagEnd))
        let inner = try handle.read(upToCount: count) ?? Data()
        return sniff(inner) == nil ? prefix : inner
    }

    public static func hex(_ header: Data, count: Int = 12) -> String {
        header.prefix(count).map { String(format: "%02x", $0) }.joined()
    }

    private static func plain(_ bytes: [UInt8]) -> AudioContainer? {
        func starts(_ literal: [UInt8], at offset: Int = 0) -> Bool {
            bytes.count >= offset + literal.count
                && bytes[offset..<offset + literal.count].elementsEqual(literal)
        }

        if starts([0x66, 0x4C, 0x61, 0x43]) { return .flac }
        if starts([0x66, 0x74, 0x79, 0x70], at: 4) { return .m4a }
        if starts([0x4F, 0x67, 0x67, 0x53]) { return .ogg }
        if starts([0x52, 0x49, 0x46, 0x46])
            && starts([0x57, 0x41, 0x56, 0x45], at: 8) { return .wav }
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] & 0xE0 == 0xE0 {
            // MPEG audio uses a non-zero layer field; ADTS AAC has layer 0.
            return bytes[1] & 0x06 == 0 ? .aac : .mp3
        }
        return nil
    }
}
