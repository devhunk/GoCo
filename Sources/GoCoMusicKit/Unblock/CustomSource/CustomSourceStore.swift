#if canImport(JavaScriptCore)
import Foundation
import os.log

/// One imported LX Music custom-source script.
 public struct CustomSource: Codable, Identifiable, Hashable, Sendable {
     public let id: String
     public var name: String
     public var summary: String
     public var version: String
     public var author: String
     public var homepage: String
     public var script: String
    /// Where an online import came from, for re-downloading.
     public var sourceURL: String?
     public var isEnabled: Bool
     public var importedAt: Date
    /// Platforms and tiers from the last successful load, shown before loading again.
     public var capabilities: [String: [String]]?

     public var info: [String: String] {
        ["name": name, "description": summary, "version": version, "author": author,
         "homepage": homepage, "rawScript": script]
    }
}

/// The user's imported audio sources: stored in Application Support, tried in
/// list order before the built-in platforms. Scripts are evaluated only when a
/// track needs them or the settings page is open.
@MainActor
 public final class CustomSourceStore: ObservableObject {
     public static let shared = CustomSourceStore(loadsPersisted: false)

     public enum Status: Equatable {
        case idle
        case loading
        case ready
        case failed(String)
    }

     public enum Latency: Equatable {
        case measuring
        case measured(milliseconds: Int)
        case failed(String)
    }

     public enum ImportError: LocalizedError {
        case empty, tooLarge, notScript, invalidURL, download(Int)

         public var errorDescription: String? {
            switch self {
            case .empty: return String(localized: "文件为空")
            case .tooLarge: return String(localized: "脚本超过 5 MB")
            case .notScript: return String(localized: "不是有效的音源脚本")
            case .invalidURL: return String(localized: "请输入 https 链接")
            case .download(let status): return String(localized: "下载失败（HTTP \(status)）")
            }
        }
    }

     public static let maximumScriptSize = 5 * 1024 * 1024
    private static let log = Logger(subsystem: "com.iodevo.goco", category: "custom-source")

    @Published public private(set) var sources: [CustomSource] = []
    @Published public private(set) var statuses: [String: Status] = [:]
    @Published public private(set) var updateNotices: [String: LXScriptRuntime.UpdateNotice] = [:]

    /// Last latency check of each loaded script; not stored.
    @Published public private(set) var latencies: [String: Latency] = [:]

    private final class CapabilityWaiter: @unchecked Sendable {
        let id = UUID()
        private let lock = NSLock()
        private var continuation: CheckedContinuation<LXScriptRuntime.Capabilities, Error>?
        private var pendingResult: Result<LXScriptRuntime.Capabilities, Error>?
        private var resolved = false

        func attach(_ continuation: CheckedContinuation<LXScriptRuntime.Capabilities, Error>) {
            let immediate: Result<LXScriptRuntime.Capabilities, Error>? = lock.withLock {
                if let pendingResult {
                    resolved = true
                    self.pendingResult = nil
                    return pendingResult
                }
                if resolved {
                    return .failure(CancellationError())
                }
                self.continuation = continuation
                return nil
            }
            if let immediate {
                continuation.resume(with: immediate)
            }
        }

        func resume(with result: Result<LXScriptRuntime.Capabilities, Error>) {
            let target: CheckedContinuation<LXScriptRuntime.Capabilities, Error>? = lock.withLock {
                guard !resolved else { return nil }
                resolved = true
                if let continuation {
                    self.continuation = nil
                    return continuation
                }
                pendingResult = result
                return nil
            }
            target?.resume(with: result)
        }
    }

    private final class LoadingEntry {
        let token: UUID
        let task: Task<LXScriptRuntime.Capabilities, Error>
        var waiters: [UUID: CapabilityWaiter] = [:]

        init(token: UUID, task: Task<LXScriptRuntime.Capabilities, Error>) {
            self.token = token
            self.task = task
        }
    }

    private var measurements: [String: Task<Void, Never>] = [:]
    private var runtimes: [String: LXScriptRuntime] = [:]
    /// Finishes only once the runtime is registered, while allowing individual callers to cancel promptly.
    private var loading: [String: LoadingEntry] = [:]
    private let fileURL: URL
    var loadGateForTesting: (@MainActor (String) async -> Void)?

    func pendingLoadWaiterCount(for id: String) -> Int {
        loading[id]?.waiters.count ?? 0
    }

     public init(
        fileURL: URL = GoCoDirectories.applicationSupport("CustomSources").appendingPathComponent("sources.json"),
        loadsPersisted: Bool = true
    ) {
        self.fileURL = fileURL
        if loadsPersisted,
           let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode([CustomSource].self, from: data) {
            sources = stored
        }
    }

     public var enabledSources: [CustomSource] { sources.filter(\.isEnabled) }
     public var hasEnabledSources: Bool { sources.contains(where: \.isEnabled) }

    // MARK: - Import

    /// Imports a script file; an existing source with the same name is replaced.
    @discardableResult
     public func importScript(_ data: Data, fileName: String, sourceURL: String? = nil) async throws -> CustomSource {
        guard !data.isEmpty else { throw ImportError.empty }
        guard data.count <= Self.maximumScriptSize else { throw ImportError.tooLarge }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw ImportError.notScript
        }
        let source = try upsert(script: text, fallbackName: (fileName as NSString).deletingPathExtension, sourceURL: sourceURL)
        _ = try? await capabilities(of: source.id)
        return source
    }

    /// Adds or replaces (by name) a source without loading it.
    @discardableResult
    private func upsert(script text: String, fallbackName: String, sourceURL: String?, isEnabled: Bool? = nil) throws -> CustomSource {
        guard !text.isEmpty else { throw ImportError.empty }
        guard text.utf8.count <= Self.maximumScriptSize else { throw ImportError.tooLarge }
        guard text.contains("lx") else { throw ImportError.notScript }
        let header = Self.header(of: text)
        let name = header["name"].flatMap { $0.isEmpty ? nil : $0 } ?? (fallbackName.isEmpty ? String(localized: "未命名音源") : fallbackName)
        let existing = sources.firstIndex { $0.name == String(name.prefix(48)) }
        let source = CustomSource(
            id: existing.map { sources[$0].id } ?? UUID().uuidString,
            name: String(name.prefix(48)),
            summary: String((header["description"] ?? "").prefix(200)),
            version: String((header["version"] ?? "").prefix(24)),
            author: String((header["author"] ?? "").prefix(48)),
            homepage: String((header["homepage"] ?? "").prefix(200)),
            script: text,
            sourceURL: sourceURL,
            isEnabled: isEnabled ?? existing.map { sources[$0].isEnabled } ?? true,
            importedAt: Date(),
            capabilities: nil)
        if let existing {
            sources[existing] = source
        } else {
            sources.append(source)
        }
        unload(source.id)
        save()
        return source
    }

    // MARK: - Clipboard

    private struct Export: Codable {
        struct Item: Codable {
            let name: String?
            let script: String
            let sourceURL: String?
            let isEnabled: Bool
        }
        var format = Self.formatName
        var version = 1
        let sources: [Item]
        static let formatName = "comusic.custom-sources"
    }

    /// Every source, in order, with its script and on/off state.
     public func exportData() throws -> String {
        let export = Export(sources: sources.map { .init(name: $0.name, script: $0.script, sourceURL: $0.sourceURL, isEnabled: $0.isEnabled) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(export), as: UTF8.self)
    }

    /// Imports an export from `exportData`, a single script, or download links
    /// (one per line). Returns how many sources were added or replaced.
     public func importData(_ text: String) async throws -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ImportError.empty }
        if let data = trimmed.data(using: .utf8),
           let export = try? JSONDecoder().decode(Export.self, from: data), export.format == Export.formatName {
            var count = 0
            for item in export.sources {
                if (try? upsert(script: item.script, fallbackName: item.name ?? "", sourceURL: item.sourceURL, isEnabled: item.isEnabled)) != nil {
                    count += 1
                }
            }
            guard count > 0 else { throw ImportError.notScript }
            Task { await loadEnabled() }
            return count
        }
        let lines = trimmed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.allSatisfy({ $0.lowercased().hasPrefix("http://") || $0.lowercased().hasPrefix("https://") }) {
            var count = 0
            var lastError: Error?
            for line in lines {
                do { _ = try await importOnline(line); count += 1 } catch { lastError = error }
            }
            if count == 0, let lastError { throw lastError }
            return count
        }
        let source = try upsert(script: trimmed, fallbackName: "", sourceURL: nil)
        _ = try? await capabilities(of: source.id)
        return 1
    }

     public func importOnline(_ address: String) async throws -> CustomSource {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { throw ImportError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ImportError.download(http.statusCode)
        }
        return try await importScript(data, fileName: url.lastPathComponent, sourceURL: url.absoluteString)
    }

    /// Reads `@name`, `@version` and similar tags from the leading comment block.
     public nonisolated static func header(of script: String) -> [String: String] {
        guard let start = script.range(of: "/*"), let end = script.range(of: "*/", range: start.upperBound..<script.endIndex),
              script[script.startIndex..<start.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return [:] }
        var fields: [String: String] = [:]
        for line in script[start.upperBound..<end.lowerBound].split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "* \t!"))
            guard trimmed.hasPrefix("@") else { continue }
            let parts = trimmed.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard let key = parts.first, fields[String(key)] == nil else { continue }
            fields[String(key)] = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
        }
        return fields
    }

    // MARK: - Editing

     public func setEnabled(_ id: String, _ enabled: Bool) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[index].isEnabled = enabled
        if !enabled { unload(id) }
        save()
        Task { await UnblockFailureMemory.shared.removeAll() }
    }

     public func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        sources.move(fromOffsets: offsets, toOffset: destination)
        save()
    }

     public func remove(_ id: String) {
        unload(id)
        sources.removeAll { $0.id == id }
        statuses[id] = nil
        updateNotices[id] = nil
        save()
    }

     public func reload(_ id: String) async {
        unload(id)
        _ = try? await capabilities(of: id)
    }

    /// Loads every enabled script so the settings page can show what each offers.
     public func loadEnabled() async {
        await withTaskGroup(of: Void.self) { group in
            for source in enabledSources where runtimes[source.id] == nil && loading[source.id] == nil {
                group.addTask { _ = try? await self.capabilities(of: source.id) }
            }
        }
    }

    // MARK: - Latency

     public var isMeasuringLatency: Bool { latencies.values.contains(.measuring) }

    /// Measures every enabled script. Only runs when the user asks: each check
    /// is a real request, which some services count against a quota.
     public func measureLatencies() {
        for source in enabledSources { measureLatency(source.id) }
    }

    @discardableResult
     public func measureLatency(_ id: String) -> Task<Void, Never>? {
        if let running = measurements[id] { return running }
        guard sources.contains(where: { $0.id == id && $0.isEnabled }) else { return nil }
        latencies[id] = .measuring
        let task = Task {
            let result: Latency
            do {
                let (runtime, capabilities) = try await runtime(for: id)
                result = .measured(milliseconds: try await CustomUnblockSource.measureLatency(runtime: runtime, capabilities: capabilities))
            } catch {
                result = .failed(PlaybackFailure.describe(error))
            }
            // Cancelled when the script was unloaded, so the result is stale.
            guard !Task.isCancelled else { return }
            measurements[id] = nil
            latencies[id] = result
        }
        measurements[id] = task
        return task
    }

    // MARK: - Runtimes

    /// The loaded runtime and its declared platforms, loading the script on first use.
     public func runtime(for id: String) async throws -> (LXScriptRuntime, LXScriptRuntime.Capabilities) {
        let capabilities = try await capabilities(of: id)
        guard let runtime = runtimes[id] else { throw LXScriptRuntime.RuntimeError.notLoaded }
        return (runtime, capabilities)
    }

    @discardableResult
    private func capabilities(of id: String) async throws -> LXScriptRuntime.Capabilities {
        try Task.checkCancellation()
        if let pending = loading[id] {
            return try await wait(on: pending, sourceID: id)
        }
        guard let source = sources.first(where: { $0.id == id }) else { throw LXScriptRuntime.RuntimeError.notLoaded }
        if runtimes[id] != nil { return source.capabilities ?? [:] }

        let runtime = LXScriptRuntime(name: source.name)
        runtime.onUpdateNotice = { [weak self] notice in
            Task { @MainActor in self?.updateNotices[id] = notice }
        }
        statuses[id] = .loading
        let token = UUID()
        let task = Task { try await self.load(source, into: runtime, token: token) }
        let entry = LoadingEntry(token: token, task: task)
        loading[id] = entry
        return try await wait(on: entry, sourceID: id)
    }

    private func wait(on entry: LoadingEntry, sourceID id: String) async throws -> LXScriptRuntime.Capabilities {
        let waiter = CapabilityWaiter()
        entry.waiters[waiter.id] = waiter
        let token = entry.token
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter.attach(continuation)
            }
        } onCancel: {
            waiter.resume(with: .failure(CancellationError()))
            Task { @MainActor [weak self] in
                self?.cancelWaiter(waiter.id, for: id, token: token)
            }
        }
    }

    private func cancelWaiter(_ waiterID: UUID, for id: String, token: UUID) {
        guard let entry = loading[id], entry.token == token else { return }
        entry.waiters.removeValue(forKey: waiterID)
        if entry.waiters.isEmpty {
            loading[id] = nil
            entry.task.cancel()
            if runtimes[id] == nil {
                statuses[id] = .idle
            }
        }
    }

    private func finishLoading(id: String, token: UUID, result: Result<LXScriptRuntime.Capabilities, Error>) {
        guard let entry = loading[id], entry.token == token else { return }
        loading[id] = nil
        let waiters = Array(entry.waiters.values)
        entry.waiters.removeAll()
        for waiter in waiters {
            waiter.resume(with: result)
        }
    }

    private func load(_ source: CustomSource, into runtime: LXScriptRuntime, token: UUID) async throws -> LXScriptRuntime.Capabilities {
        let id = source.id
        do {
            await loadGateForTesting?(id)
            let capabilities = try await runtime.load(script: source.script, info: source.info)
            // A newer import, reload or removal replaced this load while it ran.
            guard loading[id]?.token == token, !Task.isCancelled else { throw CancellationError() }
            runtimes[id] = runtime
            statuses[id] = capabilities.isEmpty ? .failed(String(localized: "脚本没有声明可用的平台")) : .ready
            if let index = sources.firstIndex(where: { $0.id == id }), sources[index].capabilities != capabilities {
                sources[index].capabilities = capabilities
                save()
            }
            finishLoading(id: id, token: token, result: .success(capabilities))
            return capabilities
        } catch {
            runtime.close()
            if loading[id]?.token == token {
                if error is CancellationError {
                    statuses[id] = .idle
                } else {
                    statuses[id] = .failed(error.localizedDescription)
                }
                finishLoading(id: id, token: token, result: .failure(error))
            }
            if !(error is CancellationError) {
                Self.log.error("load script=\(source.name, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            }
            throw error
        }
    }

    private func unload(_ id: String) {
        measurements.removeValue(forKey: id)?.cancel()
        latencies[id] = nil
        if let pending = loading.removeValue(forKey: id) {
            pending.task.cancel()
            let waiters = Array(pending.waiters.values)
            pending.waiters.removeAll()
            for waiter in waiters {
                waiter.resume(with: .failure(CancellationError()))
            }
        }
        runtimes.removeValue(forKey: id)?.close()
        statuses[id] = .idle
        updateNotices[id] = nil
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(sources)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Self.log.error("save error=\(error.localizedDescription, privacy: .public)")
        }
    }
}

#endif
