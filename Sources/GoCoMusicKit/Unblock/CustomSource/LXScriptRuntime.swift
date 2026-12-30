#if canImport(JavaScriptCore)
import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import JavaScriptCore
import os.log
import Security

enum ExternalURLGuard {
    static let defaultAllowedSchemes: Set<String> = ["http", "https"]

    static func isAllowed(_ url: URL, allowedSchemes: Set<String> = defaultAllowedSchemes) -> Bool {
        guard let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme),
              let rawHost = url.host, !rawHost.isEmpty else {
            return false
        }
        return !isBlockedHost(rawHost)
    }

    static func isBlockedHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]"), host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        if let zoneIndex = host.firstIndex(of: "%") {
            host = String(host[..<zoneIndex])
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return true }
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        if host == "local" || host.hasSuffix(".local") { return true }

        if let octets = parseIPv4(host) {
            return isBlockedIPv4(octets)
        }
        if let bytes = parseIPv6(host) {
            return isBlockedIPv6(bytes)
        }
        return false
    }

    static func sanitizedRedirect(
        originalURL: URL?,
        newRequest: URLRequest,
        allowedSchemes: Set<String> = defaultAllowedSchemes
    ) -> URLRequest? {
        guard let targetURL = newRequest.url, isAllowed(targetURL, allowedSchemes: allowedSchemes) else {
            return nil
        }
        var redirected = newRequest
        let hostChanged = originalURL?.host?.lowercased() != targetURL.host?.lowercased()
        let schemeChanged = originalURL?.scheme?.lowercased() != targetURL.scheme?.lowercased()
        if hostChanged || schemeChanged {
            redirected.setValue(nil, forHTTPHeaderField: "Cookie")
            redirected.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return redirected
    }

    final class RedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let allowedSchemes: Set<String>

        init(allowedSchemes: Set<String> = ExternalURLGuard.defaultAllowedSchemes) {
            self.allowedSchemes = allowedSchemes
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
            completionHandler(next)
        }
    }

    private static func parseIPv4(_ host: String) -> (UInt8, UInt8, UInt8, UInt8)? {
        var addr = in_addr()
        if inet_pton(AF_INET, host, &addr) == 1 {
            return withUnsafeBytes(of: &addr) { ($0[0], $0[1], $0[2], $0[3]) }
        }
        var atonAddr = in_addr()
        if inet_aton(host, &atonAddr) == 1 {
            return withUnsafeBytes(of: &atonAddr) { ($0[0], $0[1], $0[2], $0[3]) }
        }
        return nil
    }

    private static func parseIPv6(_ host: String) -> [UInt8]? {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, host, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private static func isBlockedIPv4(_ o: (UInt8, UInt8, UInt8, UInt8)) -> Bool {
        if o.0 == 0 { return true }
        if o.0 == 10 { return true }
        if o.0 == 127 { return true }
        if o.0 == 169 && o.1 == 254 { return true }
        if o.0 == 172 && (16...31).contains(o.1) { return true }
        if o.0 == 192 && o.1 == 168 { return true }
        return false
    }

    private static func isBlockedIPv6(_ b: [UInt8]) -> Bool {
        guard b.count == 16 else { return true }
        if b[0..<15].allSatisfy({ $0 == 0 }) && (b[15] == 0 || b[15] == 1) { return true }
        if (b[0] & 0xfe) == 0xfc { return true }
        if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return true }
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {
            return isBlockedIPv4((b[12], b[13], b[14], b[15]))
        }
        return false
    }
}

/// Runs one imported LX Music custom-source script in its own JavaScript
/// context. The script only sees `globalThis.lx` from `LXHostPreload`; network
/// access goes through an ephemeral, cookie-free session owned here.
///
/// All JavaScript runs on `queue`, so the context is never touched from two
/// threads at once.
 public final class LXScriptRuntime: @unchecked Sendable {
    /// Platform code (`wy`, `tx`, `kg`, `kw`, `mg`) → the quality tokens the
    /// script declares for `musicUrl`.
     public typealias Capabilities = [String: [String]]

     public struct UpdateNotice: Sendable, Equatable {
         public let log: String
         public let url: URL?
    }

     public enum RuntimeError: LocalizedError {
        case unavailable
        case script(String)
        case initTimedOut
        case requestTimedOut
        case notLoaded

         public var errorDescription: String? {
            switch self {
            case .unavailable: return String(localized: "无法创建脚本运行环境")
            case .script(let message): return message
            case .initTimedOut: return String(localized: "脚本未在限定时间内完成初始化")
            case .requestTimedOut: return String(localized: "音源请求超时")
            case .notLoaded: return String(localized: "音源脚本未加载")
            }
        }
    }

     public static let initTimeout: TimeInterval = 12
     public static let callTimeout: TimeInterval = 12
    private static let log = Logger(subsystem: "com.iodevo.goco", category: "custom-source")
    private static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

     public let name: String
     public var onUpdateNotice: (@Sendable (UpdateNotice) -> Void)?

    private final class CancellationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        func cancel() {
            lock.withLock { cancelled = true }
        }

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }
    }

    private struct DrainedState {
        var initContinuation: CheckedContinuation<Capabilities, Error>?
        var calls: [CheckedContinuation<String, Error>] = []
        var workItems: [DispatchWorkItem] = []
        var tasks: [URLSessionTask] = []
    }

    private let queue = DispatchQueue(label: "com.iodevo.goco.custom-source")
    private let watchdogQueue = DispatchQueue(label: "com.iodevo.goco.custom-source.watchdog", qos: .utility)
    private let stateLock = NSLock()
    private let session: URLSession
    private let key = UUID().uuidString
    private var context: JSContext?
    private var initState: (id: UUID, continuation: CheckedContinuation<Capabilities, Error>)?
    private var initTimeoutWorkItem: DispatchWorkItem?
    private var calls: [String: CheckedContinuation<String, Error>] = [:]
    private var callTimeoutWorkItems: [String: DispatchWorkItem] = [:]
    private var tasks: [String: URLSessionTask] = [:]
    private var isLoaded = false
    private var isClosed = false

     public init(name: String) {
        self.name = name
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        session = URLSession(
            configuration: configuration,
            delegate: ExternalURLGuard.RedirectDelegate(allowedSchemes: ["http", "https"]),
            delegateQueue: nil
        )
    }

    deinit {
        session.invalidateAndCancel()
    }

    /// Evaluates the script and waits for its `inited` event.
     public func load(script: String, info: [String: String]) async throws -> Capabilities {
        let loadID = UUID()
        let cancelled = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Capabilities, Error>) in
                let timeoutItem = DispatchWorkItem { [weak self] in
                    self?.taintAndClose(matchingInitID: loadID, initError: RuntimeError.initTimedOut, callError: RuntimeError.notLoaded)
                }
                enum Registration {
                    case started
                    case notLoaded
                    case cancelled(DrainedState)
                }
                let registration: Registration = stateLock.withLock {
                    guard !isClosed else { return .notLoaded }
                    if cancelled.isCancelled {
                        return .cancelled(drainClosedLocked())
                    }
                    initState = (loadID, continuation)
                    initTimeoutWorkItem?.cancel()
                    initTimeoutWorkItem = timeoutItem
                    return .started
                }
                switch registration {
                case .notLoaded:
                    continuation.resume(throwing: RuntimeError.notLoaded)
                    return
                case .cancelled(let drained):
                    resumeDrained(drained, initError: RuntimeError.notLoaded, callError: RuntimeError.notLoaded)
                    continuation.resume(throwing: CancellationError())
                    queue.async { [weak self] in self?.context = nil }
                    return
                case .started:
                    break
                }
                watchdogQueue.asyncAfter(deadline: .now() + Self.initTimeout, execute: timeoutItem)
                queue.async { [self] in
                    let shouldRun = stateLock.withLock { !isClosed && initState?.id == loadID }
                    guard shouldRun else {
                        finishInit(.failure(RuntimeError.notLoaded), loadID: loadID)
                        return
                    }
                    guard let context = JSContext(virtualMachine: JSVirtualMachine()) else {
                        finishInit(.failure(RuntimeError.unavailable), loadID: loadID)
                        return
                    }
                    context.name = "GoCo custom source: \(name)"
                    context.exceptionHandler = { [name, weak context] _, exception in
                        // Keep it readable through `context.exception`, like the default handler.
                        context?.exception = exception
                        Self.log.error("script=\(name, privacy: .public) exception=\(exception?.toString() ?? "", privacy: .public)")
                    }
                    self.context = context
                    installHost(in: context)
                    context.evaluateScript(LXHostPreload.script)
                    context.objectForKeyedSubscript("__goco_setup__")?.call(withArguments: [key, info])
                    if let error = takeException(context) {
                        self.context = nil
                        finishInit(.failure(RuntimeError.script(String(localized: "无法初始化运行环境：\(error)"))), loadID: loadID)
                        return
                    }
                    context.evaluateScript(script)
                    if let error = takeException(context) {
                        self.context = nil
                        finishInit(.failure(RuntimeError.script(String(localized: "脚本错误：\(error)"))), loadID: loadID)
                        return
                    }
                    if isRuntimeClosed() {
                        self.context = nil
                    }
                }
            }
        } onCancel: {
            cancelled.cancel()
            taintAndClose(matchingInitID: loadID, initError: CancellationError(), callError: RuntimeError.notLoaded)
        }
    }

    /// Asks the script for a playable URL.
     public func musicURL(platform: String, quality: String, musicInfo: [String: Any]) async throws -> String {
        let id = UUID().uuidString
        let cancelled = CancellationFlag()
        let payload: [String: Any] = [
            "id": id, "source": platform, "action": "musicUrl",
            "info": ["type": quality, "musicInfo": musicInfo],
        ]
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                let timeoutItem = DispatchWorkItem { [weak self] in
                    self?.handleCallTimeout(id: id)
                }
                enum Registration {
                    case started
                    case notLoaded
                    case cancelled
                }
                let registration: Registration = stateLock.withLock {
                    guard isLoaded, !isClosed else { return .notLoaded }
                    if cancelled.isCancelled { return .cancelled }
                    calls[id] = continuation
                    callTimeoutWorkItems[id] = timeoutItem
                    return .started
                }
                switch registration {
                case .notLoaded:
                    continuation.resume(throwing: RuntimeError.notLoaded)
                    return
                case .cancelled:
                    continuation.resume(throwing: CancellationError())
                    return
                case .started:
                    break
                }
                watchdogQueue.asyncAfter(deadline: .now() + Self.callTimeout, execute: timeoutItem)
                queue.async { [self] in
                    let shouldRun = stateLock.withLock { !isClosed && calls[id] != nil }
                    guard shouldRun else {
                        finishCall(id, .failure(RuntimeError.notLoaded))
                        return
                    }
                    callJS("call", payload)
                }
            }
        } onCancel: {
            cancelled.cancel()
            finishCall(id, .failure(CancellationError()))
        }
    }

    /// Stops every request and releases the context.
     public func close() {
        let drained = stateLock.withLock { drainClosedLocked() }
        resumeDrained(drained, initError: RuntimeError.notLoaded, callError: RuntimeError.notLoaded)
        queue.async { [weak self] in
            self?.context = nil
        }
    }

    // MARK: - Continuation and lifecycle helpers

    private func isRuntimeClosed() -> Bool {
        stateLock.withLock { isClosed }
    }

    private func drainClosedLocked() -> DrainedState {
        isClosed = true
        isLoaded = false
        var drained = DrainedState()
        drained.initContinuation = initState?.continuation
        initState = nil
        if let item = initTimeoutWorkItem {
            drained.workItems.append(item)
            initTimeoutWorkItem = nil
        }
        drained.calls = Array(calls.values)
        calls.removeAll()
        drained.workItems.append(contentsOf: callTimeoutWorkItems.values)
        callTimeoutWorkItems.removeAll()
        drained.tasks = Array(tasks.values)
        tasks.removeAll()
        return drained
    }

    private func resumeDrained(_ drained: DrainedState, initError: Error, callError: Error) {
        drained.workItems.forEach { $0.cancel() }
        drained.tasks.forEach { $0.cancel() }
        drained.initContinuation?.resume(throwing: initError)
        drained.calls.forEach { $0.resume(throwing: callError) }
    }

    private func taintAndClose(matchingInitID loadID: UUID, initError: Error, callError: Error) {
        let drained: DrainedState? = stateLock.withLock {
            guard initState?.id == loadID else { return nil }
            return drainClosedLocked()
        }
        guard let drained else { return }
        resumeDrained(drained, initError: initError, callError: callError)
        queue.async { [weak self] in self?.context = nil }
    }

    private func handleCallTimeout(id: String) {
        let result: (timedOut: CheckedContinuation<String, Error>, drained: DrainedState)? = stateLock.withLock {
            guard let continuation = calls.removeValue(forKey: id) else { return nil }
            let item = callTimeoutWorkItems.removeValue(forKey: id)
            var drained = drainClosedLocked()
            if let item { drained.workItems.append(item) }
            return (continuation, drained)
        }
        guard let result else { return }
        resumeDrained(result.drained, initError: RuntimeError.notLoaded, callError: RuntimeError.notLoaded)
        result.timedOut.resume(throwing: RuntimeError.requestTimedOut)
        queue.async { [weak self] in self?.context = nil }
    }

    private func finishInit(_ result: Result<Capabilities, Error>, loadID: UUID? = nil) {
        var continuation: CheckedContinuation<Capabilities, Error>?
        var workItem: DispatchWorkItem?
        var shouldClearContext = false
        stateLock.withLock {
            guard let current = initState, loadID == nil || current.id == loadID else { return }
            initState = nil
            workItem = initTimeoutWorkItem
            initTimeoutWorkItem = nil
            if case .success = result, !isClosed {
                isLoaded = true
            } else {
                isLoaded = false
                shouldClearContext = true
            }
            continuation = current.continuation
        }
        workItem?.cancel()
        if shouldClearContext {
            queue.async { [weak self] in self?.context = nil }
        }
        continuation?.resume(with: result)
    }

    private func finishCall(_ id: String, _ result: Result<String, Error>) {
        let popped: (continuation: CheckedContinuation<String, Error>?, workItem: DispatchWorkItem?) = stateLock.withLock {
            (calls.removeValue(forKey: id), callTimeoutWorkItems.removeValue(forKey: id))
        }
        popped.workItem?.cancel()
        popped.continuation?.resume(with: result)
    }

    private func takeException(_ context: JSContext) -> String? {
        guard let exception = context.exception else { return nil }
        context.exception = nil
        return exception.toString()
    }

    private func callJS(_ action: String, _ payload: Any) {
        guard let context, !isRuntimeClosed(),
              let function = context.objectForKeyedSubscript("__goco_native__"), !function.isUndefined,
              let json = Self.json(payload) else { return }
        function.call(withArguments: [key, action, json])
        if let error = takeException(context) {
            Self.log.error("script=\(self.name, privacy: .public) callback=\(action, privacy: .public) error=\(error, privacy: .public)")
        }
    }

    private static func json(_ value: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Host functions

    private func installHost(in context: JSContext) {
        let consoleLog: @convention(block) () -> Void = { [name] in
            let message = (JSContext.currentArguments() ?? []).compactMap { ($0 as? JSValue)?.toString() }.joined(separator: " ")
            Self.log.debug("script=\(name, privacy: .public) \(message, privacy: .public)")
        }
        let console = JSValue(newObjectIn: context)
        for level in ["log", "info", "warn", "error", "debug"] {
            console?.setObject(consoleLog, forKeyedSubscript: level as NSString)
        }
        context.setObject(console, forKeyedSubscript: "console" as NSString)

        let host = JSValue(newObjectIn: context)
        let call: @convention(block) (String, String, String) -> Void = { [weak self] key, action, payload in
            guard let self, key == self.key else { return }
            self.handle(action, payload)
        }
        let setTimeout: @convention(block) (String, Int, Double) -> Void = { [weak self] key, id, delay in
            guard let self, key == self.key else { return }
            self.queue.asyncAfter(deadline: .now() + .milliseconds(Int(min(max(0, delay), 600_000)))) { [weak self] in
                self?.callJS("timer", id)
            }
        }
        let md5: @convention(block) (String) -> String = { text in
            Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let aes: @convention(block) (String, String, String, String) -> String? = { data, key, iv, mode in
            Self.aesEncrypt(data: data, key: key, iv: iv, mode: mode)
        }
        let rsa: @convention(block) (String, String) -> String? = { data, key in
            Self.rsaEncrypt(data: data, publicKey: key)
        }
        host?.setObject(call, forKeyedSubscript: "call" as NSString)
        host?.setObject(setTimeout, forKeyedSubscript: "setTimeout" as NSString)
        host?.setObject(md5, forKeyedSubscript: "md5" as NSString)
        host?.setObject(aes, forKeyedSubscript: "aesEncrypt" as NSString)
        host?.setObject(rsa, forKeyedSubscript: "rsaEncrypt" as NSString)
        context.setObject(host, forKeyedSubscript: "__goco_host__" as NSString)
    }

    private func handle(_ action: String, _ payload: String) {
        let object = payload.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) }
        let data = object as? [String: Any] ?? [:]
        switch action {
        case "inited":
            let sources = data["sources"] as? [String: Any] ?? [:]
            var capabilities: Capabilities = [:]
            for (platform, value) in sources {
                guard let value = value as? [String: Any],
                      (value["actions"] as? [String] ?? []).contains("musicUrl") else { continue }
                capabilities[platform] = value["qualitys"] as? [String] ?? []
            }
            finishInit(.success(capabilities))
        case "reply":
            guard let id = data["id"] as? String else { return }
            if data["ok"] as? Bool == true, let url = data["url"] as? String {
                finishCall(id, .success(url))
            } else {
                finishCall(id, .failure(RuntimeError.script(data["error"] as? String ?? String(localized: "音源未返回有效地址"))))
            }
        case "request":
            perform(data)
        case "cancel":
            if let id = data["id"] as? String {
                let task = stateLock.withLock { tasks.removeValue(forKey: id) }
                task?.cancel()
            }
        case "updateAlert":
            let notice = UpdateNotice(log: data["log"] as? String ?? "",
                                      url: (data["updateUrl"] as? String).flatMap(URL.init(string:)))
            onUpdateNotice?(notice)
        default:
            break
        }
    }

    private func perform(_ data: [String: Any]) {
        guard let id = data["id"] as? String else { return }
        guard let address = data["url"] as? String, let url = Self.url(address),
              ExternalURLGuard.isAllowed(url, allowedSchemes: ["http", "https"]) else {
            callJS("response", ["id": id, "error": "Invalid URL"])
            return
        }
        var request = URLRequest(url: url)
        let method = (data["method"] as? String ?? "GET").uppercased()
        request.httpMethod = method
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let timeout = data["timeout"] as? Double, timeout > 0 { request.timeoutInterval = min(timeout / 1000, 60) }
        for (field, value) in data["headers"] as? [String: Any] ?? [:] where !(value is NSNull) {
            request.setValue(String(describing: value), forHTTPHeaderField: field)
        }
        if let body = data["body"], !(body is NSNull) {
            if let text = body as? String {
                request.httpBody = Data(text.utf8)
            } else if JSONSerialization.isValidJSONObject(body) {
                request.httpBody = try? JSONSerialization.data(withJSONObject: body)
                if request.value(forHTTPHeaderField: "Content-Type") == nil {
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                }
            }
        } else if let form = (data["form"] as? [String: Any]) ?? (data["formData"] as? [String: Any]) {
            request.httpBody = Data(Self.formEncoded(form).utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            }
        } else if let form = data["formData"] as? String {
            request.httpBody = Data(form.utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            }
        }
        let binary = data["binary"] as? Bool == true
        let task = session.dataTask(with: request) { [weak self] body, response, error in
            self?.queue.async { [weak self] in
                guard let self else { return }
                let removed = self.stateLock.withLock { () -> URLSessionTask? in
                    guard !self.isClosed else { return nil }
                    return self.tasks.removeValue(forKey: id)
                }
                guard removed != nil else { return }
                if let error {
                    self.callJS("response", ["id": id, "error": error.localizedDescription])
                    return
                }
                let http = response as? HTTPURLResponse
                let body = body ?? Data()
                var payload: [String: Any] = [
                    "statusCode": http?.statusCode ?? 0,
                    "statusMessage": HTTPURLResponse.localizedString(forStatusCode: http?.statusCode ?? 0),
                    "headers": (http?.allHeaderFields ?? [:]).reduce(into: [String: String]()) {
                        $0[String(describing: $1.key).lowercased()] = String(describing: $1.value)
                    },
                ]
                if binary {
                    payload["bodyBase64"] = body.base64EncodedString()
                } else {
                    // Parsed by the script's own engine, like LX: numbers and key
                    // order survive unchanged.
                    payload["body"] = String(data: body, encoding: .utf8) ?? String(decoding: body, as: UTF8.self)
                }
                self.callJS("response", ["id": id, "response": payload])
            }
        }
        let accepted = stateLock.withLock { () -> Bool in
            guard !isClosed else { return false }
            tasks[id] = task
            return true
        }
        if accepted {
            task.resume()
        } else {
            task.cancel()
        }
    }

    /// Scripts build addresses with unescaped spaces or Chinese names; `URL(string:)`
    /// rejects those before iOS 17.
     public static func url(_ address: String) -> URL? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "%:/?#[]@!$&'()*+,;=-._~").union(.init(charactersIn: "A"..."Z"))
            .union(.init(charactersIn: "a"..."z")).union(.init(charactersIn: "0"..."9"))
        return text.addingPercentEncoding(withAllowedCharacters: allowed).flatMap(URL.init(string:))
    }

    private static func formEncoded(_ form: [String: Any]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return form.map { key, value in
            let name = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let text = String(describing: value).addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
            return "\(name)=\(text)"
        }.joined(separator: "&")
    }

    // MARK: - Crypto for lx.utils

    /// `aes-128-cbc` uses PKCS#7 padding; `aes-128-ecb` uses none, like LX.
     public static func aesEncrypt(data: String, key: String, iv: String, mode: String) -> String? {
        guard let input = Data(base64Encoded: data),
              let keyData = Data(base64Encoded: key),
              [kCCKeySizeAES128, kCCKeySizeAES192, kCCKeySizeAES256].contains(keyData.count) else {
            return nil
        }
        let isCBC = mode.lowercased().contains("cbc")
        let ivData: Data?
        if isCBC {
            if iv.isEmpty {
                ivData = nil
            } else {
                guard let decodedIV = Data(base64Encoded: iv), decodedIV.count == kCCBlockSizeAES128 else {
                    return nil
                }
                ivData = decodedIV
            }
        } else {
            ivData = nil
        }
        var output = Data(count: input.count + kCCBlockSizeAES128)
        let outputCapacity = output.count
        var written = 0
        let options = CCOptions(isCBC ? kCCOptionPKCS7Padding : kCCOptionECBMode)
        let status = output.withUnsafeMutableBytes { out in
            input.withUnsafeBytes { inBytes in
                keyData.withUnsafeBytes { keyBytes in
                    let encrypt = { (ivPointer: UnsafeRawPointer?) in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), options,
                                keyBytes.baseAddress, keyData.count, ivPointer,
                                inBytes.baseAddress, input.count, out.baseAddress, outputCapacity, &written)
                    }
                    if let ivData {
                        return ivData.withUnsafeBytes { encrypt($0.baseAddress) }
                    }
                    return encrypt(nil)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return output.prefix(written).base64EncodedString()
    }

    /// Raw (no padding) RSA with a PEM or bare Base64 public key, like LX.
     public static func rsaEncrypt(data: String, publicKey: String) -> String? {
        let body = publicKey
            .replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines).joined()
        guard let input = Data(base64Encoded: data), var der = Data(base64Encoded: body) else { return nil }
        der = stripSubjectPublicKeyInfo(der)
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
        ]
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil) else { return nil }
        let blockSize = SecKeyGetBlockSize(key)
        var padded = Data(count: max(0, blockSize - input.count))
        padded.append(input.suffix(blockSize))
        guard let encrypted = SecKeyCreateEncryptedData(key, .rsaEncryptionRaw, padded as CFData, nil) else { return nil }
        return (encrypted as Data).base64EncodedString()
    }

    /// SecKey wants PKCS#1; PEM public keys are usually X.509 SubjectPublicKeyInfo.
    private static func stripSubjectPublicKeyInfo(_ der: Data) -> Data {
        let bytes = [UInt8](der)
        // The SPKI header for RSA ends with the BIT STRING tag 0x03, length, 0x00.
        let rsaOID: [UInt8] = [0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01]
        guard let oidRange = bytes.firstRange(of: rsaOID) else { return der }
        var index = oidRange.upperBound
        while index < bytes.count, bytes[index] != 0x03 { index += 1 }
        guard index + 1 < bytes.count else { return der }
        index += 1
        if bytes[index] & 0x80 != 0 { index += Int(bytes[index] & 0x7f) }
        index += 2 // length byte and the unused-bits byte
        return index < bytes.count ? Data(bytes[index...]) : der
    }
}

#endif
