#if os(iOS)
import GoCoMusicKit
import SwiftUI

extension FeedbackCategory {
    var feedbackAccentTint: Color {
        switch self {
        case .playback: return Theme.accent
        case .syncOffline: return .blue
        case .searchLyrics: return .purple
        case .accountPlugin: return .orange
        case .suggestion: return .yellow
        case .other: return .gray
        }
    }
}

struct GoCoFeedbackView: View {
    @ObservedObject private var model = FeedbackCenterModel.shared
    @ObservedObject private var deviceMessages = FeedbackDeviceMessageManager.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        List {
            Section {
                introCard
            }

            Section {
                NavigationLink {
                    GoCoFeedbackComposeView()
                } label: {
                    Label("新建反馈", systemImage: "square.and.pencil")
                        .font(.body.weight(.semibold))
                }
            } footer: {
                Text("提交问题或建议，并在应用内追踪处理进度、回复和关联提交。")
            }

            Section {
                if model.tickets.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "tray")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("暂无反馈记录")
                            .font(.subheadline.weight(.medium))
                        Text("提交后会在这里显示工单状态和开发动态。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                } else {
                    ForEach(model.tickets) { ticket in
                        NavigationLink {
                            GoCoFeedbackDetailView(ticket: ticket)
                        } label: {
                            FeedbackTicketRow(ticket: ticket)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                model.deleteTicket(ticket)
                            } label: {
                                Label("从列表移除", systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("我的反馈")
                    Spacer()
                    if model.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else if !model.tickets.isEmpty {
                        Button {
                            Task { await model.refreshAll() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("刷新反馈")
                    }
                }
            }

        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.LikedMusic.groupedBackground(colorScheme).ignoresSafeArea())
        .navigationTitle("反馈助手")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .refreshable {
            await model.refreshAll()
        }
        .task {
            model.reload()
            await deviceMessages.checkMessages()
            _ = deviceMessages.presentIfPossible()
            await model.refreshTicketsOnLaunch()
        }
        .sheet(item: deviceMessageBinding) { message in
            NavigationStack {
                GoCoDeviceMessageView(message: message, manager: deviceMessages)
            }
        }
    }

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("反馈与处理进度", systemImage: "bubble.left.and.text.bubble.right.fill")
                .font(.headline)
                .foregroundStyle(Theme.accent)
            Text("每条反馈会生成一个工单。你可以在同一工单补充信息，开发者回复、状态变化或关联提交会在刷新后显示，并可在通知权限允许时提醒。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("本机保存工单编号、访问凭据、最近状态和提交时填写的内容；反馈正文与评论会进入开发者私有仓库。请不要填写密码、密钥或验证码。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .listRowBackground(Color.clear)
    }

    private var deviceMessageBinding: Binding<FeedbackDeviceMessage?> {
        Binding(
            get: { deviceMessages.currentMessage },
            set: { value in
                if value == nil {
                    deviceMessages.postpone()
                }
            }
        )
    }
}

private struct FeedbackTicketRow: View {
    let ticket: FeedbackTicket

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(statusColor.opacity(0.14))
                Image(systemName: ticket.lastKnownStatus.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusColor)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("#\(ticket.issueNumber)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(ticket.category.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(ticket.lastKnownStatus.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(statusColor)
                }
                Text(ticket.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if let date = ticket.lastKnownUpdatedAt ?? ticket.lastCheckedAt {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private var statusColor: Color {
        switch ticket.lastKnownStatus {
        case .triage: return .blue
        case .inProgress: return Theme.accent
        case .blocked: return .orange
        case .resolved: return .green
        case .closed: return .secondary
        case .unknown: return .gray
        }
    }
}
#endif
