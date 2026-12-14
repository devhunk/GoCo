import Foundation

 public struct CacheUsage: Equatable, Sendable {
     public let bytes: Int64

     public init(bytes: Int64) {
        self.bytes = bytes
    }

     public static let zero = CacheUsage(bytes: 0)

     public var formatted: String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
