#if os(iOS)
import GoCoMusicKit
import SwiftUI
import UIKit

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
    @ObservedObject private var push = FeedbackPushManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var didTrackOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        List {
            Section {
                introCard
            }

            notificationSection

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
                    .transition(.opacity)
                } else {
                    ForEach(model.tickets) { ticket in
                        NavigationLink {
                            GoCoFeedbackDetailView(ticket: ticket)
                        } label: {
                            FeedbackTicketRow(ticket: ticket)
                        }
                        .transition(.opacity)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                withAnimation(reduceMotion ? nil : AppAnimation.standard) {
                                    model.deleteTicket(ticket)
                                }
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
                    ZStack {
                        ProgressView()
                            .controlSize(.small)
                            .opacity(model.isRefreshing ? 1 : 0)
                        if !model.isRefreshing && !model.tickets.isEmpty {
                            Button {
                                Task { await model.refreshAll() }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(.borderless)
                            .transition(.opacity.combined(with: .scale(scale: 0.8)))
                            .accessibilityLabel("刷新反馈")
                        }
                    }
                    .animation(reduceMotion ? nil : AppAnimation.quick, value: model.isRefreshing)
                }
                .textCase(nil)
            }

        }
        .animation(reduceMotion ? nil : AppAnimation.standard, value: model.tickets.isEmpty)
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
        .onAppear {
            guard !didTrackOpen else { return }
            didTrackOpen = true
            TelemetryManager.shared.track(.feedbackFunnel, properties: [
                "action": .string("center_opened"),
            ])
        }
        .task {
            model.reload()
            await push.refreshRegistrationIfAuthorized()
            await deviceMessages.checkMessages()
            _ = deviceMessages.presentIfPossible()
            await model.refreshTicketsOnLaunch()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task { await push.refreshRegistrationIfAuthorized() }
            }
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
            Text("每条反馈会生成一个工单。你可以在同一工单补充信息；开启系统通知后，开发者回复、标记已解决或关闭工单时会直接提醒。")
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

    @ViewBuilder
    private var notificationSection: some View {
        Section {
            switch push.authorizationStatus {
            case .notDetermined:
                Button {
                    Task { await push.requestAuthorizationAndRegister() }
                } label: {
                    Label("开启工单推送", systemImage: "bell.badge")
                }
            case .denied:
                Button {
                    openNotificationSettings()
                } label: {
                    Label("在系统设置中允许通知", systemImage: "gear")
                }
            case .authorized, .provisional:
                if push.isRemotePushActive {
                    Label("工单推送已开启", systemImage: "bell.badge.fill")
                        .foregroundStyle(.green)
                } else {
                    Button {
                        Task { await push.prepareForFeedbackUpdates() }
                    } label: {
                        Label("正在开启工单推送，点此重试", systemImage: "bell.badge")
                    }
                }
            }
        } header: {
            Text("系统通知")
        } footer: {
            Text("开发者回复、标记已解决或关闭工单时，会通过系统通知提醒；点击可直接打开对应工单。")
        }
    }

    private func openNotificationSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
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
