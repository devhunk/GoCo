import CryptoKit
import Darwin
import Foundation

/// Local temporary audio cache for Bilibili DASH streams.
///
/// Bilibili CDN audio URLs require `Referer: https://www.bilibili.com/` and a
/// desktop `User-Agent`, which `AVPlayer` and watch background downloads do
/// not reliably attach. Caching the stream locally lets iPhone playback,
/// Watch transfer preprocessing, and Watch standalone playback share one
/// validated `file://` URL contract.
public enum BilibiliAudio {
    public static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("GoCo-Bilibili-Audio", isDirectory: true)

    private static let allowedExtensions: Set<String> = ["m4a", "flac", "mp4"]
    private static let maxCachedFiles = 10

    private static let allowedCookieDomains: [String] = [
        "bilibili.com",
        "bilivideo.com",
        "bilivideo.cn",
        "hdslb.com",
        "acgvideo.com",
    ]

    private final class MediaRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(BilibiliAudio.sanitizedRedirect(request))
        }
    }

    private static let redirectDelegate = MediaRedirectDelegate()

    private static let session: URLSession = {
        let configuration = GoCoURLSession.makeEphemeralConfiguration(requestTimeout: 20, resourceTimeout: 120)
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 120
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: redirectDelegate, delegateQueue: nil)
    }()

    /// Only official HTTPS Bilibili media hosts may receive cookies.
    /// Third-party, plaintext HTTP, IP-literal, and PCDN hosts never do.
    public static func allowsCookies(for url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              var host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty else {
            return false
        }
        if host.hasPrefix("[") && host.hasSuffix("]"), host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return false }

        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 || inet_aton(host, &ipv4) == 1 {
            return false
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            return false
        }

        if host.hasPrefix("mcdn.") || host.contains(".mcdn.")
            || host.hasPrefix("pcdn.") || host.contains(".pcdn.")
            || host == "szbdyd.com" || host.hasSuffix(".szbdyd.com") {
            return false
        }
        return allowedCookieDomains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    public static func sanitizedRedirect(_ request: URLRequest) -> URLRequest {
        var next = request
        if let target = next.url, !allowsCookies(for: target) {
            next.setValue(nil, forHTTPHeaderField: "Cookie")
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return next
    }

    static func makeRequest(url: URL, userAgent: String, cookieHeader: String?) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let cookieHeader, !cookieHeader.isEmpty, allowsCookies(for: url) {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        return request
    }

    public static func localURL(_ url: URL) -> URL? {
        func isDigest(_ name: String) -> Bool {
            name.utf8.count == 64 && name.allSatisfy { $0.isASCII && $0.isHexDigit }
        }
        guard url.isFileURL, url.host?.isEmpty != false, url.query == nil, url.fragment == nil else {
            return nil
        }
        let file = url.standardizedFileURL
        let parent = file.deletingLastPathComponent()
        let stem = file.deletingPathExtension().lastPathComponent
        let ext = file.pathExtension.lowercased()
        guard allowedExtensions.contains(ext),
              isDigest(stem),
              parent.path == directory.standardizedFileURL.path,
              file.resolvingSymlinksInPath().deletingLastPathComponent().path == directory.resolvingSymlinksInPath().path,
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) > 0 else {
            return nil
        }
        return file
    }

    public static func downloadToCache(
        urls: [URL],
        cacheKey: String,
        ext: String,
        userAgent: String,
        cookieHeader: String?
    ) async throws -> URL {
        let safeExt = allowedExtensions.contains(ext.lowercased()) ? ext.lowercased() : "m4a"
        let identity = digest(cacheKey)
        let files = FileManager.default
        let candidate = directory.appendingPathComponent(identity).appendingPathExtension(safeExt)
        if let cached = localURL(candidate) {
            try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: cached.path)
            return cached
        }

        var lastError: Error?
        for url in urls {
            try Task.checkCancellation()
            guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else {
                continue
            }
            let request = makeRequest(url: url, userAgent: userAgent, cookieHeader: cookieHeader)
            do {
                let (downloaded, response) = try await session.download(for: request)
                defer { try? files.removeItem(at: downloaded) }
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    throw ProviderRequestError.httpStatus(status, "")
                }
                let size = (try? downloaded.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size > 0 else { throw BilibiliError.invalidResponse }

                try files.createDirectory(at: directory, withIntermediateDirectories: true)
                let final = directory.appendingPathComponent(identity).appendingPathExtension(safeExt)
                do {
                    try files.moveItem(at: downloaded, to: final)
                } catch {
                    guard let existing = localURL(final) else { throw error }
                    return existing
                }
                prune(keeping: final)
                return final
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError ?? BilibiliError.notPlayable
    }

    public static func clearCache() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func prune(keeping current: URL) {
        let files = FileManager.default
        let urls = (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let others = urls.compactMap { url -> (URL, Date)? in
            guard url != current, localURL(url) != nil,
                  let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
                return nil
            }
            return (url, date)
        }.sorted { $0.1 > $1.1 }
        for (url, _) in others.dropFirst(max(0, maxCachedFiles - 1)) {
            try? files.removeItem(at: url)
        }
    }
}
