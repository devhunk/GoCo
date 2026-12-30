import Foundation

/// Bounded, deduplicated on-disk queue for pending telemetry events.
public actor TelemetryQueueStore {
    public static let shared = TelemetryQueueStore()
    public static let defaultMaxEvents = 500
    public static let fileName = "queue.json"

    private let directory: URL
    private let maxEvents: Int
    private var cachedEvents: [TelemetryEvent]?

    public init(directory: URL? = nil, maxEvents: Int = defaultMaxEvents) {
        self.directory = directory ?? GoCoDirectories.applicationSupport(TelemetryIdentityStore.directoryName)
        self.maxEvents = max(1, maxEvents)
    }

    public func append(_ event: TelemetryEvent) {
        append(contentsOf: [event])
    }

    public func append(contentsOf newEvents: [TelemetryEvent]) {
        guard !newEvents.isEmpty else { return }
        var events = loadIfNeeded()
        var existingIDs = Set(events.map(\.eventID))
        var didChange = false

        for event in newEvents {
            guard !event.eventID.isEmpty, existingIDs.insert(event.eventID).inserted else {
                continue
            }
            events.append(event)
            didChange = true
        }

        guard didChange else { return }
        if events.count > maxEvents {
            events.removeFirst(events.count - maxEvents)
        }
        cachedEvents = events
        save(events)
    }

    public func peek(limit: Int) -> [TelemetryEvent] {
        guard limit > 0 else { return [] }
        let events = loadIfNeeded()
        return Array(events.prefix(limit))
    }

    public func remove(eventIDs: Set<String>) {
        guard !eventIDs.isEmpty else { return }
        var events = loadIfNeeded()
        let beforeCount = events.count
        events.removeAll { eventIDs.contains($0.eventID) }
        guard events.count != beforeCount else { return }
        cachedEvents = events
        if events.isEmpty {
            deleteFile()
        } else {
            save(events)
        }
    }

    public func clear() {
        cachedEvents = []
        deleteFile()
    }

    public func count() -> Int {
        loadIfNeeded().count
    }

    private var fileURL: URL {
        directory.appendingPathComponent(Self.fileName)
    }

    private func loadIfNeeded() -> [TelemetryEvent] {
        if let cachedEvents {
            return cachedEvents
        }
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([TelemetryEvent].self, from: data) else {
            cachedEvents = []
            return []
        }
        var seen = Set<String>()
        var unique: [TelemetryEvent] = []
        unique.reserveCapacity(decoded.count)
        for event in decoded where !event.eventID.isEmpty && seen.insert(event.eventID).inserted {
            unique.append(event)
        }
        if unique.count > maxEvents {
            unique.removeFirst(unique.count - maxEvents)
        }
        cachedEvents = unique
        return unique
    }

    private func save(_ events: [TelemetryEvent]) {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var backupURL = directory
            try? backupURL.setResourceValues(values)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(events)
            #if os(iOS) || os(watchOS)
            try data.write(
                to: fileURL,
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
            #else
            try data.write(to: fileURL, options: .atomic)
            #endif
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fileURL.path
            )
        } catch {
            return
        }
    }

    private func deleteFile() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
