import Foundation

/// URLSession failures that mean the network is unusable right now, as
/// opposed to a server that answered and refused.
 public enum ConnectivityFailure {
    /// Optional host-registered error unwrapper (e.g. for streaming player error wrappers on iOS).
    public static var customUnwrapper: (@Sendable (Error) -> Error?)?

    /// The network error inside wrapper errors.
    public static func unwrapped(_ error: Error) -> Error {
        if let inner = customUnwrapper?(error) { return unwrapped(inner) }
        return error
    }

    public static func matches(_ error: Error) -> Bool {
        var value = Self.unwrapped(error) as NSError
        for _ in 0..<4 {
            if value.domain == NSURLErrorDomain,
               [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
                NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed,
                NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff].contains(value.code) { return true }
            guard let underlying = value.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            value = underlying
        }
        return false
    }
}
