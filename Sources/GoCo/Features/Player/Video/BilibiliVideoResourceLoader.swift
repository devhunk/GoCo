#if os(iOS)
import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Injects Bilibili's CDN headers (Referer, User-Agent, Cookie) into AVPlayer's
/// media requests. AVURLAsset cannot set request headers itself, so the asset
/// points at a private scheme and this loader re-issues every byte-range
/// request through URLSession with the headers attached.
final class BilibiliVideoResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private static let scheme = "goco-bilibili-stream"
    private static let queueKey = DispatchSpecificKey<ObjectIdentifier>()

    private let remoteURL: URL
    private let headers: [String: String]
    private let queue: DispatchQueue
    private var tasks: [ObjectIdentifier: BilibiliVideoStreamTask] = [:]

    init(remoteURL: URL, headers: [String: String]) {
        self.remoteURL = remoteURL
        self.headers = headers
        let queue = DispatchQueue(label: "com.iodevo.goco.bilibili.video.resourceLoader")
        queue.setSpecific(key: Self.queueKey, value: ObjectIdentifier(queue))
        self.queue = queue
        super.init()
    }

    deinit {
        let activeTasks = Array(tasks.values)
        tasks.removeAll()
        for task in activeTasks { task.cancel() }
    }

    /// An AVURLAsset that asks this loader for its bytes. The loader has to
    /// outlive the asset, so callers keep it and `cancel()` it on teardown.
    func makeAsset() -> AVURLAsset? {
        guard let scheme = remoteURL.scheme?.lowercased(), scheme == "https" || scheme == "http",
              var components = URLComponents(url: remoteURL, resolvingAgainstBaseURL: true) else {
            return nil
        }
        components.scheme = Self.scheme
        guard let url = components.url else { return nil }
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    func cancel() {
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(queue) {
            cancelOnQueue()
        } else {
            queue.async { [weak self] in
                self?.cancelOnQueue()
            }
        }
    }

    private func cancelOnQueue() {
        let activeTasks = Array(tasks.values)
        tasks.removeAll()
        for task in activeTasks { task.cancel() }
    }

    // MARK: AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let key = ObjectIdentifier(loadingRequest)
        let task = BilibiliVideoStreamTask(
            loadingRequest: loadingRequest,
            remoteURL: remoteURL,
            headers: headers,
            queue: queue,
            queueKey: Self.queueKey
        ) { [weak self] in
            self?.tasks.removeValue(forKey: key)
        }
        tasks[key] = task
        task.start()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let key = ObjectIdentifier(loadingRequest)
        let task = tasks.removeValue(forKey: key)
        task?.cancel()
    }
}

/// One URLSession byte-range fetch feeding one AVAssetResourceLoadingRequest.
/// All mutable state and delegate callbacks run on the loader's serial queue.
private final class BilibiliVideoStreamTask: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let loadingRequest: AVAssetResourceLoadingRequest
    private let headers: [String: String]
    private let request: URLRequest
    private let queue: DispatchQueue
    private let queueKey: DispatchSpecificKey<ObjectIdentifier>
    private var completion: (() -> Void)?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var isFinished = false
    /// Bytes to deliver for a bounded request; nil means "to the end".
    private var expectedLength: Int64?
    private var delivered: Int64 = 0

    init(
        loadingRequest: AVAssetResourceLoadingRequest,
        remoteURL: URL,
        headers: [String: String],
        queue: DispatchQueue,
        queueKey: DispatchSpecificKey<ObjectIdentifier>,
        completion: @escaping () -> Void
    ) {
        self.loadingRequest = loadingRequest
        self.headers = headers
        self.queue = queue
        self.queueKey = queueKey
        self.completion = completion
        var request = URLRequest(url: remoteURL)
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let dataRequest = loadingRequest.dataRequest {
            let offset = dataRequest.requestedOffset
            if dataRequest.requestsAllDataToEndOfResource {
                request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            } else {
                let length = Int64(dataRequest.requestedLength)
                if length > 0 {
                    request.setValue("bytes=\(offset)-\(offset + length - 1)", forHTTPHeaderField: "Range")
                    expectedLength = length
                } else {
                    request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
                }
            }
        } else {
            // Content-information-only request: a tiny range is enough for the
            // CDN to report the full length in Content-Range.
            request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        }
        self.request = request
        super.init()
    }

    private func performOnQueue(_ work: @escaping @Sendable () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) == ObjectIdentifier(queue) {
            work()
        } else {
            queue.async(execute: work)
        }
    }

    func start() {
        performOnQueue {
            guard !self.isFinished else { return }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            let delegateQueue = OperationQueue()
            delegateQueue.name = "goco.bilibili.video.stream"
            delegateQueue.maxConcurrentOperationCount = 1
            delegateQueue.underlyingQueue = self.queue
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
            self.session = session
            let task = session.dataTask(with: self.request)
            self.task = task
            task.resume()
        }
    }

    /// Called when AVPlayer drops the request: it expects no `finishLoading`.
    func cancel() {
        performOnQueue {
            guard !self.isFinished else { return }
            self.isFinished = true
            let activeTask = self.task
            let activeSession = self.session
            self.task = nil
            self.session = nil
            activeTask?.cancel()
            activeSession?.invalidateAndCancel()
            let handler = self.completion
            self.completion = nil
            handler?()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard !isFinished else {
            completionHandler(.cancel)
            return
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            completionHandler(.cancel)
            fail(BilibiliVideoResourceError.httpStatus(http.statusCode))
            return
        }
        fillContentInformation(from: response)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !isFinished, let dataRequest = loadingRequest.dataRequest else { return }
        if let expectedLength {
            let remaining = expectedLength - delivered
            guard remaining > 0 else {
                finish()
                return
            }
            let chunk = data.prefix(Int(min(Int64(data.count), remaining)))
            dataRequest.respond(with: chunk)
            delivered += Int64(chunk.count)
            if delivered >= expectedLength { finish() }
        } else {
            dataRequest.respond(with: data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var redirected = request
        for (name, value) in headers {
            redirected.setValue(value, forHTTPHeaderField: name)
        }
        completionHandler(redirected)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !isFinished else { return }
        if let error {
            if (error as? URLError)?.code == .cancelled {
                isFinished = true
                let activeSession = self.session
                self.task = nil
                self.session = nil
                activeSession?.invalidateAndCancel()
                let handler = completion
                completion = nil
                handler?()
                return
            }
            fail(error)
        } else {
            finish()
        }
    }

    private func fillContentInformation(from response: URLResponse) {
        guard let information = loadingRequest.contentInformationRequest else { return }
        information.contentType = Self.contentType(for: response.mimeType)
        if let total = Self.totalLength(of: response) {
            information.contentLength = total
        }
        information.isByteRangeAccessSupported = true
    }

    private static func contentType(for mimeType: String?) -> String {
        let mime = (mimeType ?? "").lowercased()
        if mime.hasPrefix("video/") { return "public.mpeg-4" }
        if mime.hasPrefix("audio/") { return "public.mpeg-4-audio" }
        if let uti = UTType(mimeType: mime)?.identifier { return uti }
        return "public.data"
    }

    private static func totalLength(of response: URLResponse) -> Int64? {
        guard let http = response as? HTTPURLResponse else {
            return response.expectedContentLength > 0 ? response.expectedContentLength : nil
        }
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let total = range.split(separator: "/").last,
           let value = Int64(total) {
            return value
        }
        return http.expectedContentLength > 0 ? http.expectedContentLength : nil
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        let activeTask = task
        let activeSession = session
        task = nil
        session = nil
        loadingRequest.finishLoading()
        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
        let handler = completion
        completion = nil
        handler?()
    }

    private func fail(_ error: Error) {
        guard !isFinished else { return }
        isFinished = true
        let activeTask = task
        let activeSession = session
        task = nil
        session = nil
        loadingRequest.finishLoading(with: error)
        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
        let handler = completion
        completion = nil
        handler?()
    }
}

enum BilibiliVideoResourceError: LocalizedError {
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code): return "视频流请求失败（HTTP \(code)）"
        }
    }
}
#endif
