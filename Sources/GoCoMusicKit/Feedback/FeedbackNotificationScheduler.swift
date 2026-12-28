import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

public final class FeedbackNotificationScheduler: @unchecked Sendable {
    public static let shared = FeedbackNotificationScheduler()

    private init() {}

    public func notifyIfNeeded(
        previous: FeedbackTicket,
        snapshot: FeedbackStatusSnapshot,
        ticket: FeedbackTicket
    ) async {
        let change = Self.notificationChange(previous: previous, snapshot: snapshot)
        guard change.hasChange else { return }
        if FeedbackPushManager.shared.isRemotePushActive,
           Self.isCoveredByRemotePush(change, snapshot: snapshot) {
            return
        }
        let latestDeveloperComment = change.latestDeveloperComment
        let hasStatusChange = change.hasStatusChange
        let hasDeveloperReply = change.hasDeveloperReply
        let latestCommit = change.latestCommit

        #if canImport(UserNotifications)
        guard Bundle.main.bundleURL.pathExtension.lowercased() == "app" else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        var granted = settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
        if settings.authorizationStatus == .notDetermined {
            granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            if granted {
                await FeedbackPushManager.shared.refreshRegistrationIfAuthorized()
            }
        }
        guard granted else { return }

        let content = UNMutableNotificationContent()
        if hasDeveloperReply, let comment = latestDeveloperComment {
            content.title = "开发者回复了你的反馈"
            content.body = "工单 #\(ticket.issueNumber)：\(notificationSnippet(comment.body))"
        } else if hasStatusChange {
            content.title = "反馈工单状态已更新"
            content.body = "工单 #\(ticket.issueNumber) 状态变为“\(snapshot.status.title)”。"
        } else if let commit = latestCommit {
            content.title = "反馈有新的关联提交"
            content.body = "工单 #\(ticket.issueNumber) 关联提交 \(commit.displaySHA)：\(commit.messageHeadline)"
        }
        content.sound = .default
        content.threadIdentifier = "com.iodevo.goco.feedback"
        content.userInfo = [
            "route": "feedback",
            "issue_number": ticket.issueNumber,
        ]

        var identifier = "feedback.ticket.\(ticket.issueNumber).\(snapshot.status.rawValue)"
        if hasDeveloperReply, let comment = latestDeveloperComment {
            identifier += ".\(comment.id)"
        } else if let commit = latestCommit {
            identifier += ".\(commit.sha)"
        }
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        try? await center.add(request)
        #endif
    }

    static func shouldScheduleLocalNotification(
        remotePushActive: Bool,
        previous: FeedbackTicket,
        snapshot: FeedbackStatusSnapshot
    ) -> Bool {
        let change = notificationChange(previous: previous, snapshot: snapshot)
        guard change.hasChange else { return false }
        return !remotePushActive || !isCoveredByRemotePush(change, snapshot: snapshot)
    }

    private struct NotificationChange {
        let hasStatusChange: Bool
        let hasDeveloperReply: Bool
        let latestDeveloperComment: FeedbackComment?
        let latestCommit: FeedbackReferencedCommit?

        var hasChange: Bool {
            hasStatusChange || hasDeveloperReply || latestCommit != nil
        }
    }

    private static func notificationChange(
        previous: FeedbackTicket,
        snapshot: FeedbackStatusSnapshot
    ) -> NotificationChange {
        let latestDeveloperComment = snapshot.comments
            .filter(\.isDeveloper)
            .max { lhs, rhs in
                lhs.createdAt == rhs.createdAt
                    ? lhs.id < rhs.id
                    : lhs.createdAt < rhs.createdAt
            }
        let hasStatusChange = previous.lastKnownStatus != snapshot.status
        let hasDeveloperReply: Bool = {
            guard let latestDeveloperComment else { return false }
            if let known = previous.lastKnownDeveloperCommentID, !known.isEmpty {
                return known != latestDeveloperComment.id
            }
            if let knownAt = previous.lastKnownDeveloperCommentAt {
                return latestDeveloperComment.createdAt > knownAt
            }
            return (previous.lastKnownCommentCount ?? 0) < snapshot.comments.count
        }()
        let knownCommitIDs = Set(previous.lastKnownReferencedCommitIDs ?? [])
        let latestCommitEvent = snapshot.timelineEvents
            .filter { event in
                guard case .referencedCommit = event else { return false }
                return !knownCommitIDs.contains(event.id)
            }
            .max { lhs, rhs in
                lhs.createdAt == rhs.createdAt
                    ? lhs.id < rhs.id
                    : lhs.createdAt < rhs.createdAt
            }
        let latestCommit: FeedbackReferencedCommit?
        if let latestCommitEvent,
           case .referencedCommit(_, _, _, let commit) = latestCommitEvent {
            latestCommit = commit
        } else {
            latestCommit = nil
        }
        return NotificationChange(
            hasStatusChange: hasStatusChange,
            hasDeveloperReply: hasDeveloperReply,
            latestDeveloperComment: latestDeveloperComment,
            latestCommit: latestCommit
        )
    }

    private static func isCoveredByRemotePush(
        _ change: NotificationChange,
        snapshot: FeedbackStatusSnapshot
    ) -> Bool {
        if change.hasDeveloperReply { return true }
        return change.hasStatusChange
            && (snapshot.status == .resolved || snapshot.status == .closed)
    }

    private func notificationSnippet(_ body: String) -> String {
        let collapsed = body
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return "开发者已更新这条反馈。" }
        return collapsed.count <= 52 ? collapsed : String(collapsed.prefix(51)) + "…"
    }
}
