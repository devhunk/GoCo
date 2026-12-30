import GoCoMusicKit
import SwiftUI

struct WatchFeedbackTicketDetailView: View {
    let ticket: FeedbackTicket

    @ObservedObject private var model = FeedbackCenterModel.shared
    @State private var snapshot: FeedbackStatusSnapshot?
    @State private var isLoading = false
    @State private var isSending = false
    @State private var comment = ""
    @State private var errorMessage: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var currentStatus: FeedbackTicketStatus {
        snapshot?.status ?? ticket.lastKnownStatus
    }

    private var timeline: [FeedbackTimelineEvent] {
        (snapshot?.timelineEvents ?? []).sorted { lhs, rhs in
            lhs.createdAt == rhs.createdAt
                ? lhs.id < rhs.id
                : lhs.createdAt < rhs.createdAt
        }
    }

    private var submittedFields: [(String, String)] {
        var fields: [(String, String)] = []
        func append(_ label: String, _ value: String?) {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return }
            fields.append((label, value))
        }
        append("标题", ticket.submittedTitle ?? ticket.title)
        append("详细描述", ticket.submittedDetail)
        append("可复现步骤", ticket.submittedReproductionSteps)
        append("预期行为", ticket.submittedExpectedBehavior)
        append("实际行为", ticket.submittedActualBehavior)
        append("补充信息", ticket.submittedExtraContext)
        return fields
    }

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: currentStatus.systemImage)
                        .foregroundStyle(statusColor)
                        .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(currentStatus.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(statusColor)
                        Text(snapshot?.title ?? ticket.title)
                            .font(.footnote.weight(.medium))
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: currentStatus)
                if let date = snapshot?.updatedAt ?? ticket.lastKnownUpdatedAt {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .transition(.opacity)
                }
            }

            Section("反馈内容") {
                ForEach(Array(submittedFields.enumerated()), id: \.offset) { _, field in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(field.0)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(WatchTheme.secondaryText)
                        Text(field.1)
                            .font(.caption)
                            .foregroundStyle(WatchTheme.primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Section("处理动态") {
                if timeline.isEmpty {
                    Text(isLoading ? "正在刷新…" : "暂无评论或状态动态")
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                        .contentTransition(.opacity)
                        .transition(.opacity)
                } else {
                    ForEach(timeline) { event in
                        switch event {
                        case .comment(let comment):
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(comment.isDeveloper ? "开发者 · \(comment.author)" : comment.author)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(
                                            comment.isDeveloper ? WatchTheme.connected : WatchTheme.accent
                                        )
                                    Spacer(minLength: 4)
                                    Text(comment.createdAt.formatted(date: .numeric, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(WatchTheme.secondaryText)
                                }
                                Text(comment.body)
                                    .font(.caption)
                                    .foregroundStyle(WatchTheme.primaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        case .referencedCommit(_, let actor, let createdAt, let commit):
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(actor) · 关联提交")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.purple)
                                Text(commit.messageHeadline)
                                    .font(.caption)
                                    .foregroundStyle(WatchTheme.primaryText)
                                Text(commit.displaySHA)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(WatchTheme.secondaryText)
                                if let url = commit.htmlURL {
                                    Link("查看提交", destination: url)
                                        .font(.caption2)
                                }
                            }
                        }
                    }
                }
            }

            Section("补充评论") {
                TextField("输入补充信息", text: $comment, axis: .vertical)
                    .lineLimit(2...5)
                Button {
                    Task { await sendComment() }
                } label: {
                    HStack(spacing: 6) {
                        if isSending {
                            ProgressView()
                                .transition(.opacity)
                        }
                        Text(isSending ? "发送中…" : "发送")
                            .fontWeight(.semibold)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isSending)
                }
                .disabled(
                    comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || isSending
                )
            }

            Section {
                Button {
                    Task { await refresh() }
                } label: {
                    Label("刷新工单", systemImage: "arrow.clockwise")
                }
                .disabled(isLoading)
            }
        }
        .watchLibraryBackground()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isLoading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: timeline.count)
        .navigationTitle("工单 #\(ticket.issueNumber)")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: errorMessage)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isSending)
        .task {
            if snapshot == nil { await refresh() }
        }
    }

    private var statusColor: Color {
        switch currentStatus {
        case .triage: return .blue
        case .inProgress: return WatchTheme.accent
        case .blocked: return .orange
        case .resolved: return WatchTheme.connected
        case .closed, .unknown: return WatchTheme.secondaryText
        }
    }

    @MainActor
    private func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            snapshot = try await model.fetchStatus(ticket: ticket)
            WatchCompanionClient.shared.pushFeedbackSnapshot()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func sendComment() async {
        let body = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !isSending else { return }
        isSending = true
        errorMessage = nil
        defer { isSending = false }
        do {
            try await model.submitComment(ticket: ticket, body: body)
            comment = ""
            snapshot = try await model.fetchStatus(ticket: ticket)
            WatchCompanionClient.shared.pushFeedbackSnapshot()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct WatchFeedbackTicketRouteView: View {
    let issueNumber: Int

    var body: some View {
        if let ticket = FeedbackTicketStore.loadTickets().first(where: {
            $0.issueNumber == issueNumber
        }) {
            WatchFeedbackTicketDetailView(ticket: ticket)
        } else {
            List {
                VStack(alignment: .leading, spacing: 6) {
                    Text("本机已没有工单 #\(issueNumber)")
                        .font(.footnote.weight(.semibold))
                    Text("可从反馈助手中查看仍保存在本机的其他工单。")
                        .font(.caption)
                        .foregroundStyle(WatchTheme.secondaryText)
                }
            }
            .watchLibraryBackground()
            .navigationTitle("工单 #\(issueNumber)")
        }
    }
}
