#if canImport(JavaScriptCore)
import AVFoundation
import CryptoKit
import Foundation

public enum QMCAudio {
    public static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GoCo-QMC-Audio", isDirectory: true)
    static let maxDownloadBytes: Int64 = 128 * 1024 * 1024
    private static let allowedSchemes: Set<String> = ["http", "https"]
    private static let encryptedExtensions: Set<String> = [
        "mflac", "mflac0", "mflac1", "mgg", "mgg0", "mgg1", "mggl", "mmp4", "qmcflac", "qmcogg"
    ]
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        return URLSession(
            configuration: configuration,
            delegate: ExternalURLGuard.RedirectDelegate(allowedSchemes: allowedSchemes),
            delegateQueue: nil
        )
    }()

    public enum Failure: LocalizedError {
        case noKey, invalidAudio, unreadable(String), unsupportedTransfer(String)

        public var errorDescription: String? {
            switch self {
            case .noKey: "QMC 音频缺少解密密钥"
            case .invalidAudio: "QMC 解密后没有识别到音频，请检查密钥和文件"
            case .unreadable(let format): "解密后的 \(format) 音频已损坏或当前系统无法解码"
            case .unsupportedTransfer(let format): "Apple Watch 不支持原文件传输 \(format)，请改用 AAC 转码"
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
        try await playable(url, ekey: ekey, pluginID: pluginID, session: session, maxDownloadBytes: maxDownloadBytes)
    }

    static func playable(
        _ url: URL,
        ekey: String?,
        pluginID: String,
        session: URLSession,
        maxDownloadBytes: Int64 = maxDownloadBytes
    ) async throws -> URL {
        guard ExternalURLGuard.isAllowed(url, allowedSchemes: allowedSchemes) else {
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
        if let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
           host == "qq.com" || host.hasSuffix(".qq.com") {
            request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            request.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
        }
        let (download, _) = try await streamDownload(
            request: request,
            session: session,
            maxBytes: maxDownloadBytes
        )
        defer { try? files.removeItem(at: download) }
        return try publish(download, remote: url, ekey: ekey, pluginID: pluginID)
    }

    static func streamDownload(
        request: URLRequest,
        session: URLSession,
        maxBytes: Int64
    ) async throws -> (URL, HTTPURLResponse) {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("goco-qmc-dl-\(UUID().uuidString)")
        let delegate = StreamingDownloadDelegate(
            destinationURL: tempURL,
            maxBytes: maxBytes,
            allowedSchemes: allowedSchemes
        )
        let task = session.dataTask(with: request)
        task.delegate = delegate
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    delegate.cancel(task: task)
                    continuation.resume(throwing: CancellationError())
                    return
                }
                delegate.start(task: task, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel(task: task)
        }
    }

    private final class StreamingDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let destinationURL: URL
        private let maxBytes: Int64
        private let allowedSchemes: Set<String>
        private var fileHandle: FileHandle?
        private var httpResponse: HTTPURLResponse?
        private var receivedBytes: Int64 = 0
        private var blockedRedirect = false
        private var terminalError: Error?
        private var terminalResult: Result<(URL, HTTPURLResponse), Error>?
        private var continuation: CheckedContinuation<(URL, HTTPURLResponse), Error>?
        private var finished = false

        init(destinationURL: URL, maxBytes: Int64, allowedSchemes: Set<String>) {
            self.destinationURL = destinationURL
            self.maxBytes = maxBytes
            self.allowedSchemes = allowedSchemes
        }

        func start(task: URLSessionDataTask, continuation: CheckedContinuation<(URL, HTTPURLResponse), Error>) {
            let immediate: Result<(URL, HTTPURLResponse), Error>? = lock.withLock {
                if finished {
                    return terminalResult ?? .failure(terminalError ?? CancellationError())
                }
                self.continuation = continuation
                return nil
            }
            if let immediate {
                continuation.resume(with: immediate)
                return
            }
            task.resume()
        }

        func cancel(task: URLSessionDataTask) {
            let (cont, handle, shouldCancel): (CheckedContinuation<(URL, HTTPURLResponse), Error>?, FileHandle?, Bool) = lock.withLock {
                guard !finished else { return (nil, nil, false) }
                finished = true
                terminalError = CancellationError()
                terminalResult = .failure(CancellationError())
                let cont = continuation
                continuation = nil
                let current = fileHandle
                fileHandle = nil
                return (cont, current, true)
            }
            if shouldCancel {
                task.cancel()
            }
            try? handle?.close()
            try? FileManager.default.removeItem(at: destinationURL)
            cont?.resume(throwing: CancellationError())
        }

        func cancelAndCleanup() {
            let (cont, handle): (CheckedContinuation<(URL, HTTPURLResponse), Error>?, FileHandle?) = lock.withLock {
                guard !finished else { return (nil, nil) }
                finished = true
                terminalError = CancellationError()
                terminalResult = .failure(CancellationError())
                let cont = continuation
                continuation = nil
                let current = fileHandle
                fileHandle = nil
                return (cont, current)
            }
            try? handle?.close()
            try? FileManager.default.removeItem(at: destinationURL)
            cont?.resume(throwing: CancellationError())
        }

        private func fail(_ error: Error, task: URLSessionTask) {
            let shouldCancel = lock.withLock { () -> Bool in
                if terminalError == nil { terminalError = error }
                return !finished
            }
            if shouldCancel { task.cancel() }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            let origin = response.url ?? task.currentRequest?.url ?? task.originalRequest?.url
            let next = ExternalURLGuard.sanitizedRedirect(
                originalURL: origin,
                newRequest: request,
                allowedSchemes: allowedSchemes
            )
            if next == nil {
                lock.withLock {
                    blockedRedirect = true
                    if terminalError == nil { terminalError = Failure.invalidAudio }
                }
                completionHandler(nil)
                task.cancel()
                return
            }
            completionHandler(next)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                fail(ProviderRequestError.httpStatus(0, ""), task: dataTask)
                completionHandler(.cancel)
                return
            }
            let wasBlocked = lock.withLock { blockedRedirect }
            if wasBlocked {
                fail(Failure.invalidAudio, task: dataTask)
                completionHandler(.cancel)
                return
            }
            guard http.statusCode == 200 else {
                fail(ProviderRequestError.httpStatus(http.statusCode, ""), task: dataTask)
                completionHandler(.cancel)
                return
            }
            guard let finalURL = http.url, ExternalURLGuard.isAllowed(finalURL, allowedSchemes: allowedSchemes) else {
                fail(Failure.invalidAudio, task: dataTask)
                completionHandler(.cancel)
                return
            }
            if http.expectedContentLength > 0, http.expectedContentLength > maxBytes {
                fail(Failure.invalidAudio, task: dataTask)
                completionHandler(.cancel)
                return
            }
            do {
                try Data().write(to: destinationURL, options: .withoutOverwriting)
                let handle = try FileHandle(forWritingTo: destinationURL)
                lock.withLock {
                    httpResponse = http
                    fileHandle = handle
                }
                completionHandler(.allow)
            } catch {
                fail(error, task: dataTask)
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !data.isEmpty else { return }
            let state: (handle: FileHandle?, exceeded: Bool) = lock.withLock {
                if terminalError != nil { return (nil, false) }
                let nextCount = receivedBytes + Int64(data.count)
                if nextCount > maxBytes {
                    terminalError = Failure.invalidAudio
                    return (nil, true)
                }
                receivedBytes = nextCount
                return (fileHandle, false)
            }
            if state.exceeded {
                dataTask.cancel()
                return
            }
            guard let handle = state.handle else { return }
            do {
                try handle.write(contentsOf: data)
            } catch {
                fail(error, task: dataTask)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let outcome: (
                continuation: CheckedContinuation<(URL, HTTPURLResponse), Error>?,
                handle: FileHandle?,
                result: Result<(URL, HTTPURLResponse), Error>
            ) = lock.withLock {
                guard !finished else { return (nil, nil, .failure(CancellationError())) }
                finished = true
                let cont = continuation
                continuation = nil
                let handle = fileHandle
                fileHandle = nil
                if let terminalError {
                    terminalResult = .failure(terminalError)
                    return (cont, handle, .failure(terminalError))
                }
                if let error {
                    terminalResult = .failure(error)
                    return (cont, handle, .failure(error))
                }
                guard let httpResponse, receivedBytes > 0 else {
                    return (cont, handle, .failure(Failure.invalidAudio))
                }
                return (cont, handle, .success((destinationURL, httpResponse)))
            }
            try? outcome.handle?.close()
            if case .failure = outcome.result {
                try? FileManager.default.removeItem(at: destinationURL)
            }
            outcome.continuation?.resume(with: outcome.result)
        }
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
