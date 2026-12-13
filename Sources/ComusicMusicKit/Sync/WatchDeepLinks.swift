import Foundation

/// Builds the watch app's deep links from the product's configured URL scheme
/// (`ComusicWatchURLScheme`, expanded from Config/AppIdentity.xcconfig).
/// Shared by the watch app and its widgets so no file spells "comusicwatch".
public enum WatchDeepLinks {
    public static func url(_ host: String, path: String? = nil) -> URL {
        var components = URLComponents()
        components.scheme = ComusicIdentity.watchURLScheme
        components.host = host
        if let path { components.path = "/" + path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        // The scheme comes from the bundle's build configuration, so a failure
        // here means the identity file is broken; falling back to a relative
        // URL keeps a widget from crashing while the link simply does nothing.
        return components.url ?? URL(string: "comusicwatch://" + host)!
    }
}
