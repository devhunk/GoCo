#if canImport(JavaScriptCore)
import Foundation
import JavaScriptCore
import os.log

/// A failure a plugin reported (`coda.sources.error(code, …)`) or the host met
/// while running it.
public struct PluginError: LocalizedError, Equatable, Sendable {
    public var code: String
    public var message: String
    public var details: JSONValue?

    public static func host(_ code: String, _ message: String) -> PluginError { PluginError(code: code, message: message) }

    public static let timedOut = PluginError(code: "timeout", message: String(localized: "插件没有在限定时间内响应"))
    /// The page behind `coda.ui.openPage` was closed.
    public static let pageClosed = PluginError(code: "cancelled", message: String(localized: "网页已关闭"))
    /// The system ended the page's process; `page.load()` starts it over.
    public static let pageLost = PluginError(code: "page-lost", message: String(localized: "网页已被系统中断"))
    public static let notRunning = PluginError(code: "not-running", message: String(localized: "插件未运行"))

    public var errorDescription: String? { message }

    public init(code: String, message: String, details: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.details = details
    }

    public init(_ value: JSONValue?) {
        let object = value?.object ?? [:]
        code = object["code"]?.string ?? "script"
        message = object["message"]?.string ?? String(localized: "插件出错")
        details = object["details"].flatMap { $0 == .null ? nil : $0 }
    }
}

/// What a plugin registered for one source: its capabilities, each with the
/// function members it implements and the plain values it carries
/// (`qualities`, `timeoutMs`, `foreignSongs`…).
struct PluginSourceRegistration: Equatable, Sendable {
    struct Capability: Equatable, Sendable {
        var members: Set<String>
        var values: [String: JSONValue]
    }

    var capabilities: [String: Capability]
    var hasAvailability: Bool

    func has(_ capability: String, _ member: String? = nil) -> Bool {
        guard let entry = capabilities[capability] else { return false }
        return member.map(entry.members.contains) ?? true
    }

    func value(_ capability: String, _ name: String) -> JSONValue? { capabilities[capability]?.values[name] }
}

/// Native services a plugin asks for that need the app's interface. The app
/// installs one at launch; without it these calls fail as unsupported.
@MainActor
public protocol PluginInterfaceServices: AnyObject {
    func openWebSession(_ request: PluginWebSessionRequest, plugin: PluginManifest) async throws -> PluginWebSessionResult
    func openPage(_ request: PluginPageRequest, plugin: PluginManifest) -> any PluginPage
    func openExternal(_ url: URL)
    func toast(_ text: String, plugin: PluginManifest)
    /// A file the user picks, or nil when cancelled.
    func pickFile(types: [String], plugin: PluginManifest) async throws -> URL?
}

public struct PluginWebSessionRequest: Sendable {
    public var url: URL
    public var userAgent: String?
    public var title: String?
    /// Finishes once a cookie with one of these names is set…
    public var finishCookies: [String]
    /// …or the page reaches an address starting with one of these.
    public var finishURLPrefixes: [String]
    /// Cookies to set before loading (name, value, domain).
    public var cookies: [[String: String]]
    /// The title of a button that finishes it, for pages that end without either.
    public var finishButton: String?

    public init(url: URL, userAgent: String? = nil, title: String? = nil, finishCookies: [String] = [],
                finishURLPrefixes: [String] = [], cookies: [[String: String]] = [], finishButton: String? = nil) {
        self.url = url
        self.userAgent = userAgent
        self.title = title
        self.finishCookies = finishCookies
        self.finishURLPrefixes = finishURLPrefixes
        self.cookies = cookies
        self.finishButton = finishButton
    }

    public func matchesFinishURL(_ url: URL) -> Bool {
        let address = url.absoluteString
        return finishURLPrefixes.contains { prefix in
            guard !prefix.isEmpty, address.hasPrefix(prefix) else { return false }
            guard let prefixURL = URL(string: prefix),
                  let prefixScheme = prefixURL.scheme?.lowercased(),
                  prefixScheme == "http" || prefixScheme == "https" else {
                return true
            }
            guard url.scheme?.lowercased() == prefixScheme,
                  let prefixHost = prefixURL.host?.lowercased(),
                  let urlHost = url.host?.lowercased(),
                  urlHost == prefixHost else {
                return false
            }
            if let prefixPort = prefixURL.port, url.port != prefixPort {
                return false
            }
            return true
        }
    }
}

public struct PluginWebSessionResult: Sendable {
    public var url: String
    public var cookies: [[String: String]]

    public init(url: String, cookies: [[String: String]]) {
        self.url = url
        self.cookies = cookies
    }
}

/// `coda.ui.openPage`: a background page on one origin.
public struct PluginPageRequest: Sendable {
    public var url: URL
    public var userAgent: String?
    /// Other hosts the page's scripts may reach through `codaFetch`.
    public var fetchHosts: Set<String>

    public init(url: URL, userAgent: String? = nil, fetchHosts: Set<String> = []) {
        self.url = url
        self.userAgent = userAgent
        self.fetchHosts = fetchHosts
    }
}

@MainActor
public protocol PluginPage: AnyObject, Sendable {
    func load() async throws
    func evaluate(_ script: String, arguments: [String: JSONValue]) async throws -> JSONValue
    func runPackageScript(_ source: String) async throws
    func cookies() async -> [[String: String]]
    func show(title: String?) throws
    func hide()
    func close()
}

public enum PluginServices {
    @MainActor public static weak var interface: (any PluginInterfaceServices)?
}

/// Runs one plugin in its own JavaScript context. All JavaScript runs on
/// `queue`; the host calls capabilities with `invoke` and gets Swift values
/// back. See docs/architecture/plugin-system.md §4.
final class PluginRuntime: @unchecked Sendable {
    static let activationTimeout: TimeInterval = 5
    static let callTimeout: TimeInterval = 20
    /// The most a plugin may ask for itself (`timeoutMs`).
    static let maxTimeout: TimeInterval = 60
    /// One cloud upload, which moves a whole file.
    static let uploadTimeout: TimeInterval = 30 * 60
    static let log = Logger(subsystem: "com.iodevo.goco", category: "plugins")
    static let defaultUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    let manifest: PluginManifest
    let directory: URL
    let storage: PluginStorage
    let secrets: PluginSecrets
    let cookies: PluginCookieJar

    /// Called on the runtime's queue when a source registers or reports a change.
    var onRegistration: (@Sendable (String, PluginSourceRegistration) -> Void)?
    /// Called for each line the plugin logs at warning or error level.
    var onLog: (@Sendable (String, String) -> Void)?

    private let queue: DispatchQueue
    private let session: URLSession
    private var context: JSContext?
    private var calls: [Int: (Result<JSONValue, PluginError>) -> Void] = [:]
    private var timeoutWorkItems: [Int: DispatchWorkItem] = [:]
    private var networkTasks: [Int: Task<Void, Never>] = [:]
    private var nextCall = 1
    private static let maxResponseBytes: Int64 = 16 * 1_024 * 1_024
    private static let maxUploadChunkBytes: Int = 16 * 1_024 * 1_024
    private let registrationsLock = OSAllocatedUnfairLock<[String: PluginSourceRegistration]>(initialState: [:])
    private struct HandleState<Value> {
        var closed = false
        var items: [String: Value] = [:]
    }
    private let filesState = OSAllocatedUnfairLock<HandleState<URL>>(initialState: HandleState())
    private let pagesState = OSAllocatedUnfairLock<HandleState<any PluginPage>>(initialState: HandleState())
    private var isClosed = false

    /// `protocolClasses` replaces the network in tests (recorded responses).
    init(manifest: PluginManifest, directory: URL, dataDirectory: URL, legacyKeys: Set<String>,
         protocolClasses: [AnyClass]? = nil) {
        self.manifest = manifest
        self.directory = directory
        storage = PluginStorage(directory: dataDirectory)
        secrets = PluginSecrets(pluginID: manifest.id, slots: manifest.secrets ?? [], legacyKeys: legacyKeys)
        cookies = PluginCookieJar(directory: dataDirectory)
        queue = DispatchQueue(label: "com.iodevo.goco.plugin.\(manifest.id)")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = Self.uploadTimeout
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        session = URLSession(configuration: configuration)
    }

    deinit { session.invalidateAndCancel() }

    var sourceRegistrations: [String: PluginSourceRegistration] { registrationsLock.withLock { $0 } }

    /// A file the app picked, as a `coda.files` handle (cloud uploads).
    func registerFile(_ url: URL) -> String {
        let handle = UUID().uuidString
        _ = url.startAccessingSecurityScopedResource()
        filesState.withLock { $0.items[handle] = url }
        return handle
    }

    func releaseFile(_ handle: String) {
        filesState.withLock { $0.items.removeValue(forKey: handle) }?.stopAccessingSecurityScopedResource()
    }

    // MARK: - Lifecycle

    /// Evaluates the plugin and runs its `activate(coda)`.
    func start(expectedDigest: String? = nil) async throws {
        if let expectedDigest, try PluginArchive.digest(of: directory) != expectedDigest {
            throw PluginError.host("integrity", "插件文件与确认安装时不一致，请重新安装")
        }
        let script: String
        do {
            script = try String(contentsOf: directory.appendingPathComponent(manifest.main), encoding: .utf8)
        } catch {
            throw PluginError.host("script", String(localized: "无法读取插件脚本：\(error.localizedDescription)"))
        }
        _ = try await run(timeout: Self.activationTimeout) { [self] id in
            guard let context = JSContext(virtualMachine: JSVirtualMachine()) else {
                throw PluginError.host("unavailable", String(localized: "无法创建脚本运行环境"))
            }
            context.name = "GoCo plugin: \(manifest.id)"
            context.exceptionHandler = { [weak self] context, exception in
                context?.exception = exception
                self?.record("error", "exception: \(exception?.toString() ?? "")")
            }
            self.context = context
            installNative(in: context)
            context.evaluateScript(PluginHostPreload.script, withSourceURL: URL(string: "coda://host/preload.js"))
            if let error = takeException(context) { throw PluginError.host("script", "preload: \(error)") }
            context.evaluateScript(script, withSourceURL: URL(string: "coda-plugin://\(manifest.id)/\(manifest.main)"))
            if let error = takeException(context) { throw PluginError.host("script", String(localized: "脚本错误：\(error)")) }
            context.objectForKeyedSubscript("__coda_activate__")?.call(withArguments: [id])
            if let error = takeException(context) { throw PluginError.host("script", error) }
        }
        let missing = Set(manifest.sources.map(\.id)).subtracting(sourceRegistrations.keys)
        if !missing.isEmpty {
            Self.log.notice("plugin=\(self.manifest.id, privacy: .public) unregistered=\(missing.sorted().joined(separator: ","), privacy: .public)")
        }
    }

    /// Runs the plugin's clean-up and releases the context.
    func stop() {
        queue.async { [self] in
            guard !isClosed else { return }
            if let context { context.objectForKeyedSubscript("__coda_deactivate__")?.call(withArguments: []) }
            isClosed = true
            let pending = calls
            calls.removeAll()
            let timers = timeoutWorkItems.values
            timeoutWorkItems.removeAll()
            for timer in timers { timer.cancel() }
            let pendingNetwork = networkTasks.values
            networkTasks.removeAll()
            for task in pendingNetwork { task.cancel() }
            for (_, finish) in pending { finish(.failure(.notRunning)) }
            context = nil
            session.invalidateAndCancel()
            let openFiles = filesState.withLock { state -> [URL] in
                state.closed = true
                let urls = Array(state.items.values)
                state.items.removeAll()
                return urls
            }
            for url in openFiles { url.stopAccessingSecurityScopedResource() }
            let open = pagesState.withLock { state -> [any PluginPage] in
                state.closed = true
                let pages = Array(state.items.values)
                state.items.removeAll()
                return pages
            }
            if !open.isEmpty { Task { @MainActor in open.forEach { $0.close() } } }
        }
    }

    // MARK: - Calls into the plugin

    /// Calls `capability.member(...args)` on a registered source; an empty
    /// capability calls a member of the source itself (`getAvailability`).
    /// `timeout` is the host's own choice; a plugin's wish goes through `streamTimeout`.
    func invoke(source: String, capability: String, member: String, _ arguments: [JSONValue] = [],
                timeout: TimeInterval? = nil) async throws -> JSONValue {
        let argumentsJSON = String(decoding: (try? JSONEncoder().encode(arguments)) ?? Data("[]".utf8), as: UTF8.self)
        let startedAt = Date()
        do {
            let value = try await run(timeout: timeout ?? Self.callTimeout) { [self] id in
                guard let context, !isClosed else { throw PluginError.notRunning }
                context.objectForKeyedSubscript("__coda_invoke__")?.call(withArguments: [id, source, capability, member, argumentsJSON])
                if let error = takeException(context) { throw PluginError.host("script", error) }
            }
            GoCoRunLog.debug(.plugin, "插件调用成功 plugin=\(manifest.id) source=\(source) cap=\(capability).\(member) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))")
            return value
        } catch {
            let pluginCode = (error as? PluginError)?.code
            if pluginCode != "cancelled" && !(error is CancellationError) {
                GoCoRunLog.warning(.plugin, "插件调用失败 plugin=\(manifest.id) source=\(source) cap=\(capability).\(member) reason=\(GoCoRunLog.describe(error)) elapsedMs=\(GoCoRunLog.elapsedMS(since: startedAt))")
            }
            throw error
        }
    }

    /// The time a source asked for on `playback.audio@1` (`timeoutMs`), at most `maxTimeout`.
    func streamTimeout(source: String) -> TimeInterval {
        let declared = sourceRegistrations[source]?.value("playback.audio@1", "timeoutMs")?.double.map { $0 / 1000 }
        return min(declared ?? 30, Self.maxTimeout)
    }

    func collectGarbage() {
        queue.async { [weak self] in
            guard let self, !self.isClosed, let context = self.context else { return }
            JSGarbageCollect(context.jsGlobalContextRef)
        }
    }

    /// Starts a call on the queue and waits for the plugin to settle it.
    private func run(timeout: TimeInterval, _ start: @escaping (Int) throws -> Void) async throws -> JSONValue {
        let box = CallBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
                queue.async { [self] in
                    if box.cancelled {
                        continuation.resume(throwing: PluginError.host("cancelled", "cancelled"))
                        return
                    }
                    let id = nextCall
                    nextCall += 1
                    box.id = id
                    calls[id] = { result in continuation.resume(with: result.mapError { $0 as Error }) }
                    do { try start(id) } catch {
                        finish(id, .failure(error as? PluginError ?? .host("script", error.localizedDescription)))
                        return
                    }
                    let timer = DispatchWorkItem { [weak self] in
                        self?.finish(id, .failure(.timedOut))
                    }
                    timeoutWorkItems[id] = timer
                    let safeTimeout = timeout.isFinite ? min(max(0, timeout), 86_400) : Self.callTimeout
                    queue.asyncAfter(deadline: .now() + safeTimeout, execute: timer)
                }
            }
        } onCancel: {
            queue.async { [weak self] in
                box.cancelled = true
                if let id = box.id { self?.finish(id, .failure(.host("cancelled", "cancelled"))) }
            }
        }
    }

    private final class CallBox: @unchecked Sendable {
        var id: Int?
        var cancelled = false
    }

    private func finish(_ id: Int, _ result: Result<JSONValue, PluginError>) {
        timeoutWorkItems.removeValue(forKey: id)?.cancel()
        calls.removeValue(forKey: id)?(result)
    }

    private func takeException(_ context: JSContext) -> String? {
        guard let exception = context.exception else { return nil }
        context.exception = nil
        let stack = exception.objectForKeyedSubscript("stack")?.toString()
        return exception.toString() + ((stack?.isEmpty == false && stack != "undefined") ? "\n" + stack! : "")
    }

    private func record(_ level: String, _ message: String) {
        let id = manifest.id
        switch level {
        case "error":
            Self.log.error("plugin=\(id, privacy: .public) \(message, privacy: .private)")
            GoCoRunLog.error(.plugin, "plugin=\(id) \(message)")
        case "warn":
            Self.log.warning("plugin=\(id, privacy: .public) \(message, privacy: .private)")
            GoCoRunLog.warning(.plugin, "plugin=\(id) \(message)")
        case "info":
            Self.log.info("plugin=\(id, privacy: .public) \(message, privacy: .private)")
            GoCoRunLog.debug(.plugin, "plugin=\(id) [信息] \(message)")
        default:
            Self.log.debug("plugin=\(id, privacy: .public) \(message, privacy: .private)")
            GoCoRunLog.debug(.plugin, "plugin=\(id) [\(level)] \(message)")
        }
        if level == "error" || level == "warn" { onLog?(level, message) }
    }

    // MARK: - Native bridge

    private struct HostFailure: Error {
        let error: PluginError
        init(_ code: String, _ message: String) { error = .host(code, message) }
    }

    private static let maxBridgeArgs = 256
    private static let maxCollectionCount = 1024
    private static let maxConcatBytes = 64 * 1024 * 1024

    static func extractElements(_ value: JSValue?, maxCount: Int) throws -> [JSValue] {
        guard let value, !value.isUndefined, !value.isNull else { return [] }
        guard value.isObject else {
            throw HostFailure("invalid-argument", "Expected array-like object")
        }
        guard let lengthValue = value.objectForKeyedSubscript("length"),
              !lengthValue.isUndefined, !lengthValue.isNull else {
            return []
        }
        guard lengthValue.isNumber else {
            throw HostFailure("invalid-argument", "Invalid array length")
        }
        let rawNumber = lengthValue.toDouble()
        guard rawNumber.isFinite, rawNumber >= 0, rawNumber <= Double(maxCount),
              rawNumber.rounded(.towardZero) == rawNumber else {
            throw HostFailure("invalid-argument", "Invalid array length")
        }
        let count = Int(rawNumber)
        var items: [JSValue] = []
        items.reserveCapacity(count)
        for index in 0..<count {
            guard let item = value.atIndex(index) else {
                throw HostFailure("invalid-argument", "Missing array element at index \(index)")
            }
            items.append(item)
        }
        return items
    }

    private func installNative(in context: JSContext) {
        guard let native = JSValue(newObjectIn: context) else { return }
        native.setObject(setupObject(in: context), forKeyedSubscript: "setup" as NSString)

        let sync: @convention(block) (String, JSValue) -> JSValue = { [weak self] name, arguments in
            guard let context = JSContext.current() else { return JSValue() }
            guard let self else { return JSValue(undefinedIn: context) }
            do {
                let args = try Self.extractElements(arguments, maxCount: Self.maxBridgeArgs)
                return try self.handleSync(name, args, context)
            } catch let failure as HostFailure {
                context.exception = self.errorValue(failure.error, in: context)
            } catch {
                context.exception = self.errorValue(.host("host", error.localizedDescription), in: context)
            }
            return JSValue(undefinedIn: context)
        }
        let async: @convention(block) (String, Int, JSValue) -> Void = { [weak self] name, id, arguments in
            guard let self, let context = JSContext.current() else { return }
            let args: [JSValue]
            do {
                args = try Self.extractElements(arguments, maxCount: Self.maxBridgeArgs)
            } catch let failure as HostFailure {
                context.exception = self.errorValue(failure.error, in: context)
                return
            } catch {
                context.exception = self.errorValue(.host("invalid-argument", error.localizedDescription), in: context)
                return
            }
            self.handleAsync(name, id, args, context)
        }
        let settle: @convention(block) (Int, Bool, JSValue) -> Void = { [weak self] id, ok, value in
            guard let self else { return }
            if ok {
                let text = value.toString() ?? "null"
                self.timeoutWorkItems.removeValue(forKey: id)?.cancel()
                guard let callback = self.calls.removeValue(forKey: id) else { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    let decoded = (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .null
                    callback(.success(decoded))
                }
            } else {
                self.finish(id, .failure(PluginError(JSONValue(any: value.toObject()))))
            }
        }
        native.setObject(sync, forKeyedSubscript: "sync" as NSString)
        native.setObject(async, forKeyedSubscript: "async" as NSString)
        native.setObject(settle, forKeyedSubscript: "settle" as NSString)
        context.setObject(native, forKeyedSubscript: "__coda_native__" as NSString)
    }

    private func errorValue(_ error: PluginError, in context: JSContext) -> JSValue {
        guard let value = JSValue(newErrorFromMessage: error.message, in: context) else {
            return JSValue(undefinedIn: context)
        }
        value.setObject(error.code, forKeyedSubscript: "code" as NSString)
        return value
    }

    private func setupObject(in context: JSContext) -> JSValue {
        var sources: [String: Any] = [:]
        for source in manifest.sources { sources[source.id] = ["requires": source.requires] }
        let language = Locale.preferredLanguages.first ?? "zh-Hans"
        var locales: [String: Any] = [:]
        if let folder = manifest.locales {
            let url = directory.appendingPathComponent(folder, isDirectory: true)
            for file in (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            where !file.lastPathComponent.hasPrefix(".") && file.pathExtension == "json" {
                if let data = try? Data(contentsOf: file), let object = try? JSONSerialization.jsonObject(with: data) {
                    locales[file.deletingPathExtension().lastPathComponent] = object
                }
            }
        }
        #if os(macOS)
        let platform = "macos"
        #else
        let platform = "ios"
        #endif
        let deviceID: String
        if let saved = storage.get("__coda.deviceId")?.string { deviceID = saved } else {
            deviceID = UUID().uuidString.lowercased()
            try? storage.set("__coda.deviceId", .string(deviceID))
        }
        let setup: [String: Any] = [
            "pluginID": manifest.id, "pluginVersion": manifest.version, "hostVersion": PluginManifest.compatibilityVersion,
            "sources": sources, "language": language, "locales": locales,
            "device": [
                "platform": platform, "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
                "appVersion": PluginManifest.appVersion, "language": language, "deviceId": deviceID,
            ],
        ]
        return JSValue(object: setup, in: context)
    }

    private func requirePermission(_ name: String) throws {
        guard manifest.allows(permission: name) else {
            throw HostFailure("permission-denied", "Permission \(name) is not declared in plugin.json")
        }
    }

    // MARK: Sync host functions

    private func handleSync(_ name: String, _ args: [JSValue], _ context: JSContext) throws -> JSValue {
        func arg(_ index: Int) -> JSValue? {
            guard index < args.count, !args[index].isUndefined, !args[index].isNull else { return nil }
            return args[index]
        }
        func bytes(_ index: Int, _ label: String = "data") throws -> Data {
            guard let value = arg(index) else { return Data() }
            guard let data = JSBytes.data(value) else { throw HostFailure("invalid-argument", "\(label) must be bytes or a string") }
            return data
        }
        func string(_ index: Int) -> String? { arg(index)?.toString() }
        func out(_ data: Data) -> JSValue { JSBytes.value(data, in: context) }
        func value(_ any: Any?) -> JSValue { any.map { JSValue(object: $0, in: context) } ?? JSValue(nullIn: context) }

        switch name {
        case "log":
            record(string(0) ?? "info", string(1) ?? "")
            return JSValue(undefinedIn: context)
        case "timer":
            let id = Int(arg(0)?.toInt32() ?? 0)
            let delay = max(0, min(arg(1)?.toDouble() ?? 0, 24 * 3600 * 1000))
            queue.asyncAfter(deadline: .now() + .milliseconds(Int(delay))) { [weak self] in
                guard let self, let context = self.context, !self.isClosed else { return }
                context.objectForKeyedSubscript("__coda_timer__")?.call(withArguments: [id])
            }
            return JSValue(undefinedIn: context)
        case "sources.register":
            guard let id = string(0), let object = JSONValue(any: arg(1)?.toObject())?.object else {
                throw HostFailure("invalid-source", "bad registration")
            }
            guard let declaredSource = manifest.sources.first(where: { $0.id == id }) else {
                throw HostFailure("invalid-source", "Source \(id) is not declared in plugin.json")
            }
            let allowed = Set(declaredSource.requires)
            var capabilities: [String: PluginSourceRegistration.Capability] = [:]
            for (capability, entry) in object["capabilities"]?.object ?? [:] {
                if !capability.hasPrefix("x.") && !allowed.contains(capability) {
                    throw HostFailure("invalid-source", "Capability \(capability) is not listed in requires")
                }
                let members = Set(entry["members"]?.array?.compactMap(\.string) ?? [])
                capabilities[capability] = .init(members: members, values: entry.object?["values"]?.object ?? [:])
            }
            guard !capabilities.isEmpty else {
                throw HostFailure("invalid-source", "Source \(id) has no capabilities")
            }
            let registration = PluginSourceRegistration(capabilities: capabilities,
                                                        hasAvailability: object["hasAvailability"] == .bool(true))
            registrationsLock.withLock { $0[id] = registration }
            onRegistration?(id, registration)
            return JSValue(undefinedIn: context)

        // codec
        case "utf8.encode": return out(Data((string(0) ?? "").utf8))
        case "latin1.encode":
            let text = string(0) ?? ""
            return out(Data(text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }))
        case "text.decode":
            let data = try bytes(0)
            let label = (string(1) ?? "utf-8").lowercased()
            return value(Self.decode(data, charset: label))
        case "atob":
            let text = (string(0) ?? "").filter { !$0.isWhitespace }
            guard let data = Data(base64Encoded: Self.padded(text)) else { throw HostFailure("invalid-argument", "atob: invalid base64") }
            return value(String(data.map { Character(Unicode.Scalar($0)) }))
        case "btoa":
            let text = string(0) ?? ""
            guard text.unicodeScalars.allSatisfy({ $0.value < 256 }) else { throw HostFailure("invalid-argument", "btoa: not latin1") }
            return value(Data(text.unicodeScalars.map { UInt8($0.value) }).base64EncodedString())
        case "base64.encode":
            var text = try bytes(0).base64EncodedString()
            if arg(1)?.toBool() == true {
                text = text.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "="))
            }
            return value(text)
        case "base64.decode":
            let text = (string(0) ?? "").filter { !$0.isWhitespace }
                .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            guard let data = Data(base64Encoded: Self.padded(text)) else { throw HostFailure("invalid-argument", "invalid base64") }
            return out(data)
        case "hex.encode": return value(try bytes(0).hexString)
        case "hex.decode":
            guard let data = Data(hex: string(0) ?? "") else { throw HostFailure("invalid-argument", "invalid hex") }
            return out(data)
        case "zlib.inflate":
            do {
                return out(try PluginCrypto.inflate(try bytes(0), format: string(1) ?? "zlib", maxOutputBytes: Self.maxConcatBytes))
            } catch let error as PluginCrypto.Failure {
                throw HostFailure("invalid-argument", error.localizedDescription)
            }
        case "zlib.deflate": return out(try PluginCrypto.deflate(try bytes(0), format: string(1) ?? "zlib"))
        case "bytes.concat":
            var data = Data()
            for item in try Self.extractElements(arg(0), maxCount: Self.maxCollectionCount) {
                guard let part = JSBytes.data(item) else { throw HostFailure("invalid-argument", "concat needs bytes") }
                guard part.count <= Self.maxConcatBytes - data.count else {
                    throw HostFailure("invalid-argument", "concat exceeds maximum size")
                }
                data.append(part)
            }
            return out(data)

        // crypto
        case "hash":
            do { return out(try PluginCrypto.digest(string(0) ?? "", try bytes(1))) } catch let error as PluginCrypto.Failure {
                throw HostFailure("invalid-argument", error.localizedDescription)
            }
        case "hmac":
            do { return out(try PluginCrypto.hmac(string(0) ?? "", key: try bytes(1, "key"), data: try bytes(2))) } catch let error as PluginCrypto.Failure {
                throw HostFailure("invalid-argument", error.localizedDescription)
            }
        case "cipher":
            guard let options = arg(0) else { throw HostFailure("invalid-argument", "cipher options") }
            func field(_ key: String) -> JSValue? {
                let item = options.objectForKeyedSubscript(key)
                return item == nil || item!.isUndefined || item!.isNull ? nil : item
            }
            var settings = PluginCrypto.CipherOptions()
            settings.algorithm = field("algorithm")?.toString() ?? "aes"
            settings.mode = field("mode")?.toString() ?? "cbc"
            settings.encrypt = field("encrypt")?.toBool() ?? true
            settings.padding = field("padding")?.toBool() ?? true
            guard let key = field("key").flatMap(JSBytes.data) else { throw HostFailure("invalid-argument", "key must be bytes") }
            settings.key = key
            settings.iv = field("iv").flatMap(JSBytes.data) ?? Data()
            settings.additionalData = field("aad").flatMap(JSBytes.data) ?? Data()
            settings.tag = field("tag").flatMap(JSBytes.data) ?? Data()
            guard let input = field("data").flatMap(JSBytes.data) else { throw HostFailure("invalid-argument", "data must be bytes") }
            do { return out(try PluginCrypto.cipher(input, settings)) } catch {
                throw HostFailure("crypto", error.localizedDescription)
            }
        case "rsa":
            do { return out(try PluginCrypto.rsa(try bytes(0), publicKey: string(1) ?? "", padding: string(2) ?? "pkcs1")) } catch {
                throw HostFailure("crypto", error.localizedDescription)
            }
        case "random":
            let rawCount = arg(0)?.toDouble() ?? 0
            let count = rawCount.isFinite ? Int(max(0, min(rawCount, Double(1 << 16)))) : 0
            do { return out(try PluginCrypto.randomBytes(count)) } catch {
                throw HostFailure("crypto", error.localizedDescription)
            }
        case "uuid": return value(UUID().uuidString.lowercased())

        // decrypt
        case "decrypt.schemes": return value(ContentDecryption.schemes)
        case "decrypt.lyrics":
            do { return value(try ContentDecryption.lyrics(scheme: string(0) ?? "", string(1) ?? "")) } catch {
                throw HostFailure("decrypt", "\(error)")
            }
        case "decrypt.lrcxFactors": return value(ContentDecryption.lrcxFactors(in: string(0) ?? ""))
        case "decrypt.lrcxTiming":
            // Preserve JS integers beyond Int32 without wrapping or overflowing a ± b.
            func timingValue(_ index: Int) -> Int? {
                guard let raw = arg(index)?.toDouble(), abs(raw) <= 9_007_199_254_740_991,
                      let number = Int(exactly: raw.rounded(.towardZero)),
                      (-Int.max / 2...Int.max / 2).contains(number) else { return nil }
                return number
            }
            guard let a = timingValue(0), let b = timingValue(1), let factors = timingValue(2),
                  let timing = ContentDecryption.lrcxWordTiming(a, b, factors: factors) else { return JSValue(nullIn: context) }
            return value(["start": timing.start, "duration": timing.duration])

        // url
        case "url.parse":
            return value(Self.parseURL(string(0) ?? "", base: string(1)))

        // net (sync parts)
        case "cookies.list":
            try requirePermission("net")
            return value(cookies.list(domain: string(0)))
        case "cookies.set":
            try requirePermission("net")
            guard let cookie = arg(0)?.toDictionary() as? [String: Any], let name = cookie["name"] as? String,
                  let domain = cookie["domain"] as? String else { throw HostFailure("invalid-argument", "cookie needs name and domain") }
            let expires = (cookie["expires"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
            cookies.set(name: name, value: cookie["value"].map { "\($0)" } ?? "", domain: domain,
                        path: cookie["path"] as? String ?? "/", expires: expires)
            return JSValue(undefinedIn: context)
        case "cookies.remove":
            try requirePermission("net")
            if string(0) == nil, string(1) == nil { cookies.clear() } else { cookies.remove(name: string(0), domain: string(1)) }
            return JSValue(undefinedIn: context)
        case "multipart":
            let (body, type) = try Self.multipart(arg(0))
            return value(["body": out(body), "contentType": type])

        // storage, secrets
        case "storage.get":
            try requirePermission("storage")
            guard let stored = storage.get(string(0) ?? "") else { return JSValue(undefinedIn: context) }
            return value(stored.any)
        case "storage.set":
            try requirePermission("storage")
            let key = string(0) ?? ""
            guard !key.hasPrefix("__coda.") else { throw HostFailure("invalid-argument", "reserved key") }
            let stored = string(1).flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
            do { try storage.set(key, stored) } catch { throw HostFailure("storage-full", error.localizedDescription) }
            return JSValue(undefinedIn: context)
        case "storage.keys":
            try requirePermission("storage")
            return value(storage.keys.filter { !$0.hasPrefix("__coda.") })
        case "secrets.get":
            try requirePermission("secrets")
            do { return value(try secrets.get(string(0) ?? "")) } catch { throw HostFailure("secrets", error.localizedDescription) }
        case "secrets.set":
            try requirePermission("secrets")
            do { try secrets.set(string(0) ?? "", string(1)) } catch { throw HostFailure("secrets", error.localizedDescription) }
            return JSValue(undefinedIn: context)
        case "secrets.legacy":
            do { return value(try secrets.legacy(string(0) ?? "")) } catch { throw HostFailure("secrets", error.localizedDescription) }
        case "ui.toast":
            let text = string(0) ?? ""
            let manifest = manifest
            Task { @MainActor in PluginServices.interface?.toast(text, plugin: manifest) }
            return JSValue(undefinedIn: context)
        default:
            throw HostFailure("unsupported", "Unknown host function \(name)")
        }
    }

    // MARK: Async host functions

    private func handleAsync(_ name: String, _ id: Int, _ args: [JSValue], _ context: JSContext) {
        let settle: @Sendable (Result<Any, PluginError>) -> Void = { [weak self] result in
            self?.queue.async { [weak self] in
                guard let self, let context = self.context, !self.isClosed,
                      let function = context.objectForKeyedSubscript("__coda_settle__") else { return }
                switch result {
                case .success(let value):
                    let jsValue: JSValue
                    if let response = value as? NetResponse { jsValue = response.value(in: context) }
                    else { jsValue = JSValue(object: value, in: context) }
                    function.call(withArguments: [id, true, jsValue as Any])
                case .failure(let error):
                    function.call(withArguments: [id, false, ["code": error.code, "message": error.message]])
                }
                _ = self.takeException(context)
            }
        }
        do {
            switch name {
            case "net.fetch":
                try requirePermission("net")
                let request = try netRequest(args.first)
                let body: Data? = args.count > 1 && !args[1].isNull && !args[1].isUndefined ? JSBytes.data(args[1]) : nil
                let options = args.first?.toDictionary() as? [String: Any] ?? [:]
                let redirect = RedirectControl.Mode(rawValue: options["redirect"] as? String ?? "") ?? .follow
                let useCookies = options["cookies"] as? Bool ?? true
                let task = Task { [weak self] in
                    guard let self else { return }
                    defer { self.queue.async { [weak self] in self?.networkTasks.removeValue(forKey: id) } }
                    settle(await self.perform(request, body: body, redirect: redirect, cookies: useCookies))
                }
                networkTasks[id] = task
            case "net.upload":
                try requirePermission("net")
                var request = try netRequest(args.first)
                let options = args.first?.toDictionary() as? [String: Any] ?? [:]
                guard let handle = options["file"] as? String, let file = filesState.withLock({ $0.items[handle] }) else {
                    throw HostFailure("invalid-argument", "Unknown file handle")
                }
                let offset = try Self.parseNonNegativeOffset(options["offset"])
                let length = try Self.parseOptionalLength(options["length"])
                if request.httpMethod == "GET" { request.httpMethod = "POST" }
                let useCookies = options["cookies"] as? Bool ?? true
                let task = Task { [weak self] in
                    guard let self else { return }
                    defer { self.queue.async { [weak self] in self?.networkTasks.removeValue(forKey: id) } }
                    settle(await self.upload(request, file: file, offset: offset, length: length, cookies: useCookies, progressID: id))
                }
                networkTasks[id] = task
            case "files.pick":
                try requirePermission("files.pick")
                let types = (args.first?.toDictionary()?["types"] as? [String]) ?? ["audio"]
                let manifest = manifest
                Task { @MainActor [weak self] in
                    guard let services = PluginServices.interface else { settle(.failure(.host("unsupported", "No file picker"))); return }
                    do {
                        guard let url = try await services.pickFile(types: types, plugin: manifest) else { settle(.success(NSNull())); return }
                        guard let self else { return }
                        let accessed = url.startAccessingSecurityScopedResource()
                        let handle = self.filesState.withLock { state -> String? in
                            guard !state.closed else { return nil }
                            let handle = UUID().uuidString
                            state.items[handle] = url
                            return handle
                        }
                        guard let handle else {
                            if accessed { url.stopAccessingSecurityScopedResource() }
                            settle(.failure(.notRunning))
                            return
                        }
                        settle(.success(handle))
                    } catch { settle(.failure(.host("cancelled", error.localizedDescription))) }
                }
            case "files.describe":
                guard let handle = args.first?.toString(), let file = filesState.withLock({ $0.items[handle] }) else {
                    throw HostFailure("invalid-argument", "Unknown file handle")
                }
                Task.detached {
                    do { settle(.success(try await PluginFileInfo.describe(file))) } catch {
                        settle(.failure(.host("file", error.localizedDescription)))
                    }
                }
            case "files.read":
                guard let handle = args.first?.toString(), let file = filesState.withLock({ $0.items[handle] }) else {
                    throw HostFailure("invalid-argument", "Unknown file handle")
                }
                let offset = try Self.parseNonNegativeOffset(args.count > 1 ? args[1] : nil)
                let requested = try Self.parseOptionalLength(args.count > 2 ? args[2] : nil)
                let length = requested < 0 ? 4 * 1024 * 1024 : min(Int(requested), 16 * 1024 * 1024)
                Task.detached { [weak self] in
                    do {
                        let handle = try FileHandle(forReadingFrom: file)
                        defer { try? handle.close() }
                        try handle.seek(toOffset: offset)
                        let data = try handle.read(upToCount: length) ?? Data()
                        self?.queue.async { [weak self] in
                            guard let self, let context = self.context else { return }
                            context.objectForKeyedSubscript("__coda_settle__")?.call(withArguments: [id, true, JSBytes.value(data, in: context)])
                        }
                    } catch { settle(.failure(.host("file", error.localizedDescription))) }
                }
            case "ui.webSession":
                try requirePermission("ui.web")
                let options = args.first?.toDictionary() as? [String: Any] ?? [:]
                guard let address = options["url"] as? String, let url = URL(string: address) else {
                    throw HostFailure("invalid-argument", "openWebSession needs an https url")
                }
                let finish = options["finish"] as? [String: Any] ?? options["finishWhen"] as? [String: Any] ?? [:]
                func list(_ value: Any?) -> [String] { (value as? [String]) ?? (value as? String).map { [$0] } ?? [] }
                let finishURLPrefixes = list(finish["urlPrefix"])
                try Self.validateWebSession(url: url, finishURLPrefixes: finishURLPrefixes, manifest: manifest)
                let request = PluginWebSessionRequest(
                    url: url, userAgent: options["userAgent"] as? String, title: options["title"] as? String,
                    finishCookies: list(finish["cookie"]), finishURLPrefixes: finishURLPrefixes,
                    cookies: (options["cookies"] as? [[String: Any]] ?? []).map { $0.mapValues { "\($0)" } },
                    finishButton: finish["button"] as? String)
                let manifest = manifest
                Task { @MainActor in
                    guard let services = PluginServices.interface else { settle(.failure(.host("unsupported", "No web view"))); return }
                    do {
                        let result = try await services.openWebSession(request, plugin: manifest)
                        settle(.success(["url": result.url, "cookies": result.cookies]))
                    } catch { settle(.failure(.host("cancelled", error.localizedDescription))) }
                }
            case "ui.openPage":
                try requirePermission("ui.web")
                let options = args.first?.toDictionary() as? [String: Any] ?? [:]
                guard let address = options["url"] as? String, let url = URL(string: address), url.scheme == "https", let host = url.host else {
                    throw HostFailure("invalid-argument", "openPage needs an https url")
                }
                let fetchHosts = Set((options["fetchHosts"] as? [String] ?? []).map { $0.lowercased() })
                for host in fetchHosts.union([host]) where !manifest.allows(host: host) {
                    throw HostFailure("permission-denied", "Host \(host) is not listed in plugin.json hosts")
                }
                let request = PluginPageRequest(url: url, userAgent: options["userAgent"] as? String, fetchHosts: fetchHosts)
                let manifest = manifest
                Task { @MainActor [weak self] in
                    guard let services = PluginServices.interface else { settle(.failure(.host("unsupported", "No web view"))); return }
                    let page = services.openPage(request, plugin: manifest)
                    do {
                        try await page.load()
                        guard let self, let handle = self.register(page) else { page.close(); return }
                        settle(.success(handle))
                    } catch {
                        page.close()
                        settle(.failure(Self.pluginError(error)))
                    }
                }
            case "page.load", "page.evaluate", "page.runScript", "page.cookies", "page.show", "page.hide", "page.close":
                guard let handle = args.first?.toString(),
                      let page = pagesState.withLock({ state -> (any PluginPage)? in
                          let page = state.items[handle]
                          if name == "page.close" { state.items[handle] = nil }
                          return page
                      }) else { throw HostFailure("cancelled", "The page is closed") }
                let text = args.count > 1 && args[1].isString ? args[1].toString() : nil
                var arguments: [String: JSONValue] = [:]
                if name == "page.evaluate", args.count > 2, case .object(let object) = JSONValue(any: args[2].toObject()) { arguments = object }
                var source = text ?? ""
                if name == "page.runScript" { source = try packageScript(source) }
                let (script, values) = (source, arguments)
                Task { @MainActor in
                    do {
                        switch name {
                        case "page.load": try await page.load()
                        case "page.evaluate": settle(.success(try await page.evaluate(script, arguments: values).any)); return
                        case "page.runScript": try await page.runPackageScript(script)
                        case "page.cookies": settle(.success(await page.cookies())); return
                        case "page.show": try page.show(title: text)
                        case "page.hide": page.hide()
                        default: page.close()
                        }
                        settle(.success(NSNull()))
                    } catch { settle(.failure(Self.pluginError(error))) }
                }
            case "ui.openExternal":
                guard let address = args.first?.toString(), let url = URL(string: address),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw HostFailure("invalid-argument", "bad url") }
                Task { @MainActor in
                    PluginServices.interface?.openExternal(url)
                    settle(.success(NSNull()))
                }
            default:
                throw HostFailure("unsupported", "Unknown host function \(name)")
            }
        } catch let failure as HostFailure {
            settle(.failure(failure.error))
        } catch {
            settle(.failure(.host("host", error.localizedDescription)))
        }
    }

    /// Keeps an opened page for later calls; nil when the plugin has stopped.
    private func register(_ page: any PluginPage) -> String? {
        pagesState.withLock { state in
            guard !state.closed else { return nil }
            let handle = UUID().uuidString
            state.items[handle] = page
            return handle
        }
    }

    static func isLoopbackHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "127.0.0.1" || lower == "localhost" || lower == "::1" || lower == "[::1]"
    }

    static func validateWebSession(url: URL, finishURLPrefixes: [String], manifest: PluginManifest) throws {
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else {
            throw HostFailure("invalid-argument", "openWebSession needs an https url")
        }
        guard manifest.allows(host: host) else {
            throw HostFailure("permission-denied", "Host \(host) is not listed in plugin.json hosts")
        }
        let blockedSchemes: Set<String> = ["javascript", "data", "file", "about", "blob", "vbscript"]
        for prefix in finishURLPrefixes {
            guard let prefixURL = URL(string: prefix), let scheme = prefixURL.scheme?.lowercased(), !scheme.isEmpty else {
                throw HostFailure("invalid-argument", "Invalid finish urlPrefix")
            }
            if scheme == "https" {
                guard let prefixHost = prefixURL.host, !prefixHost.isEmpty else {
                    throw HostFailure("invalid-argument", "Invalid finish urlPrefix")
                }
                guard manifest.allows(host: prefixHost) || isLoopbackHost(prefixHost) else {
                    throw HostFailure("permission-denied", "Host \(prefixHost) is not listed in plugin.json hosts")
                }
            } else if scheme == "http" {
                guard let prefixHost = prefixURL.host, !prefixHost.isEmpty,
                      isLoopbackHost(prefixHost),
                      prefixURL.user == nil, prefixURL.password == nil else {
                    throw HostFailure("invalid-argument", "finishURLPrefixes must use https, loopback http, or a custom callback scheme")
                }
            } else if blockedSchemes.contains(scheme) {
                throw HostFailure("invalid-argument", "finishURLPrefixes must use https, loopback http, or a custom callback scheme")
            }
        }
    }

    /// A JavaScript file of the plugin's own package.
    func packageScript(_ path: String) throws -> String {
        guard PluginArchive.isSafeRelativePath(path), path.hasSuffix(".js") else {
            throw HostFailure("invalid-argument", "Bad script path")
        }
        guard let text = try? String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8) else {
            throw HostFailure("invalid-argument", "No script \(path) in the package")
        }
        return text
    }

    private static func pluginError(_ error: Error) -> PluginError {
        error as? PluginError ?? (error is CancellationError ? .pageClosed : .host("page", error.localizedDescription))
    }

    // MARK: Networking

    private struct NetResponse: @unchecked Sendable {
        var status: Int
        var url: String
        var headers: [String: String]
        var setCookies: [String]
        var body: Data
        var redirected: Bool

        func value(in context: JSContext) -> JSValue {
            guard let object = JSValue(object: [
                "status": status, "statusText": HTTPURLResponse.localizedString(forStatusCode: status),
                "url": url, "headers": headers, "setCookies": setCookies, "redirected": redirected,
            ], in: context) else {
                return JSValue(undefinedIn: context)
            }
            object.setObject(JSBytes.value(body, in: context), forKeyedSubscript: "body" as NSString)
            return object
        }
    }

    private func netRequest(_ options: JSValue?) throws -> URLRequest {
        let options = options?.toDictionary() as? [String: Any] ?? [:]
        guard let address = options["url"] as? String, let url = LXScriptRuntime.url(address),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), let host = url.host else {
            throw HostFailure("invalid-argument", "Invalid URL")
        }
        guard manifest.allows(host: host) else {
            throw HostFailure("permission-denied", "Host \(host) is not listed in plugin.json hosts")
        }
        var request = URLRequest(url: url)
        request.httpMethod = (options["method"] as? String ?? "GET").uppercased()
        if let timeout = (options["timeout"] as? NSNumber)?.doubleValue, timeout > 0 { request.timeoutInterval = min(timeout / 1000, 120) }
        request.setValue((options["userAgent"] as? String) ?? Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        for (field, value) in options["headers"] as? [String: Any] ?? [:] {
            request.setValue("\(value)", forHTTPHeaderField: field)
        }
        return request
    }

    static func parseNonNegativeOffset(_ value: Any?) throws -> UInt64 {
        guard let raw = unwrapNumericArgument(value) else { return 0 }
        guard raw.isFinite, raw >= 0, raw.rounded(.towardZero) == raw, let exact = Int(exactly: raw) else {
            throw HostFailure("invalid-argument", "Invalid offset")
        }
        return UInt64(exact)
    }

    static func parseOptionalLength(_ value: Any?) throws -> Int64 {
        guard let raw = unwrapNumericArgument(value) else { return -1 }
        guard raw.isFinite, raw.rounded(.towardZero) == raw, let exact = Int(exactly: raw) else {
            throw HostFailure("invalid-argument", "Invalid length")
        }
        if exact == -1 { return -1 }
        guard exact >= 0 else {
            throw HostFailure("invalid-argument", "Invalid length")
        }
        return Int64(exact)
    }

    private static func unwrapNumericArgument(_ value: Any?) -> Double? {
        guard let value else { return nil }
        if value is NSNull { return nil }
        if let js = value as? JSValue {
            if js.isUndefined || js.isNull { return nil }
            if js.isBoolean || !js.isNumber { return .nan }
            return js.toDouble()
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .nan }
            return number.doubleValue
        }
        return .nan
    }

    static func hasSetCookieHeader(_ response: HTTPURLResponse) -> Bool {
        response.allHeaderFields.keys.contains { String(describing: $0).lowercased() == "set-cookie" }
    }

    static func sanitizedRedirectRequest(
        originalURL: URL?,
        newRequest: URLRequest,
        allows: (URL) -> Bool,
        cookieHeader: ((URL) -> String?)?
    ) -> URLRequest? {
        guard let targetURL = newRequest.url,
              let scheme = targetURL.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = targetURL.host, !host.isEmpty,
              allows(targetURL) else {
            return nil
        }
        var redirected = newRequest
        let hostChanged = originalURL?.host?.lowercased() != host.lowercased()
        let schemeChanged = originalURL?.scheme?.lowercased() != scheme
        if hostChanged || schemeChanged {
            redirected.setValue(nil, forHTTPHeaderField: "Cookie")
            redirected.setValue(nil, forHTTPHeaderField: "Authorization")
            if let cookieHeader, let header = cookieHeader(targetURL) {
                redirected.setValue(header, forHTTPHeaderField: "Cookie")
            }
        }
        return redirected
    }

    final class RedirectControl: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        enum Mode: String { case follow, manual, error }
        let mode: Mode
        let allows: (URL) -> Bool
        let cookieHeader: ((URL) -> String?)?
        let onResponse: ((HTTPURLResponse, URL) -> Void)?
        var redirected = false
        /// A redirect met in `error` mode, which fails the request.
        var refused = false
        init(
            mode: Mode,
            allows: @escaping (URL) -> Bool,
            cookieHeader: ((URL) -> String?)? = nil,
            onResponse: ((HTTPURLResponse, URL) -> Void)? = nil
        ) {
            self.mode = mode
            self.allows = allows
            self.cookieHeader = cookieHeader
            self.onResponse = onResponse
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            if mode == .error { refused = true }
            guard mode == .follow else { return nil }
            let origin = response.url ?? task.currentRequest?.url ?? task.originalRequest?.url
            let capturedSetCookie: Bool
            if let origin, allows(origin) {
                capturedSetCookie = PluginRuntime.hasSetCookieHeader(response)
                onResponse?(response, origin)
            } else {
                capturedSetCookie = false
            }
            guard var next = PluginRuntime.sanitizedRedirectRequest(
                originalURL: origin,
                newRequest: request,
                allows: allows,
                cookieHeader: cookieHeader
            ) else { return nil }
            if capturedSetCookie, let targetURL = next.url, let header = cookieHeader?(targetURL) {
                next.setValue(header, forHTTPHeaderField: "Cookie")
            }
            redirected = true
            return next
        }
    }

    private final class BoundedFetchDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let maxBytes: Int64
        private let mode: RedirectControl.Mode
        private let allows: (URL) -> Bool
        private let cookieHeader: ((URL) -> String?)?
        private let onResponse: ((HTTPURLResponse, URL) -> Void)?

        private var buffer = Data()
        private var urlResponse: URLResponse?
        private var redirected = false
        private var refused = false
        private var terminalError: Error?
        private var terminalResult: Result<(Data, URLResponse, Bool), Error>?
        private var continuation: CheckedContinuation<(Data, URLResponse, Bool), Error>?
        private var finished = false

        init(
            maxBytes: Int64,
            mode: RedirectControl.Mode,
            allows: @escaping (URL) -> Bool,
            cookieHeader: ((URL) -> String?)? = nil,
            onResponse: ((HTTPURLResponse, URL) -> Void)? = nil
        ) {
            self.maxBytes = maxBytes
            self.mode = mode
            self.allows = allows
            self.cookieHeader = cookieHeader
            self.onResponse = onResponse
        }

        func start(task: URLSessionDataTask, continuation: CheckedContinuation<(Data, URLResponse, Bool), Error>) {
            let immediate: Result<(Data, URLResponse, Bool), Error>? = lock.withLock {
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
            let (cont, shouldCancel): (CheckedContinuation<(Data, URLResponse, Bool), Error>?, Bool) = lock.withLock {
                guard !finished else { return (nil, false) }
                finished = true
                terminalError = CancellationError()
                terminalResult = .failure(CancellationError())
                let cont = continuation
                continuation = nil
                return (cont, true)
            }
            if shouldCancel { task.cancel() }
            cont?.resume(throwing: CancellationError())
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            if mode == .error {
                lock.withLock { refused = true }
                completionHandler(nil)
                return
            }
            guard mode == .follow else {
                completionHandler(nil)
                return
            }
            let origin = response.url ?? task.currentRequest?.url ?? task.originalRequest?.url
            let capturedSetCookie: Bool
            if let origin, allows(origin) {
                capturedSetCookie = PluginRuntime.hasSetCookieHeader(response)
                onResponse?(response, origin)
            } else {
                capturedSetCookie = false
            }
            guard var next = PluginRuntime.sanitizedRedirectRequest(
                originalURL: origin,
                newRequest: request,
                allows: allows,
                cookieHeader: cookieHeader
            ) else {
                completionHandler(nil)
                return
            }
            if capturedSetCookie, let targetURL = next.url, let header = cookieHeader?(targetURL) {
                next.setValue(header, forHTTPHeaderField: "Cookie")
            }
            lock.withLock { redirected = true }
            completionHandler(next)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            if response.expectedContentLength > maxBytes {
                lock.withLock {
                    if terminalError == nil {
                        terminalError = PluginError.host("network", "Response body exceeds size limit")
                    }
                }
                completionHandler(.cancel)
                return
            }
            lock.withLock {
                urlResponse = response
                if response.expectedContentLength > 0 {
                    buffer.reserveCapacity(Int(min(response.expectedContentLength, maxBytes)))
                }
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !data.isEmpty else { return }
            let exceeded: Bool = lock.withLock {
                if terminalError != nil { return false }
                let nextCount = Int64(buffer.count) + Int64(data.count)
                if nextCount > maxBytes {
                    terminalError = PluginError.host("network", "Response body exceeds size limit")
                    buffer = Data()
                    return true
                }
                buffer.append(data)
                return false
            }
            if exceeded {
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let outcome: (CheckedContinuation<(Data, URLResponse, Bool), Error>?, Result<(Data, URLResponse, Bool), Error>) = lock.withLock {
                guard !finished else { return (nil, .failure(CancellationError())) }
                finished = true
                let cont = continuation
                continuation = nil
                let result: Result<(Data, URLResponse, Bool), Error>
                if refused {
                    result = .failure(PluginError.host("network", "Unexpected redirect"))
                } else if let terminalError {
                    result = .failure(terminalError)
                } else if let error {
                    result = .failure(error)
                } else if let urlResponse {
                    result = .success((buffer, urlResponse, redirected))
                } else {
                    result = .failure(URLError(.badServerResponse))
                }
                buffer = Data()
                terminalResult = result
                return (cont, result)
            }
            outcome.0?.resume(with: outcome.1)
        }
    }

    private func perform(_ request: URLRequest, body: Data?, redirect: RedirectControl.Mode, cookies useCookies: Bool) async -> Result<Any, PluginError> {
        var request = request
        if let body { request.httpBody = body }
        if useCookies, let url = request.url, request.value(forHTTPHeaderField: "Cookie") == nil, let header = cookies.header(for: url) {
            request.setValue(header, forHTTPHeaderField: "Cookie")
        }
        let manifest = manifest
        let cookieJar = cookies
        let delegate = BoundedFetchDelegate(
            maxBytes: Self.maxResponseBytes,
            mode: redirect,
            allows: { url in url.host.map(manifest.allows(host:)) ?? false },
            cookieHeader: useCookies ? { url in cookieJar.header(for: url) } : nil,
            onResponse: useCookies ? { response, url in cookieJar.store(from: response, url: url) } : nil
        )
        let task = session.dataTask(with: request)
        task.delegate = delegate
        do {
            let (data, received, wasRedirected): (Data, URLResponse, Bool) = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, URLResponse, Bool), Error>) in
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
            return .success(response(from: received, data: data, request: request, useCookies: useCookies, redirected: wasRedirected))
        } catch let pluginError as PluginError {
            return .failure(pluginError)
        } catch {
            return .failure(.host("network", error.localizedDescription))
        }
    }

    private func upload(_ request: URLRequest, file: URL, offset: UInt64, length: Int64, cookies useCookies: Bool,
                        progressID: Int) async -> Result<Any, PluginError> {
        var request = request
        if useCookies, let url = request.url, request.value(forHTTPHeaderField: "Cookie") == nil, let header = cookies.header(for: url) {
            request.setValue(header, forHTTPHeaderField: "Cookie")
        }
        do {
            let size = max(0, try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            let manifest = manifest
            let cookieJar = cookies
            let progress = UploadProgress(
                allows: { url in url.host.map(manifest.allows(host:)) ?? false },
                cookieHeader: useCookies ? { url in cookieJar.header(for: url) } : nil,
                onResponse: useCookies ? { response, url in cookieJar.store(from: response, url: url) } : nil
            ) { [weak self] sent, total in
                self?.queue.async { [weak self] in
                    self?.context?.objectForKeyedSubscript("__coda_progress__")?.call(withArguments: [progressID, sent, total])
                }
            }
            let data: Data, response: URLResponse
            if offset == 0, length < 0 {
                (data, response) = try await session.upload(for: request, fromFile: file, delegate: progress)
            } else {
                guard let offsetInt = Int(exactly: offset),
                      offsetInt <= size else {
                    (data, response) = try await session.upload(for: request, from: Data(), delegate: progress)
                    return .success(self.response(from: response, data: data, request: request, useCookies: useCookies, redirected: progress.wasRedirected))
                }
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                try handle.seek(toOffset: offset)
                let remaining = size - offsetInt
                let count: Int
                if length < 0 {
                    count = remaining
                } else if let requested = Int(exactly: length) {
                    count = min(requested, remaining)
                } else {
                    return .failure(.host("invalid-argument", "Invalid length"))
                }
                guard count <= Self.maxUploadChunkBytes else {
                    return .failure(.host("invalid-argument", "Upload slice exceeds 16 MiB limit"))
                }
                let chunk = count > 0 ? (try handle.read(upToCount: count) ?? Data()) : Data()
                (data, response) = try await session.upload(for: request, from: chunk, delegate: progress)
            }
            return .success(self.response(from: response, data: data, request: request, useCookies: useCookies, redirected: progress.wasRedirected))
        } catch {
            return .failure(.host("network", error.localizedDescription))
        }
    }

    final class UploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let allows: (URL) -> Bool
        let cookieHeader: ((URL) -> String?)?
        let onResponse: ((HTTPURLResponse, URL) -> Void)?
        let report: (Int64, Int64) -> Void
        private let lastLock = OSAllocatedUnfairLock<Date>(initialState: .distantPast)
        private let redirectedLock = OSAllocatedUnfairLock<Bool>(initialState: false)
        var wasRedirected: Bool { redirectedLock.withLock { $0 } }
        init(
            allows: @escaping (URL) -> Bool = { _ in false },
            cookieHeader: ((URL) -> String?)? = nil,
            onResponse: ((HTTPURLResponse, URL) -> Void)? = nil,
            report: @escaping (Int64, Int64) -> Void
        ) {
            self.allows = allows
            self.cookieHeader = cookieHeader
            self.onResponse = onResponse
            self.report = report
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            let shouldReport = lastLock.withLock { last in
                guard Date().timeIntervalSince(last) > 0.2 || totalBytesSent == totalBytesExpectedToSend else { return false }
                last = Date()
                return true
            }
            guard shouldReport else { return }
            report(totalBytesSent, totalBytesExpectedToSend)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            let origin = response.url ?? task.currentRequest?.url ?? task.originalRequest?.url
            let capturedSetCookie: Bool
            if let origin, allows(origin) {
                capturedSetCookie = PluginRuntime.hasSetCookieHeader(response)
                onResponse?(response, origin)
            } else {
                capturedSetCookie = false
            }
            guard var next = PluginRuntime.sanitizedRedirectRequest(
                originalURL: origin,
                newRequest: request,
                allows: allows,
                cookieHeader: cookieHeader
            ) else {
                completionHandler(nil)
                return
            }
            if capturedSetCookie, let targetURL = next.url, let header = cookieHeader?(targetURL) {
                next.setValue(header, forHTTPHeaderField: "Cookie")
            }
            redirectedLock.withLock { $0 = true }
            completionHandler(next)
        }
    }

    private func response(from response: URLResponse, data: Data, request: URLRequest, useCookies: Bool, redirected: Bool) -> NetResponse {
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        for (key, value) in http?.allHeaderFields ?? [:] { headers[String(describing: key).lowercased()] = String(describing: value) }
        var setCookies: [String] = []
        if let http, let url = http.url ?? request.url {
            if #available(iOS 13.0, macOS 10.15, *), let raw = http.value(forHTTPHeaderField: "Set-Cookie") {
                setCookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": raw], for: url).map { "\($0.name)=\($0.value)" }
            }
            if useCookies { cookies.store(from: http, url: url) }
        }
        return NetResponse(status: http?.statusCode ?? 0, url: http?.url?.absoluteString ?? request.url?.absoluteString ?? "",
                           headers: headers, setCookies: setCookies, body: data, redirected: redirected)
    }

    // MARK: Helpers

    private static func padded(_ base64: String) -> String {
        let remainder = base64.count % 4
        return remainder == 0 ? base64 : base64 + String(repeating: "=", count: 4 - remainder)
    }

    static func decode(_ data: Data, charset: String) -> String {
        switch charset {
        case "latin1", "iso-8859-1", "binary":
            return String(data.map { Character(Unicode.Scalar($0)) })
        case "gbk", "gb2312", "gb18030":
            let encoding = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            return String(data: data, encoding: String.Encoding(rawValue: encoding)) ?? String(decoding: data, as: UTF8.self)
        case "utf-16le": return String(data: data, encoding: .utf16LittleEndian) ?? ""
        default: return String(decoding: data, as: UTF8.self)
        }
    }

    static func parseURL(_ text: String, base: String?) -> [String: Any]? {
        let resolved: URL?
        if let base, let baseURL = URL(string: base) { resolved = URL(string: text, relativeTo: baseURL)?.absoluteURL }
        else { resolved = URL(string: text) ?? LXScriptRuntime.url(text) }
        guard let url = resolved, let scheme = url.scheme, let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        let path = components.percentEncodedPath
        return [
            "protocol": scheme.lowercased() + ":",
            "username": components.percentEncodedUser ?? "", "password": components.percentEncodedPassword ?? "",
            "hostname": components.percentEncodedHost ?? "", "port": components.port.map(String.init) ?? "",
            "pathname": path.isEmpty && components.host != nil ? "/" : path,
            "search": components.percentEncodedQuery.map { $0.isEmpty ? "" : "?" + $0 } ?? "",
            "hash": components.percentEncodedFragment.map { $0.isEmpty ? "" : "#" + $0 } ?? "",
        ]
    }

    static func sanitizeMultipartToken(_ value: String) -> String {
        let forbidden: Set<Unicode.Scalar> = ["\r", "\n", "\"", "\\", "\0"]
        return String(String.UnicodeScalarView(value.unicodeScalars.filter { !forbidden.contains($0) }))
    }

    static func multipart(_ fields: JSValue?) throws -> (Data, String) {
        let boundary = "----GoCoBoundary" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var body = Data()
        for field in try extractElements(fields, maxCount: maxCollectionCount) {
            guard let rawName = field.objectForKeyedSubscript("name")?.toString(),
                  let value = field.objectForKeyedSubscript("value"), let data = JSBytes.data(value) else {
                throw HostFailure("invalid-argument", "multipart field needs name and value")
            }
            let name = sanitizeMultipartToken(rawName)
            guard !name.isEmpty else {
                throw HostFailure("invalid-argument", "multipart field needs name and value")
            }
            var part = Data("--\(boundary)\r\n".utf8)
            var disposition = "Content-Disposition: form-data; name=\"\(name)\""
            if let filename = field.objectForKeyedSubscript("filename"), !filename.isUndefined, !filename.isNull {
                let sanitized = sanitizeMultipartToken(filename.toString() ?? "file")
                disposition += "; filename=\"\(sanitized.isEmpty ? "file" : sanitized)\""
            }
            part.append(Data((disposition + "\r\n").utf8))
            if let type = field.objectForKeyedSubscript("contentType"), !type.isUndefined, !type.isNull {
                let rawType = type.toString() ?? "application/octet-stream"
                let forbiddenType: Set<Unicode.Scalar> = ["\r", "\n", "\0"]
                let sanitizedType = String(String.UnicodeScalarView(rawType.unicodeScalars.filter { !forbiddenType.contains($0) }))
                part.append(Data("Content-Type: \(sanitizedType.isEmpty ? "application/octet-stream" : sanitizedType)\r\n".utf8))
            }
            part.append(Data("\r\n".utf8))
            guard data.count <= maxConcatBytes - part.count,
                  body.count <= maxConcatBytes - (part.count + data.count) else {
                throw HostFailure("invalid-argument", "multipart body exceeds maximum size")
            }
            part.append(data)
            part.append(Data("\r\n".utf8))
            guard body.count <= maxConcatBytes - part.count else {
                throw HostFailure("invalid-argument", "multipart body exceeds maximum size")
            }
            body.append(part)
        }
        let closing = Data("--\(boundary)--\r\n".utf8)
        guard body.count <= maxConcatBytes - closing.count else {
            throw HostFailure("invalid-argument", "multipart body exceeds maximum size")
        }
        body.append(closing)
        return (body, "multipart/form-data; boundary=\(boundary)")
    }
}

/// Moves bytes between Swift and JavaScript as `Uint8Array`, without JSON.
enum JSBytes {
    /// Bytes from a `Uint8Array` (any typed array), `ArrayBuffer`, string
    /// (UTF-8), `{ base64 }` or `{ hex }`.
    static func data(_ value: JSValue) -> Data? {
        if value.isString { return Data((value.toString() ?? "").utf8) }
        guard value.isObject, let context = value.context else { return nil }
        let ctx = context.jsGlobalContextRef
        let ref = value.jsValueRef
        let type = JSValueGetTypedArrayType(ctx, ref, nil)
        if type == kJSTypedArrayTypeArrayBuffer {
            let object = JSValueToObject(ctx, ref, nil)
            let length = JSObjectGetArrayBufferByteLength(ctx, object, nil)
            guard length > 0, let pointer = JSObjectGetArrayBufferBytesPtr(ctx, object, nil) else { return Data() }
            return Data(bytes: pointer, count: length)
        }
        if type != kJSTypedArrayTypeNone {
            let object = JSValueToObject(ctx, ref, nil)
            let length = JSObjectGetTypedArrayByteLength(ctx, object, nil)
            let offset = JSObjectGetTypedArrayByteOffset(ctx, object, nil)
            guard length > 0, let pointer = JSObjectGetTypedArrayBytesPtr(ctx, object, nil) else { return Data() }
            return Data(bytes: pointer.advanced(by: offset), count: length)
        }
        if let base64 = value.objectForKeyedSubscript("base64"), base64.isString {
            return Data(base64Encoded: base64.toString() ?? "")
        }
        if let hex = value.objectForKeyedSubscript("hex"), hex.isString { return Data(hex: hex.toString() ?? "") }
        if value.isArray, let items = value.toArray() as? [NSNumber] { return Data(items.map { $0.uint8Value }) }
        return nil
    }

    static func value(_ data: Data, in context: JSContext) -> JSValue {
        let ctx = context.jsGlobalContextRef
        guard let object = JSObjectMakeTypedArray(ctx, kJSTypedArrayTypeUint8Array, data.count, nil) else {
            return JSValue(undefinedIn: context)
        }
        if !data.isEmpty, let pointer = JSObjectGetTypedArrayBytesPtr(ctx, object, nil) {
            let offset = JSObjectGetTypedArrayByteOffset(ctx, object, nil)
            data.copyBytes(to: pointer.advanced(by: offset).assumingMemoryBound(to: UInt8.self), count: data.count)
        }
        return JSValue(jsValueRef: object, in: context)
    }
}
#endif
