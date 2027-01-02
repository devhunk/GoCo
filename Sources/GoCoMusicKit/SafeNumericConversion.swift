import Foundation

/// Bounds conversions for external or persisted numeric data before they reach
/// `Int`/`Int64` initializers that trap on NaN, infinity, or overflow.
/// Upper bounds fit a 32-bit `Int` so arm64_32 watch hardware is safe too.
public enum SafeNumericConversion {
    public static let maxInt32CompatibleValue = Int(Int32.max)
    private static let maxInt32CompatibleDouble = Double(Int32.max)
    private static let maxInt64SafeMagnitude = 9_000_000_000_000_000_000.0

    public static func milliseconds(fromSeconds seconds: TimeInterval) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        let ms = (seconds * 1_000).rounded()
        guard ms.isFinite, ms < maxInt32CompatibleDouble else { return maxInt32CompatibleValue }
        return Int(ms)
    }

    public static func nonNegativeInt(_ value: Double) -> Int {
        guard value.isFinite, value > 0 else { return 0 }
        guard value < maxInt32CompatibleDouble else { return maxInt32CompatibleValue }
        return Int(value)
    }

    public static func roundedNonNegativeInt(_ value: Double) -> Int {
        guard value.isFinite, value > 0 else { return 0 }
        let rounded = value.rounded()
        guard rounded.isFinite, rounded < maxInt32CompatibleDouble else { return maxInt32CompatibleValue }
        return Int(rounded)
    }

    public static func clampedInt(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        if value >= maxInt32CompatibleDouble { return maxInt32CompatibleValue }
        if value <= -maxInt32CompatibleDouble { return -maxInt32CompatibleValue }
        return Int(value)
    }

    public static func roundedInt(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        let rounded = value.rounded()
        guard rounded.isFinite else { return 0 }
        if rounded >= maxInt32CompatibleDouble { return maxInt32CompatibleValue }
        if rounded <= -maxInt32CompatibleDouble { return -maxInt32CompatibleValue }
        return Int(rounded)
    }

    public static func int64Seconds(from date: Date = Date()) -> Int64 {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite else { return 0 }
        if seconds >= maxInt64SafeMagnitude { return Int64(maxInt64SafeMagnitude) }
        if seconds <= -maxInt64SafeMagnitude { return Int64(-maxInt64SafeMagnitude) }
        return Int64(seconds)
    }

    public static func int64Milliseconds(from date: Date) -> Int64 {
        let ms = date.timeIntervalSince1970 * 1_000
        guard ms.isFinite else { return 0 }
        if ms >= maxInt64SafeMagnitude { return Int64(maxInt64SafeMagnitude) }
        if ms <= -maxInt64SafeMagnitude { return Int64(-maxInt64SafeMagnitude) }
        return Int64(ms)
    }

    public static func mapInt64ID(
        _ raw: Int64,
        maxExactInt: Int64 = Int64(Int.max),
        minExactInt: Int64 = Int64(Int.min),
        fallback: (Int64) -> Int
    ) -> Int {
        if raw >= minExactInt && raw <= maxExactInt, let exact = Int(exactly: raw) {
            return exact
        }
        return fallback(raw)
    }

    public static func decodeCompatibleID<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        forKey key: K,
        fallback: (Int64) -> Int
    ) throws -> Int {
        let raw = try container.decode(Int64.self, forKey: key)
        return mapInt64ID(raw, fallback: fallback)
    }
}
