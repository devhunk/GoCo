#if canImport(JavaScriptCore)
import AVFoundation
import CryptoKit
import Foundation

public enum QMCAudio {
    public static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GoCo-QMC-Audio", isDirectory: true)
    private static let encryptedExtensions: Set<String> = [
        "mflac", "mflac0", "mflac1", "mgg", "mgg0", "mgg1", "mggl", "mmp4", "qmcflac", "qmcogg"
    ]
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    public enum Failure: LocalizedError {
        case noKey, invalidAudio, unreadable(String), unsupportedTransfer(String)

        public var errorDescription: String? {
            switch self {
            case .noKey: "QMC 音频缺少解密密钥"
            case .invalidAudio: "QMC 解密后没有识别到音频，请检查密钥和文件"
            case .unreadable(let format): "QMC 解密后的 \(format) 音频损坏或当前系统无法解码"
            case .unsupportedTransfer(let format): "手表不支持原样传输 \(format)，请改用 AAC 转码"
            }
        }
    }

    static func looksEncrypted(_ url: URL) -> Bool {
        encryptedExtensions.contains(url.pathExtension.lowercased())
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func folder(pluginID: String) -> URL {
        directory.appendingPathComponent(digest(pluginID), isDirectory: true)
    }

    static func clear(pluginID: String) {
        try? FileManager.default.removeItem(at: folder(pluginID: pluginID))
    }

    static func localURL(_ url: URL) -> URL? {
        func isDigest(_ name: String) -> Bool {
            name.utf8.count == 64 && name.allSatisfy { $0.isASCII && $0.isHexDigit }
        }
        guard url.isFileURL, url.host?.isEmpty != false, url.query == nil, url.fragment == nil else { return nil }
        let file = url.standardizedFileURL
        let parent = file.deletingLastPathComponent()
        guard isDigest(parent.lastPathComponent), isDigest(file.deletingPathExtension().lastPathComponent),
              parent.deletingLastPathComponent().path == directory.standardizedFileURL.path,
              file.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().path == directory.resolvingSymlinksInPath().path,
              AudioContainer(rawValue: file.pathExtension) != nil,
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) > 0 else { return nil }
        return file
    }

    static func playable(_ url: URL, ekey: String?, pluginID: String) async throws -> URL {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else {
            throw Failure.invalidAudio
        }
        let files = FileManager.default
        let destination = folder(pluginID: pluginID)
        let identity = digest(url.absoluteString + "\0" + (ekey ?? ""))
        for container in AudioContainer.allCases {
            let candidate = destination.appendingPathComponent(identity).appendingPathExtension(container.fileExtension)
            if let cached = localURL(candidate) {
                try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: cached.path)
                return cached
            }
        }

        var request = URLRequest(url: url)
        if let host = url.host?.lowercased(), host == "qq.com" || host.hasSuffix(".qq.com") {
            request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            request.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
        }
        let (download, response) = try await session.download(for: request)
        defer { try? files.removeItem(at: download) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ProviderRequestError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? 0, "")
        }
        return try publish(download, remote: url, ekey: ekey, pluginID: pluginID)
    }

    static func publish(_ download: URL, remote: URL, ekey: String?, pluginID: String) throws -> URL {
        try Task.checkCancellation()
        let files = FileManager.default
        let destination = folder(pluginID: pluginID)
        let identity = digest(remote.absoluteString + "\0" + (ekey ?? ""))
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        let staging = destination.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: staging) }
        let container = try decryptFile(download, to: staging, ekey: ekey)
        let ext = container.fileExtension
        let typed = staging.appendingPathExtension(ext)
        try files.moveItem(at: staging, to: typed)
        defer { try? files.removeItem(at: typed) }
        guard let audio = try? AVAudioFile(forReading: typed), audio.length > 0 else {
            throw Failure.unreadable(ext.uppercased())
        }
        try Task.checkCancellation()
        let final = destination.appendingPathComponent(identity).appendingPathExtension(ext)
        do { try files.moveItem(at: typed, to: final) }
        catch { guard localURL(final) != nil else { throw error } }
        prune(destination, keeping: final)
        return final
    }

    static func decryptFile(_ source: URL, to destination: URL, ekey: String?) throws -> AudioContainer {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard let size = Int(exactly: try input.seekToEnd()), size > 0 else { throw Failure.invalidAudio }
        try input.seek(toOffset: UInt64(max(0, size - 8192)))
        let tail = try input.readToEnd() ?? Data()
        let embedded = QMCDecryptor.embeddedKey(tail: [UInt8](tail), fileSize: size)
        let audioSize = embedded?.audioSize ?? size
        let key = ekey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let resolved = key.isEmpty ? embedded?.ekey : key else { throw Failure.noKey }
        let decryptor = try QMCDecryptor(ekey: resolved)
        try input.seek(toOffset: 0)
        try Data().write(to: destination, options: .withoutOverwriting)
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: destination) } }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var offset = 0
        while offset < audioSize {
            try Task.checkCancellation()
            guard let data = try input.read(upToCount: min(1 << 20, audioSize - offset)), !data.isEmpty else {
                throw Failure.invalidAudio
            }
            let plain = decryptor.decrypt(data, offset: offset)
            if offset == 0, AudioContainer.sniff(Data(plain.prefix(64))) == nil { throw Failure.invalidAudio }
            try output.write(contentsOf: plain)
            offset += plain.count
        }
        let header = try AudioContainer.audioHeader(from: destination)
        guard let container = AudioContainer.sniff(header) else { throw Failure.invalidAudio }
        complete = true
        return container
    }

    private static func prune(_ directory: URL, keeping current: URL) {
        let files = FileManager.default
        let urls = (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let others = urls.compactMap { url -> (URL, Date)? in
            guard url != current, localURL(url) != nil,
                  let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
            return (url, date)
        }.sorted { $0.1 > $1.1 }
        for (url, _) in others.dropFirst(2) { try? files.removeItem(at: url) }
    }
}
#endif
