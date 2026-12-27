import Foundation
import zlib

/// Shared content decryption entry used by plugin audio and lyric results.
/// Transport signing is not content and stays in each platform adapter.
public enum ContentDecryption {
    public enum AudioScheme: String, CaseIterable, Sendable {
#if canImport(JavaScriptCore)
        case qmc
#endif
        case qishui
    }

    public enum LyricScheme: String, CaseIterable, Sendable {
        case qrc
        case krc
    }

    public enum Failure: LocalizedError, Equatable {
        case unsupportedScheme(String)
        case invalidPayload(String)

        public var errorDescription: String? {
            switch self {
            case .unsupportedScheme(let scheme): return "不支持的解密方案：\(scheme)"
            case .invalidPayload(let scheme): return "无法解密的内容（\(scheme)）"
            }
        }
    }

    public static var schemes: [String: [String]] {
        ["audio": AudioScheme.allCases.map(\.rawValue), "lyrics": LyricScheme.allCases.map(\.rawValue) + ["lrcx"]]
    }

    public static func lyrics(_ scheme: LyricScheme, _ payload: String) throws -> String {
        let text: String?
        switch scheme {
        case .qrc: text = QQMusicLyricDecoder.decode(payload)
        case .krc: text = decodeKRC(payload)
        }
        guard let text else { throw Failure.invalidPayload(scheme.rawValue) }
        return text
    }

    public static func lyrics(scheme name: String, _ payload: String) throws -> String {
        guard let scheme = LyricScheme(rawValue: name) else { throw Failure.unsupportedScheme(name) }
        return try lyrics(scheme, payload)
    }

    public static func lrcxFactors(in content: String) -> Int {
        content.firstMatch(of: #/\[kuwo:([0-7]+)\]/#).flatMap { Int($0.output.1, radix: 8) } ?? 11
    }

    public static func lrcxWordTiming(_ a: Int, _ b: Int, factors: Int) -> (start: Int, duration: Int)? {
        let startFactor = factors / 10, durationFactor = factors % 10
        guard startFactor != 0, durationFactor != 0 else { return nil }
        return (abs((a + b) / (2 * startFactor)), abs((a - b) / (2 * durationFactor)))
    }

    private static func decodeKRC(_ content: String) -> String? {
        guard let data = Data(base64Encoded: content), data.count > 4,
              data.starts(with: [0x6b, 0x72, 0x63, 0x31]) else { return nil }
        let key: [UInt8] = [0x40, 0x47, 0x61, 0x77, 0x5e, 0x32, 0x74, 0x47, 0x51, 0x36, 0x31, 0x2d, 0xce, 0xd2, 0x6e, 0x69]
        let compressed = data.dropFirst(4).enumerated().map { $0.element ^ key[$0.offset % key.count] }
        var output = [UInt8](repeating: 0, count: 4 * 1024 * 1024)
        var size = uLongf(output.count)
        let status = compressed.withUnsafeBufferPointer { input in
            output.withUnsafeMutableBufferPointer { out -> Int32 in
                guard let outBase = out.baseAddress, let inBase = input.baseAddress else { return Z_DATA_ERROR }
                return uncompress(outBase, &size, inBase, uLong(compressed.count))
            }
        }
        guard status == Z_OK else { return nil }
        return String(bytes: output.prefix(Int(size)), encoding: .utf8)
    }
}
