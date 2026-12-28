import Foundation

public enum FeedbackTicketStore {
    public static let updatedNotification = Notification.Name("com.iodevo.goco.feedback.tickets.updated")

    private static let lock = NSLock()
    private static let fileName = "tickets.json"

    public static func loadTickets(directory: URL? = nil) -> [FeedbackTicket] {
        lock.lock()
        defer { lock.unlock() }
        return loadWithoutLock(directory: directory)
    }

    @discardableResult
    public static func upsert(
        _ ticket: FeedbackTicket,
        directory: URL? = nil
    ) -> [FeedbackTicket] {
        lock.lock()
        var tickets = loadWithoutLock(directory: directory)
        if let index = tickets.firstIndex(where: { $0.issueNumber == ticket.issueNumber }) {
            tickets[index] = ticket
        } else {
            tickets.insert(ticket, at: 0)
        }
        tickets = sortedAndDeduplicated(tickets)
        writeWithoutLock(tickets, directory: directory)
        lock.unlock()
        NotificationCenter.default.post(name: updatedNotification, object: nil)
        return tickets
    }

    @discardableResult
    public static func delete(
        issueNumber: Int,
        directory: URL? = nil
    ) -> [FeedbackTicket] {
        lock.lock()
        var tickets = loadWithoutLock(directory: directory)
        tickets.removeAll { $0.issueNumber == issueNumber }
        writeWithoutLock(tickets, directory: directory)
        lock.unlock()
        NotificationCenter.default.post(name: updatedNotification, object: nil)
        return tickets
    }

    public static func mergeStatus(
        _ snapshot: FeedbackStatusSnapshot,
        fallbackTicket: FeedbackTicket,
        directory: URL? = nil,
        checkedAt: Date = Date()
    ) -> (previous: FeedbackTicket, updated: FeedbackTicket, tickets: [FeedbackTicket]) {
        lock.lock()
        var tickets = loadWithoutLock(directory: directory)
        let index = tickets.firstIndex { $0.issueNumber == snapshot.issueNumber }
        let previous = index.map { tickets[$0] } ?? fallbackTicket
        let updated = previous.merged(with: snapshot, checkedAt: checkedAt)
        if let index {
            tickets[index] = updated
        } else {
            tickets.insert(updated, at: 0)
        }
        tickets = sortedAndDeduplicated(tickets)
        writeWithoutLock(tickets, directory: directory)
        lock.unlock()
        NotificationCenter.default.post(name: updatedNotification, object: nil)
        return (previous, updated, tickets)
    }

    @discardableResult
    public static func mergeTickets(
        _ incoming: [FeedbackTicket],
        directory: URL? = nil
    ) -> [FeedbackTicket] {
        lock.lock()
        let current = loadWithoutLock(directory: directory)
        var byNumber: [Int: FeedbackTicket] = [:]
        for ticket in current {
            byNumber[ticket.issueNumber] = ticket
        }
        for ticket in incoming {
            if let existing = byNumber[ticket.issueNumber] {
                let existingDate = existing.lastCheckedAt
                    ?? existing.lastKnownUpdatedAt
                    ?? existing.createdAt
                let incomingDate = ticket.lastCheckedAt
                    ?? ticket.lastKnownUpdatedAt
                    ?? ticket.createdAt
                if incomingDate >= existingDate {
                    byNumber[ticket.issueNumber] = ticket
                }
            } else {
                byNumber[ticket.issueNumber] = ticket
            }
        }
        let merged = sortedAndDeduplicated(Array(byNumber.values))
        writeWithoutLock(merged, directory: directory)
        lock.unlock()
        NotificationCenter.default.post(name: updatedNotification, object: nil)
        return merged
    }

    private static func loadWithoutLock(directory: URL?) -> [FeedbackTicket] {
        let file = ticketFileURL(directory: directory)
        guard let data = try? Data(contentsOf: file),
              let tickets = try? FeedbackDateCodec.makeJSONDecoder().decode(
                  [FeedbackTicket].self,
                  from: data
              ) else {
            return []
        }
        return sortedAndDeduplicated(tickets)
    }

    private static func writeWithoutLock(_ tickets: [FeedbackTicket], directory: URL?) {
        let folder = feedbackDirectory(directory: directory)
        do {
            try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true
            )
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var protectedFolder = folder
            try? protectedFolder.setResourceValues(values)

            let data = try FeedbackDateCodec.makeJSONEncoder(prettyPrinted: true)
                .encode(tickets)
            let file = folder.appendingPathComponent(fileName)
            #if os(iOS) || os(watchOS)
            try data.write(
                to: file,
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
            #else
            try data.write(to: file, options: .atomic)
            #endif
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: file.path
            )
        } catch {
            GoCoRunLog.warning(.app, "反馈工单本地写入失败 \(GoCoRunLog.describe(error))")
        }
    }

    private static func feedbackDirectory(directory: URL?) -> URL {
        directory ?? GoCoDirectories.applicationSupport("Feedback")
    }

    private static func ticketFileURL(directory: URL?) -> URL {
        feedbackDirectory(directory: directory).appendingPathComponent(fileName)
    }

    private static func sortedAndDeduplicated(_ tickets: [FeedbackTicket]) -> [FeedbackTicket] {
        var byNumber: [Int: FeedbackTicket] = [:]
        for ticket in tickets {
            if let existing = byNumber[ticket.issueNumber] {
                let existingCheck = existing.lastCheckedAt ?? existing.createdAt
                let candidateCheck = ticket.lastCheckedAt ?? ticket.createdAt
                if candidateCheck >= existingCheck {
                    byNumber[ticket.issueNumber] = ticket
                }
            } else {
                byNumber[ticket.issueNumber] = ticket
            }
        }
        return byNumber.values.sorted { lhs, rhs in
            let lhsDate = lhs.lastKnownUpdatedAt ?? lhs.createdAt
            let rhsDate = rhs.lastKnownUpdatedAt ?? rhs.createdAt
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return lhs.issueNumber > rhs.issueNumber
        }
    }
}
