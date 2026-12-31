#if os(iOS)
import GoCoMusicKit
import SwiftUI

struct GoCoFeedbackDetailView: View {
    let ticket: FeedbackTicket

    @ObservedObject private var model = FeedbackCenterModel.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var snapshot: FeedbackStatusSnapshot?
    @State private var isLoading = false
    @State private var isSendingComment = false
    @State private var commentDraft = ""
    @State private var errorMessage: String?
    @State private var refreshRequestID = UUID()
    @State private var commentRequestID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var currentStatus: FeedbackTicketStatus {
        snapshot?.status ?? ticket.lastKnownStatus
    }

    private var currentTitle: String {
        snapshot?.title ?? ticket.title
    }

    private var timelineEvents: [FeedbackTimelineEvent] {
        (snapshot?.timelineEvents ?? []).sorted { lhs, rhs in
            lhs.createdAt == rhs.createdAt
                ? lhs.id < rhs.id
                : lhs.createdAt < rhs.createdAt
        }
    }

    private var submittedFields: [(label: String, value: String)] {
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
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard
                submittedCard
                timelineSection
                commentComposer
            }
            .frame(maxWidth: 620)
            .padding(.horizontal, 18)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.LikedMusic.groupedBackground(colorScheme).ignoresSafeArea())
        .navigationTitle("反馈 #\(ticket.issueNumber)")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await refresh() }
                } label: {
                    ZStack {
                        ProgressView()
                            .opacity(isLoading ? 1 : 0)
                        Image(systemName: "arrow.clockwise")
                            .opacity(isLoading ? 0 : 1)
                    }
                    .animation(reduceMotion ? nil : AppAnimation.quick, value: isLoading)
                }
                .disabled(isLoading)
                .accessibilityLabel("刷新反馈")
            }
        }
        .refreshable {
            await refresh()
        }
        .task(id: ticket.id) {
            snapshot = nil
            commentDraft = ""
            errorMessage = nil
            isLoading = false
            isSendingComment = false
            commentRequestID = nil
            await refresh(force: true)
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: currentStatus.systemImage)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .modifier(PlayerSymbolTransition(symbol: currentStatus.systemImage))
                    .frame(width: 36, height: 36)
                    .background(statusColor.opacity(0.12), in: Circle())

                VStack(alignment: .leading, spacing: 4) {
                    Text(currentStatus.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(statusColor)
                        .contentTransition(reduceMotion ? .identity : .opacity)
                        .animation(reduceMotion ? nil : AppAnimation.standard, value: currentStatus)
                    Text(currentTitle)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            if let updatedAt = snapshot?.updatedAt ?? ticket.lastKnownUpdatedAt {
                Label(
                    updatedAt.formatted(date: .abbreviated, time: .shortened),
                    systemImage: "clock"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .transition(.opacity)
            }

            if let labels = snapshot?.labels, !labels.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(labels, id: \.self) { label in
                            Text(label)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.secondary.opacity(0.10), in: Capsule())
                        }
                    }
                }
                .transition(.opacity)
            }

            if let url = snapshot?.publicURL ?? ticket.publicURL {
                Link(destination: url) {
                    Label("查看反馈链接", systemImage: "link")
                        .font(.footnote.weight(.medium))
                }
                .transition(.opacity)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .transition(.opacity)
            }
        }
        .padding(16)
        .background(
            Theme.LikedMusic.surface(colorScheme),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: errorMessage)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: snapshot?.labels ?? [])
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: (snapshot?.publicURL ?? ticket.publicURL) != nil)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: currentStatus)
    }

    private var submittedCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("反馈内容")
                .font(.headline)
            ForEach(Array(submittedFields.enumerated()), id: \.offset) { _, field in
                VStack(alignment: .leading, spacing: 4) {
                    Text(field.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(field.value)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if field.label != submittedFields.last?.label {
                    Divider()
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Theme.LikedMusic.surface(colorScheme),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private var timelineSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("处理动态")
                    .font(.headline)
                Spacer()
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : AppAnimation.quick, value: isLoading)

            if timelineEvents.isEmpty {
                Text(isLoading ? "正在读取最新进展…" : "尚无评论或状态更新。")
                    .contentTransition(reduceMotion ? .identity : .opacity)
                    .animation(reduceMotion ? nil : AppAnimation.quick, value: isLoading)
                    .transition(.opacity)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(timelineEvents) { event in
                    switch event {
                    case .comment(let comment):
                        commentRow(comment)
                    case .referencedCommit(let id, let actor, let createdAt, let commit):
                        commitRow(
                            id: id,
                            actor: actor,
                            createdAt: createdAt,
                            commit: commit
                        )
                    }
                }
            }
        }
        .padding(16)
        .background(
            Theme.LikedMusic.surface(colorScheme),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .animation(reduceMotion ? nil : AppAnimation.standard, value: timelineEvents.isEmpty)
        .animation(reduceMotion ? nil : AppAnimation.standard, value: timelineEvents.count)
    }

    private func commentRow(_ comment: FeedbackComment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(comment.author)
                    .font(.caption.weight(.semibold))
                if comment.isDeveloper {
                    Label("开发者", systemImage: "checkmark.seal.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.14), in: Capsule())
                }
                Spacer(minLength: 8)
                Text(comment.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            FeedbackMarkdownText(content: comment.body)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (comment.isDeveloper ? Color.green : Color.blue).opacity(0.07),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(comment.isDeveloper ? Color.green : Color.blue)
                .frame(width: 3)
                .padding(.vertical, 8)
                .padding(.leading, 4)
        }
    }

    private func commitRow(
        id: String,
        actor: String,
        createdAt: Date,
        commit: FeedbackReferencedCommit
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(actor.isEmpty ? "开发者" : actor)
                    .font(.caption.weight(.semibold))
                Label("关联提交", systemImage: "arrow.triangle.branch")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.purple)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.purple.opacity(0.14), in: Capsule())
                Spacer(minLength: 8)
                Text(createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(commit.messageHeadline)
                .font(.footnote.weight(.semibold))
            HStack(spacing: 8) {
                Text(commit.displaySHA)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                if commit.verified {
                    Label("已验证", systemImage: "checkmark.seal.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.green)
                }
                if let url = commit.htmlURL {
                    Spacer()
                    Link("查看", destination: url)
                        .font(.caption.weight(.semibold))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.purple.opacity(0.07),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private var commentComposer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("补充评论")
                .font(.headline)
            Text("评论会追加至同一条反馈，开发者回复将在刷新后显示在处理动态中。")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("补充信息或回复开发者", text: $commentDraft, axis: .vertical)
                .lineLimit(3...7)
                .textFieldStyle(.plain)
                .padding(12)
                .background(
                    Color.secondary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            Button {
                Task { await sendComment() }
            } label: {
                HStack(spacing: 6) {
                    if isSendingComment {
                        ProgressView()
                            .transition(.opacity)
                    }
                    Text(isSendingComment ? "正在发送…" : "发送评论")
                        .contentTransition(reduceMotion ? .identity : .opacity)
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .animation(reduceMotion ? nil : AppAnimation.standard, value: isSendingComment)
            .animation(reduceMotion ? nil : AppAnimation.quick,
                       value: commentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .disabled(
                commentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || isSendingComment
            )
        }
        .padding(16)
        .background(
            Theme.LikedMusic.surface(colorScheme),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private var statusColor: Color {
        switch currentStatus {
        case .triage: return .blue
        case .inProgress: return Theme.accent
        case .blocked: return .orange
        case .resolved: return .green
        case .closed: return .secondary
        case .unknown: return .gray
        }
    }

    @MainActor
    private func refresh(force: Bool = false) async {
        guard force || !isLoading else { return }
        let targetTicket = ticket
        let requestID = UUID()
        refreshRequestID = requestID
        isLoading = true
        errorMessage = nil
        defer {
            if refreshRequestID == requestID {
                isLoading = false
            }
        }
        do {
            let fetched = try await model.fetchStatus(ticket: targetTicket)
            guard !Task.isCancelled, refreshRequestID == requestID, ticket.id == targetTicket.id else { return }
            snapshot = fetched
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, refreshRequestID == requestID, ticket.id == targetTicket.id else { return }
            if (error as? URLError)?.code == .cancelled { return }
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func sendComment() async {
        let body = commentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !isSendingComment else { return }
        let targetTicket = ticket
        let requestID = UUID()
        commentRequestID = requestID
        isSendingComment = true
        errorMessage = nil
        defer {
            if commentRequestID == requestID {
                isSendingComment = false
            }
        }
        do {
            try await model.submitComment(ticket: targetTicket, body: body)
            guard commentRequestID == requestID, ticket.id == targetTicket.id else { return }
            if commentDraft.trimmingCharacters(in: .whitespacesAndNewlines) == body {
                commentDraft = ""
            }
            let fetched = try await model.fetchStatus(ticket: targetTicket)
            guard commentRequestID == requestID, ticket.id == targetTicket.id else { return }
            snapshot = fetched
        } catch is CancellationError {
            return
        } catch {
            guard commentRequestID == requestID, ticket.id == targetTicket.id else { return }
            if (error as? URLError)?.code == .cancelled { return }
            errorMessage = error.localizedDescription
        }
    }
}

struct FeedbackMarkdownText: View {
    let content: String

    var body: some View {
        if let attributed = try? AttributedString(markdown: content) {
            Text(attributed)
                .textSelection(.enabled)
        } else {
            Text(content)
                .textSelection(.enabled)
        }
    }
}
#endif
