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
        append("详细描述", ticket.submittedDetail)
        append("可复现步骤", ticket.submittedReproductionSteps)
        append("预期表现", ticket.submittedExpectedBehavior)
        append("实际行为", ticket.submittedActualBehavior)
        append("补充信息", ticket.submittedExtraContext)
        return fields
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Label(currentStatus.title, systemImage: currentStatus.systemImage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(statusColor)
                    Text(snapshot?.title ?? ticket.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(WatchTheme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if let date = snapshot?.updatedAt ?? ticket.lastKnownUpdatedAt {
                        Text("更新于 \(date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                    }
                }
                .accessibilityElement(children: .combine)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: currentStatus)

                if let labels = snapshot?.labels, !labels.isEmpty {
                    Text(labels.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                        .lineLimit(2)
                        .transition(.opacity)
                }

                if let url = snapshot?.publicURL ?? ticket.publicURL {
                    Link("在浏览器查看", destination: url)
                        .font(.caption)
                        .transition(.opacity)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
            }

            if !submittedFields.isEmpty {
                Section("反馈内容") {
                    ForEach(Array(submittedFields.enumerated()), id: \.offset) { _, field in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(field.0)
                                .font(.caption2)
                                .foregroundStyle(WatchTheme.secondaryText)
                            Text(field.1)
                                .font(.caption)
                                .foregroundStyle(WatchTheme.primaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            Section("处理动态") {
                if timeline.isEmpty {
                    Text(isLoading ? "正在刷新…" : "暂无处理动态")
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                        .contentTransition(reduceMotion ? .opacity : .opacity)
                        .transition(.opacity)
                } else {
                    ForEach(timeline) { event in
                        switch event {
                        case .comment(let comment):
                            VStack(alignment: .leading, spacing: 3) {
                                Text(comment.isDeveloper ? "开发者 · \(comment.author)" : comment.author)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(
                                        comment.isDeveloper ? WatchTheme.connected : WatchTheme.accent
                                    )
                                Text(comment.body)
                                    .font(.caption)
                                    .foregroundStyle(WatchTheme.primaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(comment.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(WatchTheme.secondaryText)
                            }
                        case .referencedCommit(_, let actor, let createdAt, let commit):
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(actor) · 关联提交")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(WatchTheme.secondaryText)
                                Text(commit.messageHeadline)
                                    .font(.caption)
                                    .foregroundStyle(WatchTheme.primaryText)
                                HStack {
                                    Text(commit.displaySHA)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(WatchTheme.secondaryText)
                                    Spacer(minLength: 4)
                                    if let url = commit.htmlURL {
                                        Link("查看", destination: url)
                                            .font(.caption2)
                                    }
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
                        Spacer(minLength: 0)
                        if isSending {
                            ProgressView()
                                .transition(.opacity)
                        }
                        Text(isSending ? "发送中…" : "发送")
                            .fontWeight(.semibold)
                            .contentTransition(reduceMotion ? .opacity : .opacity)
                        Spacer(minLength: 0)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isSending)
                }
                .buttonStyle(.borderedProminent)
                .tint(WatchTheme.accent)
                .disabled(
                    comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || isSending
                )
            }
        }
        .watchLibraryBackground()
        .navigationTitle("反馈 #\(ticket.issueNumber)")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await refresh() }
                } label: {
                    ZStack {
                        if isLoading {
                            ProgressView()
                                .transition(.opacity)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .transition(.opacity)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isLoading)
                }
                .disabled(isLoading)
                .accessibilityLabel("刷新反馈")
            }
        }
        .refreshable {
            await refresh()
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: errorMessage)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: timeline.map(\.id))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isLoading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: snapshot?.labels ?? [])
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: (snapshot?.publicURL ?? ticket.publicURL) != nil)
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
                    Text("本机已无反馈 #\(issueNumber)")
                        .font(.footnote.weight(.semibold))
                    Text("可在“问题反馈”中查看其他反馈记录。")
                        .font(.caption)
                        .foregroundStyle(WatchTheme.secondaryText)
                }
            }
            .watchLibraryBackground()
            .navigationTitle("反馈 #\(issueNumber)")
        }
    }
}
