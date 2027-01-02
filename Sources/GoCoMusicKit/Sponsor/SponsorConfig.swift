import Foundation
#if os(iOS)
import UIKit
#elseif os(watchOS)
import WatchKit
#endif

public enum SponsorConfig {
    public static var endpointURL: URL {
        GoCoIdentity.sponsorEndpointURL
    }

    public static var publicKey: String? {
        GoCoIdentity.sponsorPublicKey
    }

    public static let deviceIDHeader = "X-GoCo-Sponsor-Device-ID"
    public static let builtInPluginFeedHost = "plugins.iodevo.com"
    public static let clockRollbackToleranceSeconds: TimeInterval = 600
    public static let defaultRequestTimeout: TimeInterval = 20

    public static let keychainServiceSuffix = "sponsor"
    public static let keychainLocalDeviceAccount = "sponsor.device_secret.v1"
    public static let keychainSessionAccount = "sponsor.session.v1"
    public static let keychainTrialClaimedAccount = "sponsor.trial_claimed.v1"

    public static let cacheDirectoryName = "Sponsor"
    public static let cacheFileName = "state.json"

    public static func isBuiltInPluginFeedHost(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return host == builtInPluginFeedHost
    }

    @MainActor
    public static var currentDeviceName: String {
        #if os(iOS)
        let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? UIDevice.current.model : name
        #elseif os(watchOS)
        let name = WKInterfaceDevice.current().name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? WKInterfaceDevice.current().model : name
        #elseif os(macOS)
        let host = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return host.isEmpty ? ProcessInfo.processInfo.hostName : host
        #else
        return "GoCo Device"
        #endif
    }

    @MainActor
    public static var currentOSVersion: String {
        #if os(iOS)
        return "iOS \(UIDevice.current.systemVersion)"
        #elseif os(watchOS)
        return "watchOS \(WKInterfaceDevice.current().systemVersion)"
        #elseif os(macOS)
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        #else
        return ProcessInfo.processInfo.operatingSystemVersionString
        #endif
    }

    public static var currentAppVersion: String {
        let short = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch (short, build) {
        case let (s?, b?) where !s.isEmpty && !b.isEmpty && s != b:
            return "\(s) (\(b))"
        case let (s?, _) where !s.isEmpty:
            return s
        case let (_, b?) where !b.isEmpty:
            return b
        default:
            return "dev"
        }
    }
}
