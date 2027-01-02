import Foundation
import ImageIO

/// Only the watch's offline store can supply a local file. A URL in track
/// metadata may refer to the iPhone's sandbox, even after a successful transfer.
public struct WatchArtworkRequest: Equatable, Sendable {
    public let remoteURL: URL?
    private let storedFile: URL?
    private let maxPixelSize: Int

    public init(track: Track, storedFile: URL? = nil, maxPixelSize: Int) {
        self.storedFile = storedFile
        self.maxPixelSize = maxPixelSize
        remoteURL = Self.remoteURL(track.album.picUrl, pixels: maxPixelSize)
            ?? Self.remoteURL(track.platformSong?.coverURL?.absoluteString, pixels: maxPixelSize)
    }

    public init(urlString: String?, storedFile: URL? = nil, maxPixelSize: Int) {
        self.storedFile = storedFile
        self.maxPixelSize = maxPixelSize
        remoteURL = Self.remoteURL(urlString, pixels: maxPixelSize)
    }

    private static func remoteURL(_ raw: String?, pixels: Int) -> URL? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              var parts = URLComponents(string: value.hasPrefix("//") ? "https:" + value : value),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        parts.scheme = "https"
        guard let url = parts.url else { return nil }
        // Appending NetEase's param to other providers can invalidate signed URLs.
        if host.hasSuffix(".music.126.net") || host.hasSuffix(".music.163.com") {
            return url.absoluteString.resizedImageURL(pixels)?.imageSourceURL
        }
        return url.imageSourceURL
    }

    public func image(session: URLSession = GoCoURLSession.sharedForeground) async -> CGImage? {
        guard !Task.isCancelled, maxPixelSize > 0 else { return nil }
        if let storedFile, storedFile.isFileURL,
           let source = CGImageSourceCreateWithURL(storedFile as CFURL, nil),
           let image = thumbnail(source) {
            return image
        }
        guard !Task.isCancelled, let remoteURL else { return nil }
        do {
            let (data, response) = try await session.data(from: remoteURL)
            guard !Task.isCancelled else { return nil }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = thumbnail(source) else {
                GoCoRunLog.debug(.watch, "封面无效 host=\(remoteURL.host ?? "") status=\(status) bytes=\(data.count)")
                return nil
            }
            return image
        } catch {
            if !Task.isCancelled {
                GoCoRunLog.debug(.watch, "封面请求失败 host=\(remoteURL.host ?? "") code=\((error as NSError).code)")
            }
            return nil
        }
    }

    private func thumbnail(_ source: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary)
    }
}
