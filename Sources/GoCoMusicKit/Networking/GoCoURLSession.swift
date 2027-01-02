import Foundation

/// Centralized `URLSessionConfiguration` helpers for GoCo networking.
///
/// On watchOS (especially watchOS 11+ routing through the paired iPhone
/// Bluetooth Companion Proxy or waking Wi-Fi/Cellular on demand), an ephemeral
/// session with `waitsForConnectivity = false` frequently fails immediately
/// with `NSURLErrorNotConnectedToInternet` (-1009). Using a cacheless
/// `.default` configuration with `waitsForConnectivity = true`, explicit path
/// allowances, and a bounded `timeoutIntervalForResource` lets watchOS bring up
/// the companion proxy or direct Wi-Fi/LTE path without hanging indefinitely.
public enum GoCoURLSession {
    public static let defaultWatchResourceTimeout: TimeInterval = 30

    private static let defaultProtocolClassNames: Set<String> = Set(
        (URLSessionConfiguration.default.protocolClasses ?? []).map { NSStringFromClass($0) }
    )

    /// Creates a privacy-isolated foreground configuration for API and feedback calls.
    ///
    /// - On watchOS (or when `forceWatchOSPolicy` is `true` in unit tests): starts from
    ///   `.default` (for watchOS companion proxy connection-pool reuse) with disk cache,
    ///   cookie storage, and credential storage disabled, then applies watch connectivity flags.
    /// - On iOS/macOS: preserves `.ephemeral` behavior.
    public static func makeEphemeralConfiguration(
        requestTimeout: TimeInterval = 20,
        resourceTimeout: TimeInterval = defaultWatchResourceTimeout,
        forceWatchOSPolicy: Bool = false
    ) -> URLSessionConfiguration {
        let useWatchOSPolicy: Bool
        #if os(watchOS)
        useWatchOSPolicy = true
        #else
        useWatchOSPolicy = forceWatchOSPolicy
        #endif

        let configuration: URLSessionConfiguration
        if useWatchOSPolicy {
            configuration = URLSessionConfiguration.default
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.httpCookieAcceptPolicy = .never
        } else {
            configuration = URLSessionConfiguration.ephemeral
        }

        configuration.timeoutIntervalForRequest = requestTimeout
        if useWatchOSPolicy {
            applyWatchConnectivityPolicy(
                to: configuration,
                resourceTimeout: resourceTimeout,
                forceWatchOSPolicy: true
            )
        }
        return configuration
    }

    /// Applies watchOS companion-proxy and radio-wakeup settings to an existing
    /// configuration. Leaves custom-protocol test stubs non-waiting so offline
    /// unit tests fail immediately.
    public static func applyWatchConnectivityPolicy(
        to configuration: URLSessionConfiguration,
        resourceTimeout: TimeInterval = defaultWatchResourceTimeout,
        forceWatchOSPolicy: Bool = false
    ) {
        let useWatchOSPolicy: Bool
        #if os(watchOS)
        useWatchOSPolicy = true
        #else
        useWatchOSPolicy = forceWatchOSPolicy
        #endif
        guard useWatchOSPolicy else { return }

        configuration.allowsCellularAccess = true
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true

        if !hasCustomProtocolClasses(configuration) {
            configuration.waitsForConnectivity = true
        }
        if resourceTimeout > 0 {
            let current = configuration.timeoutIntervalForResource
            if current <= 0 || current > resourceTimeout {
                configuration.timeoutIntervalForResource = resourceTimeout
            }
        }
    }

    /// Shared foreground session for unauthenticated utility fetches (artwork, lyrics)
    /// that must respect watchOS connectivity wakeup instead of `URLSession.shared`.
    public static let sharedForeground: URLSession = {
        let configuration = makeEphemeralConfiguration(
            requestTimeout: 20,
            resourceTimeout: defaultWatchResourceTimeout
        )
        return URLSession(configuration: configuration)
    }()

    static func hasCustomProtocolClasses(_ configuration: URLSessionConfiguration) -> Bool {
        guard let classes = configuration.protocolClasses, !classes.isEmpty else {
            return false
        }
        return classes.contains { !defaultProtocolClassNames.contains(NSStringFromClass($0)) }
    }
}
