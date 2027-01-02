import Foundation
#if os(iOS)
import os
#endif

public enum GoCoLogCategory: String, CaseIterable, Identifiable, Sendable {
    case app = "应用"
    case playback = "播放"
    case unblock = "音源"
    case lyrics = "歌词"
    case network = "网络"
    case importing = "导入"
    case transfer = "手表传输"
    case receipt = "传输确认"
    case inventory = "手表曲库"
    case watch = "手表"
    case storage = "存储"
    case sync = "同步"
    case settings = "设置"
    case plugin = "插件"

    public var id: String { rawValue }
}

public enum GoCoLogLevel: String, CaseIterable, Identifiable, Sendable {
    case debug = "调试"
    case info = "信息"
    case warning = "警告"
    case error = "错误"

    public var id: String { rawValue }
}

public struct GoCoRunLogEntry: Equatable, Identifiable, Sendable {
    public let id: Int
    public let timestamp: String
    public let category: String
    public let level: GoCoLogLevel
    public let message: String

    public init(
        id: Int,
        timestamp: String,
        category: String,
        level: GoCoLogLevel,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.level = level
        self.message = message
    }

    public var isProblem: Bool { level == .warning || level == .error }
}

/// Central redaction for diagnostics. Log call sites should still avoid
/// secrets and user text; this is a second boundary for error descriptions
/// and values returned by system APIs.
public enum GoCoLogRedactor {
    private static let fileURL = regex(#"(?i)\bfile://[^\s)\]}>"'，。]+"#)
    private static let webURL = regex(#"(?i)\bhttps?://[^\s)\]}>"'，。]+"#)
    private static let authorization = regex(
        #"(?i)\bauthorization\b\s*[:=]\s*(?:bearer\s+)?(?:"[^"]*"|'[^']*'|[^\s,;]+)"#
    )
    private static let cookie = regex(#"(?i)\b(?:set-)?cookie\b\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^\n]+)"#)
    private static let secretPair = regex(
        #"(?i)\b([A-Za-z0-9_.-]*(?:token|secret|password|passwd|cookie|auth|ekey|signature|sign|api[_-]?key|access[_-]?key|secret[_-]?key|key)[A-Za-z0-9_.-]*)\b\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^\s,;&]+)"#
    )
    private static let searchPair = regex(
        #"(?i)\b(search|query|keyword|keywords|q)\b\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^\n]+)"#
    )
    private static let bearer = regex(#"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]+"#)
    private static let localPath = regex(
        #"(?<![A-Za-z0-9:])/(?:Users|private|Volumes|var|Library|tmp|opt|Applications)/[^\s)\]}>"'，。]+"#
    )

    public static func redact(_ text: String) -> String {
        var value = text
        value = replacing(fileURL, in: value) { _, _ in "<local-file>" }
        value = replacing(webURL, in: value) { match, source in
            let raw = source.substring(with: match.range)
            guard let components = URLComponents(string: raw),
                  let scheme = components.scheme?.lowercased(),
                  let host = components.host
            else { return "<url>" }
            return "\(scheme)://\(host)/<redacted>"
        }
        value = replacing(authorization, in: value) { _, _ in "authorization=[redacted]" }
        value = replacing(cookie, in: value) { _, _ in "cookie=[redacted]" }
        value = replacing(secretPair, in: value) { match, source in
            "\(source.substring(with: match.range(at: 1)))=[redacted]"
        }
        value = replacing(searchPair, in: value) { match, source in
            "\(source.substring(with: match.range(at: 1)))=[redacted]"
        }
        value = replacing(bearer, in: value) { _, _ in "bearer [redacted]" }
        value = replacing(localPath, in: value) { _, _ in "<local-path>" }
        return value
            .replacingOccurrences(of: "\r\n", with: " ⏎ ")
            .replacingOccurrences(of: "\n", with: " ⏎ ")
            .replacingOccurrences(of: "\r", with: " ⏎ ")
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // Every pattern is a compile-time constant; a failure here is a programming error.
        try! NSRegularExpression(pattern: pattern)
    }

    private static func replacing(
        _ regularExpression: NSRegularExpression,
        in text: String,
        replacement: (NSTextCheckingResult, NSString) -> String
    ) -> String {
        let source = text as NSString
        let matches = regularExpression.matches(
            in: text,
            range: NSRange(location: 0, length: source.length)
        )
        guard !matches.isEmpty else { return text }
        var output = ""
        var location = 0
        for match in matches {
            output += source.substring(with: NSRange(location: location, length: match.range.location - location))
            output += replacement(match, source)
            location = match.range.location + match.range.length
        }
        output += source.substring(from: location)
        return output
    }
}

/// A bounded, line-oriented diagnostics file. Writes are serialized and do
/// not block the caller. When the file would exceed `effectiveMaximumBytes`, the newer
/// half is retained starting at a whole line.
public final class GoCoRunLogStore: @unchecked Sendable {
    public static let defaultMaximumBytes = 2_097_152
    public static let defaultVerboseMaximumBytes = 8_388_608
    public static let defaultVerboseKey = "diagnostics.verboseLogging"

    public static var defaultFileURL: URL {
        GoCoPaths.applicationSupport
            .appendingPathComponent("Diagnostics", isDirectory: true)
            .appendingPathComponent("run.log")
    }

    public let fileURL: URL
    public let maximumBytes: Int
    public let verboseMaximumBytes: Int

    private static let maximumMessageCharacters = 4_000
    private let queue: DispatchQueue
    private let formatter: DateFormatter
    private let verboseLock = NSLock()
    private let verboseDefaults: UserDefaults?
    private let verboseKey: String?
    private var _isVerboseEnabled: Bool

    public var isVerboseEnabled: Bool {
        get {
            verboseLock.lock()
            defer { verboseLock.unlock() }
            return _isVerboseEnabled
        }
        set {
            verboseLock.lock()
            _isVerboseEnabled = newValue
            verboseLock.unlock()
            if let verboseDefaults, let verboseKey {
                verboseDefaults.set(newValue, forKey: verboseKey)
            }
        }
    }

    public var effectiveMaximumBytes: Int {
        isVerboseEnabled ? verboseMaximumBytes : maximumBytes
    }

    public init(
        fileURL: URL = GoCoRunLogStore.defaultFileURL,
        maximumBytes: Int = GoCoRunLogStore.defaultMaximumBytes,
        verboseMaximumBytes: Int? = nil,
        verboseDefaults: UserDefaults? = nil,
        verboseKey: String? = nil
    ) {
        self.fileURL = fileURL
        let baseLimit = max(maximumBytes, 128)
        self.maximumBytes = baseLimit
        self.verboseMaximumBytes = max(verboseMaximumBytes ?? baseLimit, baseLimit)
        self.verboseDefaults = verboseDefaults
        self.verboseKey = verboseKey
        if let verboseDefaults, let verboseKey {
            _isVerboseEnabled = verboseDefaults.bool(forKey: verboseKey)
        } else {
            _isVerboseEnabled = false
        }
        queue = DispatchQueue(label: "com.iodevo.goco.run-log", qos: .utility)
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm:ss.SSS"
    }

    public func writeDebug(
        category: GoCoLogCategory,
        _ message: @autoclosure () -> String,
        at date: Date = Date()
    ) {
        guard isVerboseEnabled else { return }
        write(.debug, category: category, message: message(), at: date)
    }

    public func write(
        _ level: GoCoLogLevel,
        category: GoCoLogCategory,
        message: String,
        at date: Date = Date()
    ) {
        let redacted = GoCoLogRedactor.redact(message)
        let bounded = redacted.count > Self.maximumMessageCharacters
            ? String(redacted.prefix(Self.maximumMessageCharacters)) + "…"
            : redacted
        let limit = effectiveMaximumBytes
        queue.async { [self] in
            let timestamp = formatter.string(from: date)
            let line = "\(timestamp) [\(category.rawValue)][\(level.rawValue)] \(bounded)\n"
            append(Data(line.utf8), maximumBytes: limit)
        }
    }

    public func writeSync(
        _ level: GoCoLogLevel,
        category: GoCoLogCategory,
        message: String,
        at date: Date = Date()
    ) {
        let redacted = GoCoLogRedactor.redact(message)
        let bounded = redacted.count > Self.maximumMessageCharacters
            ? String(redacted.prefix(Self.maximumMessageCharacters)) + "…"
            : redacted
        let limit = effectiveMaximumBytes
        queue.sync { [self] in
            let timestamp = formatter.string(from: date)
            let line = "\(timestamp) [\(category.rawValue)][\(level.rawValue)] \(bounded)\n"
            append(Data(line.utf8), maximumBytes: limit)
        }
    }

    public func flush() {
        queue.sync {}
    }

    public func read() async -> String {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let data = (try? Data(contentsOf: fileURL)) ?? Data()
                continuation.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
    }

    public func fileSizeBytes() async -> Int {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
                let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
                continuation.resume(returning: size)
            }
        }
    }

    public func clear() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                try? FileManager.default.removeItem(at: fileURL)
                continuation.resume()
            }
        }
    }

    private func append(_ data: Data, maximumBytes limit: Int) {
        let manager = FileManager.default
        try? manager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let attributes = try? manager.attributesOfItem(atPath: fileURL.path)
        let existingSize = (attributes?[.size] as? NSNumber)?.intValue ?? 0

        if existingSize + data.count <= limit {
            if manager.fileExists(atPath: fileURL.path),
               let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: fileURL, options: .atomic)
            }
            return
        }

        var combined = (try? Data(contentsOf: fileURL)) ?? Data()
        combined.append(data)
        let keepCount = max(limit / 2, 1)
        var kept = combined.suffix(keepCount)
        if let newline = kept.firstIndex(of: UInt8(ascii: "\n")) {
            kept = kept[kept.index(after: newline)...]
        }
        try? Data(kept).write(to: fileURL, options: .atomic)
    }
}

public enum GoCoRunLog {
    public static let shared = GoCoRunLogStore(
        maximumBytes: GoCoRunLogStore.defaultMaximumBytes,
        verboseMaximumBytes: GoCoRunLogStore.defaultVerboseMaximumBytes,
        verboseDefaults: .standard,
        verboseKey: GoCoRunLogStore.defaultVerboseKey
    )

    public static var fileURL: URL { shared.fileURL }

    public static var isVerboseEnabled: Bool {
        get { shared.isVerboseEnabled }
        set {
            let previous = shared.isVerboseEnabled
            shared.isVerboseEnabled = newValue
            if previous != newValue {
                info(.settings, newValue ? "详细日志已开启" : "详细日志已关闭")
            }
        }
    }

    public static var maximumBytes: Int { shared.effectiveMaximumBytes }

    public static func fileSizeBytes() async -> Int {
        await shared.fileSizeBytes()
    }

    public static func debug(_ category: GoCoLogCategory, _ message: @autoclosure () -> String) {
        shared.writeDebug(category: category, message())
    }

    public static func info(_ category: GoCoLogCategory, _ message: String) {
        shared.write(.info, category: category, message: message)
    }

    public static func warning(_ category: GoCoLogCategory, _ message: String) {
        shared.write(.warning, category: category, message: message)
    }

    public static func error(_ category: GoCoLogCategory, _ message: String) {
        shared.write(.error, category: category, message: message)
    }

    public static func elapsedMS(since start: Date) -> Int {
        SafeNumericConversion.nonNegativeInt(Date().timeIntervalSince(start) * 1_000)
    }

    public static func read() async -> String {
        await shared.read()
    }

    public static func clear() async {
        await shared.clear()
    }

    public static func flush() {
        shared.flush()
    }

    public static func recordLaunch() {
        let app = AppAboutInfo()
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let physicalMB = ProcessInfo.processInfo.physicalMemory / 1_048_576
        #if os(iOS)
        let headroomMB = os_proc_available_memory() / 1_048_576
        let memoryInfo = " · RAM=\(physicalMB)MB 可用=\(headroomMB)MB"
        #else
        let memoryInfo = " · RAM=\(physicalMB)MB"
        #endif
        GoCoRunLog.info(.app, "启动 \(app.name) \(app.version) (\(app.build)) · \(os)\(memoryInfo) · 详细日志=\(isVerboseEnabled ? "已开启" : "已关闭")")
    }

    public static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        let text = GoCoLogRedactor.redact(error.localizedDescription)
        var summary = "\(text.prefix(160)) (\(nsError.domain) \(nsError.code))"
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            let underlyingText = GoCoLogRedactor.redact(underlying.localizedDescription)
            if underlyingText != text, !underlyingText.isEmpty {
                summary += " <- \(underlyingText.prefix(80)) (\(underlying.domain) \(underlying.code))"
            } else {
                summary += " <- (\(underlying.domain) \(underlying.code))"
            }
        }
        return summary
    }

    public static func exportText(_ body: String, at date: Date = Date()) -> String {
        let app = AppAboutInfo()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let limitText = ByteCountFormatter.string(fromByteCount: Int64(maximumBytes), countStyle: .file)
        return """
        # GoCo 运行日志
        # 版本 \(app.version) (\(app.build))
        # 系统 \(ProcessInfo.processInfo.operatingSystemVersionString)
        # 详细日志 \(isVerboseEnabled ? "已开启" : "未开启")
        # 保留上限 \(limitText)
        # 导出 \(formatter.string(from: date))

        \(body)
        """
    }

    public static var exportFileName: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "GoCo-运行日志-\(formatter.string(from: Date()))"
    }

    public static func parse(_ text: String) -> [GoCoRunLogEntry] {
        text.split(separator: "\n", omittingEmptySubsequences: true)
            .enumerated()
            .map { index, raw in
                parseEntry(id: index, line: raw)
            }
    }

    private static func parseEntry(id: Int, line: Substring) -> GoCoRunLogEntry {
        guard line.count > 27 else {
            return GoCoRunLogEntry(
                id: id,
                timestamp: "",
                category: "",
                level: .info,
                message: String(line)
            )
        }
        let timestamp = String(line.prefix(18))
        var rest = line.dropFirst(18)
        guard rest.first == " ", let category = bracketed(&rest), let levelValue = bracketed(&rest),
              let level = GoCoLogLevel(rawValue: levelValue)
        else {
            return GoCoRunLogEntry(
                id: id,
                timestamp: "",
                category: "",
                level: .info,
                message: String(line)
            )
        }
        if rest.first == " " { rest = rest.dropFirst() }
        return GoCoRunLogEntry(
            id: id,
            timestamp: timestamp,
            category: normalizedCategory(category),
            level: level,
            message: String(rest)
        )
    }

    private static func normalizedCategory(_ raw: String) -> String {
        switch raw {
        case "传表": return GoCoLogCategory.transfer.rawValue
        case "回执": return GoCoLogCategory.receipt.rawValue
        case "库存": return GoCoLogCategory.inventory.rawValue
        default: return raw
        }
    }

    private static func bracketed(_ text: inout Substring) -> String? {
        if text.first == " " { text = text.dropFirst() }
        guard text.first == "[", let close = text.firstIndex(of: "]") else { return nil }
        let value = String(text[text.index(after: text.startIndex)..<close])
        text = text[text.index(after: close)...]
        return value
    }
}
