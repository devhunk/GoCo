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
    public static let defaultUpdateEndpointURL = URL(string: "https://feedback.goco.iodevo.com/v1/updates/latest")!
    public static let defaultTelemetryEndpointURL = URL(string: "https://feedback.goco.iodevo.com/v1/telemetry/events")!
    public static let defaultSponsorEndpointURL = URL(string: "https://feedback.goco.iodevo.com/v1/sponsor")!

    /// Validates a configured feedback endpoint URL. Only HTTPS is allowed;
    /// under DEBUG builds HTTP is also permitted for `127.0.0.1` and `localhost`.
    public static func validatedFeedbackEndpointURL(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.contains("$("),
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil,
              components.password == nil,
              let url = components.url else {
            return nil
        }
        if scheme == "https" {
            return url
        }
        #if DEBUG
        if scheme == "http", host == "127.0.0.1" || host == "localhost" {
            return url
        }
        #endif
        return nil
    }

    /// Endpoint for submitting user feedback directly over HTTPS.
    public static var feedbackEndpointURL: URL {
        validatedFeedbackEndpointURL(configuredString("GoCoFeedbackEndpoint"))
            ?? defaultFeedbackEndpointURL
    }

    public static func derivedUpdateEndpointURL(from feedbackURL: URL) -> URL {
        guard var components = URLComponents(url: feedbackURL, resolvingAgainstBaseURL: false),
              components.scheme != nil,
              components.host != nil else {
            return defaultUpdateEndpointURL
        }
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        if components.path.hasSuffix("/v1/feedback") {
            components.path = String(components.path.dropLast("/v1/feedback".count))
        }
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        components.path += "/v1/updates/latest"
        components.query = nil
        components.fragment = nil
        return components.url ?? defaultUpdateEndpointURL
    }

    /// Endpoint for checking the latest GoCo release over HTTPS.
    public static var updateEndpointURL: URL {
        validatedFeedbackEndpointURL(configuredString("GoCoUpdateEndpoint"))
            ?? derivedUpdateEndpointURL(from: feedbackEndpointURL)
    }

    public static func derivedTelemetryEndpointURL(from feedbackURL: URL) -> URL {
        guard var components = URLComponents(url: feedbackURL, resolvingAgainstBaseURL: false),
              components.scheme != nil,
              components.host != nil else {
            return defaultTelemetryEndpointURL
        }
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        if components.path.hasSuffix("/v1/feedback") {
            components.path = String(components.path.dropLast("/v1/feedback".count))
        }
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        components.path += "/v1/telemetry/events"
        components.query = nil
        components.fragment = nil
        return components.url ?? defaultTelemetryEndpointURL
    }

    /// Endpoint for submitting anonymous telemetry events over HTTPS.
    public static var telemetryEndpointURL: URL {
        validatedFeedbackEndpointURL(configuredString("GoCoTelemetryEndpoint"))
            ?? derivedTelemetryEndpointURL(from: feedbackEndpointURL)
    }

    public static func derivedSponsorEndpointURL(from feedbackURL: URL) -> URL {
        guard var components = URLComponents(url: feedbackURL, resolvingAgainstBaseURL: false),
              components.scheme != nil,
              components.host != nil else {
            return defaultSponsorEndpointURL
        }
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        if components.path.hasSuffix("/v1/feedback") {
            components.path = String(components.path.dropLast("/v1/feedback".count))
        }
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        components.path += "/v1/sponsor"
        components.query = nil
        components.fragment = nil
        return components.url ?? defaultSponsorEndpointURL
    }

    /// Endpoint for sponsor entitlement configuration, redemption, and lease refresh over HTTPS.
    public static var sponsorEndpointURL: URL {
        let configured = configuredString("GoCoSponsorEndpoint") ?? configuredString("GOCO_SPONSOR_ENDPOINT")
        return validatedFeedbackEndpointURL(configured)
            ?? derivedSponsorEndpointURL(from: feedbackEndpointURL)
    }

    /// Default Ed25519 public key (raw 32-byte key in base64url) matching the production
    /// `goco-feedback` Worker signing key. Overridable via `GOCO_SPONSOR_PUBLIC_KEY`.
    public static let defaultSponsorPublicKey = "jBQtOeSlpXvyhTeM6RoBXjYFjkjrVBfpmnXRdh8Muyw"

    /// Ed25519 public key (raw 32-byte key in base64url, base64, or 64-hex) used to verify
    /// signed sponsor lease tokens and cloud config tokens.
    public static var sponsorPublicKey: String? {
        if let raw = configuredString("GOCO_SPONSOR_PUBLIC_KEY") ?? configuredString("GoCoSponsorPublicKey"),
           !raw.contains("$(") {
            return raw
        }
        return defaultSponsorPublicKey
    }

    /// Optional build-time HMAC signing secret for feedback requests.
    public static var feedbackSigningSecret: String? {
        guard let raw = configuredString("GoCoFeedbackSigningSecret"),
              !raw.contains("$(") else {
            return nil
        }
        return raw
    }

    /// Optional build-time HMAC signing secret for telemetry requests; falls back to feedbackSigningSecret.
    public static var telemetrySigningSecret: String? {
        if let raw = configuredString("GoCoTelemetrySigningSecret"),
           !raw.contains("$(") {
            return raw
        }
        return feedbackSigningSecret
    }

    private static func configuredString(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
