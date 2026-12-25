import Foundation

/// The production and development app families each have their own data namespace.
public enum GoCoIdentity {
    public static let releaseBundleIdentifier = "com.iodevo.goco"
    public static let developmentBundleIdentifier = releaseBundleIdentifier + ".dev"

    public static func namespace(for bundleIdentifier: String?) -> String {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return testNamespace }
        for root in [developmentBundleIdentifier, releaseBundleIdentifier]
        where bundleIdentifier == root || bundleIdentifier.hasPrefix(root + ".") {
            return root
        }
        return bundleIdentifier
    }

    static let testNamespace = "com.iodevo.goco.tests"

    public static var namespace: String { namespace(for: Bundle.main.bundleIdentifier) }

    public static func syncDirectoryName(for bundleIdentifier: String?) -> String {
        let namespace = namespace(for: bundleIdentifier)
        switch namespace {
        case developmentBundleIdentifier: return "GoCo Dev"
        case releaseBundleIdentifier, testNamespace: return "GoCo"
        default: return namespace
        }
    }

    public static var syncDirectoryName: String { syncDirectoryName(for: Bundle.main.bundleIdentifier) }

    public static var displayName: String {
        configuredString("CFBundleDisplayName")
            ?? configuredString("CFBundleName")
            ?? "GoCo"
    }

    public static func keychainService(_ purpose: String, for bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> String {
        namespace(for: bundleIdentifier) + "." + purpose
    }

    /// Application name written into repository manifests.
    public static var syncRepositoryApplication: String { syncDirectoryName }

    public static var releaseRepository: String {
        (Bundle.main.object(forInfoDictionaryKey: "GoCoReleaseRepository") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // MARK: - Runtime product switches (expanded from Config/AppIdentity.xcconfig)

    /// Cloud account sync (iCloud Keychain, CloudKit, KVS) for this product.
    /// The packaged app sets this based on its signing profile.
    public static var cloudSyncEnabled: Bool {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "GoCoCloudSyncEnabled") as? String else {
            return true
        }
        return ["yes", "true", "1"].contains(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// `gocowatch` — the watch app's URL scheme.
    public static var watchURLScheme: String {
        configuredString("GoCoWatchURLScheme") ?? "gocowatch"
    }

    /// Prefix for widget `kind`s: `<prefix>.nowplaying`, `<prefix>.quickplay`.
    public static var watchWidgetKindPrefix: String {
        configuredString("GoCoWatchWidgetKindPrefix") ?? "com.iodevo.goco.watch"
    }

    /// Watch background URLSession identifier for independent offline downloads.
    public static var watchBackgroundSessionIdentifier: String {
        configuredString("GoCoWatchBackgroundSessionIdentifier")
            ?? "com.iodevo.goco.watch.offline.downloads"
    }

    public static let defaultFeedbackEndpointURL = URL(string: "https://feedback.goco.iodevo.com/v1/feedback")!

    /// Endpoint for submitting user feedback directly over HTTPS.
    public static var feedbackEndpointURL: URL {
        guard let raw = configuredString("GoCoFeedbackEndpoint"),
              !raw.contains("$("),
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else {
            return defaultFeedbackEndpointURL
        }
        return url
    }

    /// Optional build-time HMAC signing secret for feedback requests.
    public static var feedbackSigningSecret: String? {
        guard let raw = configuredString("GoCoFeedbackSigningSecret"),
              !raw.contains("$(") else {
            return nil
        }
        return raw
    }

    private static func configuredString(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
