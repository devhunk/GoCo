import Compression
import Foundation

/// One danmaku entry from the XML `list.so` feed.
public struct BilibiliDanmaku: Hashable, Sendable {
    public let time: TimeInterval
    /// Pool mode: 1–3 scroll right-to-left, 4 bottom, 5 top.
    public let mode: Int
    public let color: UInt32
    public let text: String

    public init(time: TimeInterval, mode: Int, color: UInt32, text: String) {
        self.time = time
        self.mode = mode
        self.color = color
        self.text = text
    }
}

public enum BilibiliDanmakuCodec {
    /// Decode a `list.so` response. The endpoint serves raw-DEFLATE bodies
    /// (`Content-Encoding: deflate`); URLSession sometimes hands those over
    /// already inflated, so both shapes are accepted.
    public static func decode(_ data: Data) -> [BilibiliDanmaku] {
        if let list = parseXML(data) { return list }
        if let inflated = inflate(data), let list = parseXML(inflated) { return list }
        return []
    }

    /// Returns nil when `data` is not a danmaku XML document.
    public static func parseXML(_ data: Data) -> [BilibiliDanmaku]? {
        guard let xml = String(data: data, encoding: .utf8), xml.contains("<d p=\"") else {
            return nil
        }
        var items: [BilibiliDanmaku] = []
        for chunk in xml.components(separatedBy: "<d p=\"").dropFirst() {
            guard let attributeEnd = chunk.range(of: "\">") else { continue }
            let attributes = chunk[..<attributeEnd.lowerBound]
            let remainder = chunk[attributeEnd.upperBound...]
            let textEnd = remainder.range(of: "</d>")?.lowerBound ?? remainder.endIndex
            let text = unescape(String(remainder[..<textEnd]))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let fields = attributes.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 6,
                  let time = Double(fields[0]),
                  let mode = Int(fields[1]),
                  let color = UInt32(fields[3]),
                  fields[5] == "0" else { continue }
            items.append(BilibiliDanmaku(time: time, mode: mode, color: color, text: text))
        }
        return items.sorted { $0.time < $1.time }
    }

    static func inflate(_ data: Data, maxOutputBytes: Int = 16 * 1024 * 1024) -> Data? {
        guard !data.isEmpty, maxOutputBytes > 0 else { return nil }
        let chunkSize = 64 * 1024
        var output = Data()
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        let dummyPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummyPtr.deallocate() }
        var stream = compression_stream(
            dst_ptr: dummyPtr,
            dst_size: 0,
            src_ptr: UnsafePointer(dummyPtr),
            src_size: 0,
            state: nil
        )
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            return nil
        }
        defer { compression_stream_destroy(&stream) }

        return data.withUnsafeBytes { input in
            guard let inBase = input.bindMemory(to: UInt8.self).baseAddress else { return nil }
            stream.src_ptr = inBase
            stream.src_size = data.count

            while true {
                let status: compression_status = chunk.withUnsafeMutableBufferPointer { buf in
                    stream.dst_ptr = buf.baseAddress!
                    stream.dst_size = buf.count
                    return compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    guard output.count <= maxOutputBytes - produced else { return nil }
                    output.append(contentsOf: chunk[..<produced])
                }
                switch status {
                case COMPRESSION_STATUS_END:
                    return output.isEmpty ? nil : output
                case COMPRESSION_STATUS_OK:
                    if produced == 0 && stream.src_size == 0 {
                        return nil
                    }
                    continue
                default:
                    return nil
                }
            }
        }
    }

    private static func unescape(_ text: String) -> String {
        var result = text
        // Numeric entities (&#123; / &#x1F600;) must be decoded before `&amp;` so `&amp;#65;` stays literal `&#65;`.
        if result.contains("&#") {
            var scalars = String.UnicodeScalarView()
            var index = result.startIndex
            while index < result.endIndex {
                if result[index] == "&",
                   result[index...].hasPrefix("&#"),
                   let semicolon = result[index...].firstIndex(of: ";") {
                    let body = result[result.index(index, offsetBy: 2)..<semicolon]
                    let value = body.hasPrefix("x") || body.hasPrefix("X")
                        ? UInt32(body.dropFirst(), radix: 16)
                        : UInt32(body, radix: 10)
                    if let value, let scalar = UnicodeScalar(value) {
                        scalars.append(scalar)
                        index = result.index(after: semicolon)
                        continue
                    }
                }
                scalars.append(contentsOf: result[index].unicodeScalars)
                index = result.index(after: index)
            }
            result = String(scalars)
        }
        return result.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// Fetches and decodes the danmaku feed for one video page.
public enum BilibiliDanmakuClient {
    private static let session: URLSession = {
        let configuration = GoCoURLSession.makeEphemeralConfiguration(requestTimeout: 15, resourceTimeout: 30)
        configuration.timeoutIntervalForRequest = 15
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    public static func fetch(cid: Int64, headers: [String: String]) async throws -> [BilibiliDanmaku] {
        guard let url = URL(string: "https://api.bilibili.com/x/v1/dm/list.so?oid=\(cid)") else {
            throw BilibiliError.invalidResponse
        }
        var request = URLRequest(url: url)
        for (name, value) in headers where name.caseInsensitiveCompare("Accept-Encoding") != .orderedSame {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("deflate", forHTTPHeaderField: "Accept-Encoding")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw BilibiliError.invalidResponse
        }
        return BilibiliDanmakuCodec.decode(data)
    }
}
