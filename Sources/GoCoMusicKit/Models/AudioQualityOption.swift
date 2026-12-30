import Foundation

/// Keep service wording separate from the internal cross-service quality key.
 public struct AudioQualityOption: Identifiable, Equatable, Sendable {
     public let quality: AudioQuality
     public var title: String
     public var actual: AudioQuality?
     public var restriction: String?
     public var namesOwnTiers = false
     public var isPlayable: Bool { restriction == nil }
     public var servedQuality: AudioQuality { actual ?? quality }
     public var detail: String {
         if let restriction { return restriction }
         guard let actual, actual != quality else { return "" }
         return String(localized: "实际播放：\(actual.displayName)")
     }
     public var id: String { quality.rawValue }

     public init(quality: AudioQuality, title: String) {
        self.quality = quality
        self.title = title
    }

     public static func qishuiLocal(url: URL, level: String?, duration: TimeInterval) -> Self? {
        guard let level, let quality = AudioQuality(rawValue: level),
              let measured = localBitrate(url: url, duration: duration) else { return nil }
        return .init(quality: quality, title: titled(quality.displayName, bitrate: measured.value, estimated: measured.estimated))
    }

     public static func qishui(quality: AudioQuality, bitrate: Int?, byteCount: Int, durationMS: Int) -> Self {
        let measured = Self.bitrate(reported: bitrate.map(Double.init), byteCount: Double(byteCount),
                                    durationSeconds: Double(durationMS) / 1000)
        return .init(quality: quality, title: titled(quality.displayName, bitrate: measured?.value,
                                                     estimated: measured?.estimated ?? false))
    }

    /// A downloaded or cached file: the container's bitrate, else size ÷ duration.
     public static func unifiedLocal(url: URL, quality: AudioQuality, duration: TimeInterval) -> Self {
        let measured = localBitrate(url: url, duration: duration)
        return .init(quality: quality, title: unifiedTitle(quality: quality, bitrate: measured?.value,
                                                           estimated: measured?.estimated ?? false))
    }

    private static func localBitrate(url: URL, duration: TimeInterval) -> (value: Double, estimated: Bool)? {
        guard url.isFileURL else { return nil }
        #if canImport(AudioToolbox)
        if let bitrate = AudioQualityCheck.localBitrate(url: url) { return (Double(bitrate), false) }
        #endif
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Double.init)
        return bitrate(reported: nil, byteCount: bytes, durationSeconds: duration)
    }

    /// The reported bitrate when there is one, else an estimate from size and length.
     public static func bitrate(reported: Double?, byteCount: Double?, durationSeconds: Double?) -> (value: Double, estimated: Bool)? {
        if let reported, reported.isFinite, reported > 0 { return (reported, false) }
        return estimatedBitrate(byteCount: byteCount, durationSeconds: durationSeconds).map { ($0, true) }
    }

     public static func estimatedBitrate(byteCount: Double?, durationSeconds: Double?) -> Double? {
        guard let byteCount, let durationSeconds, byteCount.isFinite, durationSeconds.isFinite,
              byteCount > 0, durationSeconds > 0 else { return nil }
        let bitrate = byteCount * 8 / durationSeconds
        return bitrate.isFinite && bitrate > 0 ? bitrate : nil
    }

    /// The unified title from a reported bitrate, or one estimated from size and length.
     public static func unifiedTitle(quality: AudioQuality, reportedBitrate: Double?,
                             byteCount: Double?, durationSeconds: Double?) -> String {
        let measured = bitrate(reported: reportedBitrate, byteCount: byteCount, durationSeconds: durationSeconds)
        return unifiedTitle(quality: quality, bitrate: measured?.value, estimated: measured?.estimated ?? false)
    }

     public static func unifiedTitle(quality: AudioQuality, bitrate: Double? = nil, estimated: Bool = false) -> String {
        let name: String
        switch quality {
        case .standard: name = "标准"
        case .higher, .exhigh: name = "高品质"
        case .lossless: name = "无损"
        case .hires: name = "高解析度无损"
        default: return "音质"
        }
        return titled(name, bitrate: bitrate, estimated: estimated)
    }

    /// "名称 · 320 kbps"; an estimate reads "名称 · 约937.7 kbps".
     public static func titled(_ name: String, bitrate: Double?, estimated: Bool) -> String {
        guard let bitrate, bitrate.isFinite, bitrate > 0 else { return name }
        let kbps = bitrate / 1000
        let rounded = String(format: "%.1f", kbps)
        let text = rounded.hasSuffix(".0") ? String(rounded.dropLast(2)) : rounded
        return "\(name) · \(estimated ? "约 " : "")\(text) kbps"
    }

     public static func unified(_ options: [AudioQualityOption]) -> [AudioQualityOption] {
        if options.contains(where: \.namesOwnTiers) {
            var seen: Set<AudioQuality> = []
            return options.filter { seen.insert($0.quality).inserted }
        }
        var result: [AudioQualityOption] = []
        for option in options.sorted(by: { (AudioQuality.allCases.firstIndex(of: $0.quality) ?? 0) < (AudioQuality.allCases.firstIndex(of: $1.quality) ?? 0) }) {
            guard [.standard, .higher, .exhigh, .lossless, .hires].contains(option.quality) else { continue }
            if option.quality == .exhigh, option.isPlayable { result.removeAll { $0.quality == .higher } }
            if !result.contains(where: { $0.quality == option.quality }) { result.append(option) }
        }
        return result
    }

     public static func responseTitle(name: String?, format: String? = nil, bitrate: Int? = nil, fallback: String) -> String {
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
        var parts: [String] = []
        if let format, !format.isEmpty { parts.append(format) }
        if let bitrate, bitrate > 0 { parts.append("\(bitrate >= 1000 ? bitrate / 1000 : bitrate) kbps") }
        return parts.isEmpty ? fallback : parts.joined(separator: " · ")
    }
}
