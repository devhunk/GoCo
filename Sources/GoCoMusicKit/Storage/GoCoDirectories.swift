import Foundation

/// The app's on-disk homes, so every store spells the `GoCo/…` folder once.
 public enum GoCoDirectories {
    /// `~/Library/Application Support/<bundle identifier>/<sub>`, created on first use.
     public static func applicationSupport(_ sub: String? = nil) -> URL {
        directory(for: .applicationSupportDirectory, sub: sub)
    }

    /// `~/Library/Caches/<bundle identifier>/<sub>`, created on first use.
     public static func caches(_ sub: String? = nil) -> URL {
        directory(for: .cachesDirectory, sub: sub)
    }

    private static func directory(for base: FileManager.SearchPathDirectory, sub: String?) -> URL {
        var url = FileManager.default.urls(for: base, in: .userDomainMask)[0]
            .appendingPathComponent(GoCoIdentity.namespace, isDirectory: true)
        if let sub { url.appendPathComponent(sub, isDirectory: true) }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
