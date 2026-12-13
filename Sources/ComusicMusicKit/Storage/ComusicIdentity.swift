import Foundation

/// All persistent state is scoped to an installation's product identity.
///
/// Every app built from this package — Comusic and GoCo — carries its own
/// identifiers, and the identifier decides which on-disk namespace the build
/// writes (Application Support folder, caches, keychain service, sync folder).
///
/// Mapping is fail-closed: a bundle identifier the table does not recognise
/// gets its own namespace instead of being folded into the release product.
/// That is what keeps a new product from reading another product's files, and
/// also what keeps a test host (which may not carry our Info.plist) from
/// silently pointing at the release namespace.
public enum ComusicIdentity {
    public static let releaseBundleIdentifier = "com.iodevo.comusic"
    public static let developmentBundleIdentifier = releaseBundleIdentifier + ".dev"
    public static let development2BundleIdentifier = releaseBundleIdentifier + ".dev2"
    public static let goCoBundleIdentifier = "com.iodevo.goco"
    public static let goCoDevelopmentBundleIdentifier = goCoBundleIdentifier + ".dev"

    /// The product a bundle identifier belongs to, if the table knows it.
    /// Extension identifiers (`…​.watchkitapp`, `…​.widgets`) resolve to their
    /// containing app's product.
    public static func product(for bundleIdentifier: String?) -> String? {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
        let families: [(root: String, product: String)] = [
            (developmentBundleIdentifier, "comusic.dev"),
            (development2BundleIdentifier, "comusic.dev"),
            (releaseBundleIdentifier, "comusic"),
            (goCoDevelopmentBundleIdentifier, "goco.dev"),
            (goCoBundleIdentifier, "goco"),
        ]
        for family in families
        where bundleIdentifier == family.root || bundleIdentifier.hasPrefix(family.root + ".") {
            return family.product
        }
        return nil
    }

    /// Namespace for an installation. Known products keep their historic
    /// namespaces so existing installs keep their data. An unknown identifier is
    /// its own namespace; `nil` (no bundle identifier, e.g. some test hosts)
    /// falls back to the test namespace rather than the release one.
    public static func namespace(for bundleIdentifier: String?) -> String {
        switch product(for: bundleIdentifier) {
        case "comusic.dev": return developmentBundleIdentifier
        case "comusic": return releaseBundleIdentifier
        case "goco": return goCoBundleIdentifier
        case "goco.dev": return goCoDevelopmentBundleIdentifier
        default:
            // Unknown identifier or none at all: never the release namespace.
            return bundleIdentifier ?? testNamespace
        }
    }

    static let testNamespace = "com.iodevo.comusic.tests"

    public static var namespace: String { namespace(for: Bundle.main.bundleIdentifier) }

    public static var productNamespace: String? { product(for: Bundle.main.bundleIdentifier) }

    public static var isGoCo: Bool {
        guard let product = productNamespace else { return false }
        return product.hasPrefix("goco")
    }

    /// `Comusic`, `Comusic Dev`, `GoCo`, or `GoCo Dev`. Used for the iCloud
    /// Drive sync folder name so a GoCo repository can never be mistaken for a
    /// Comusic one.
    public static func syncDirectoryName(for bundleIdentifier: String?) -> String {
        switch product(for: bundleIdentifier) {
        case "comusic.dev": return "Comusic Dev"
        case "comusic": return "Comusic"
        case "goco.dev": return "GoCo Dev"
        case "goco": return "GoCo"
        default:
            // Unknown identifier: its own folder, derived from the identifier so
            // two unknown builds also stay apart.
            return bundleIdentifier ?? "Comusic"
        }
    }

    public static var syncDirectoryName: String { syncDirectoryName(for: Bundle.main.bundleIdentifier) }

    public static func keychainService(_ purpose: String, for bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> String {
        namespace(for: bundleIdentifier) + "." + purpose
    }

    /// The product name written into repository manifests; distinguishes a
    /// GoCo sync repository from a Comusic one.
    public static var syncRepositoryApplication: String { syncDirectoryName }

    public static var releaseRepository: String {
        (Bundle.main.object(forInfoDictionaryKey: "ComusicReleaseRepository") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // MARK: - Runtime product switches (expanded from Config/AppIdentity.xcconfig)

    /// Cloud account sync (iCloud Keychain, CloudKit, KVS) for this product.
    /// Defaults to on so unit tests and the existing Comusic builds behave as
    /// before; a product whose Info.plist sets `ComusicCloudSyncEnabled = NO`
    /// keeps the engine out of the process.
    public static var cloudSyncEnabled: Bool {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "ComusicCloudSyncEnabled") as? String else {
            return true
        }
        return ["yes", "true", "1"].contains(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// `comusicwatch` / `gocowatch` — the watch app's URL scheme.
    public static var watchURLScheme: String {
        configuredString("ComusicWatchURLScheme") ?? "comusicwatch"
    }

    /// Prefix for widget `kind`s: `<prefix>.nowplaying`, `<prefix>.quickplay`.
    public static var watchWidgetKindPrefix: String {
        configuredString("ComusicWatchWidgetKindPrefix") ?? "com.iodevo.comusic.watch"
    }

    /// Watch background URLSession identifier for independent offline downloads.
    public static var watchBackgroundSessionIdentifier: String {
        configuredString("ComusicWatchBackgroundSessionIdentifier")
            ?? "com.iodevo.comusic.watch.offline.downloads"
    }

    private static func configuredString(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
