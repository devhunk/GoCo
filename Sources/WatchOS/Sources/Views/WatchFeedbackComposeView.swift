import GoCoMusicKit
import SwiftUI

struct WatchFeedbackComposeView: View {
    let category: FeedbackCategory

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var companionClient: WatchCompanionClient
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var accountStore: WatchAccountStore
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator

    @State private var selectedPrompts: Set<String> = []
    @State private var detail = ""
    @State private var title = ""
    @State private var expectedBehavior = ""
    @State private var extraContext = ""
    @State private var includeRunLog = true
    @State private var isSubmitting = false
    @State private var submittedTicket: FeedbackTicket?
    @State private var errorMessage: String?
    @State private var didTrackOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let aboutInfo = AppAboutInfo()

    private var composedDetail: String {
        FeedbackMessageComposer.compose(
            orderedPrompts: category.quickPrompts,
            selectedPrompts: selectedPrompts,
            note: detail
        )
    }

    private var isOverLimit: Bool {
        composedDetail.count > FeedbackService.maxDetailLength
    }

    private var canSubmit: Bool {
        !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isOverLimit
            && title.count <= FeedbackService.maxTitleLength
            && !isSubmitting
    }

    var body: some View {
        Group {
            if let submittedTicket {
                successView(ticket: submittedTicket)
                    .transition(.opacity)
            } else {
                form
                    .transition(.opacity)
            }
        }
        .watchLibraryBackground()
        .navigationTitle("新建反馈")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: submittedTicket != nil)
        .onAppear {
            guard !didTrackOpen else { return }
            didTrackOpen = true
            TelemetryManager.shared.track(.feedbackFunnel, properties: [
                "action": .string("compose_opened"),
                "category": .string(category.rawValue),
            ])
        }
    }

    private var form: some View {
        Form {
            Section {
                HStack {
                    Text("问题类型")
                    Spacer(minLength: 8)
                    Text(category.title)
                        .font(.caption)
                        .foregroundStyle(WatchTheme.secondaryText)
                }
                .font(.footnote)
                .accessibilityElement(children: .combine)
            }

            Section {
                TextField("描述遇到的问题或建议（必填）", text: $detail, axis: .vertical)
                    .lineLimit(3...7)
                    .accessibilityLabel("详细描述，必填")
            } header: {
                Text("详细描述")
            } footer: {
                Text(
                    isOverLimit
                        ? "内容已超出 \(FeedbackService.maxDetailLength) 字上限（当前 \(composedDetail.count) 字）"
                        : "连同所选现象共 \(composedDetail.count)/\(FeedbackService.maxDetailLength) 字"
                )
                .font(.caption2)
                .foregroundStyle(isOverLimit ? Color.red : WatchTheme.secondaryText)
                .monospacedDigit()
                .contentTransition(reduceMotion ? .opacity : .numericText())
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isOverLimit)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: composedDetail.count)
            }

            Section("常见现象（选填）") {
                ForEach(category.quickPrompts, id: \.self) { prompt in
                    let selected = selectedPrompts.contains(prompt)
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            if selected {
                                selectedPrompts.remove(prompt)
                            } else {
                                selectedPrompts.insert(prompt)
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(
                                    selected ? WatchTheme.accent : WatchTheme.secondaryText
                                )
                            Text(prompt)
                                .font(.footnote.weight(selected ? .semibold : .regular))
                                .foregroundStyle(WatchTheme.primaryText)
                            Spacer(minLength: 0)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selected)
                }
            }

            Section("补充信息（选填）") {
                TextField("标题（留空自动生成）", text: $title)
                TextField("预期表现", text: $expectedBehavior, axis: .vertical)
                TextField("其他补充", text: $extraContext, axis: .vertical)
            }

            Section {
                Toggle("附带运行日志", isOn: $includeRunLog)
                    .accessibilityHint("提交时附带脱敏运行日志")
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .transition(.opacity)
                }
                Button {
                    Task { await submitFeedback() }
                } label: {
                    HStack(spacing: 6) {
                        Spacer(minLength: 0)
                        if isSubmitting {
                            ProgressView()
                                .transition(.opacity)
                        }
                        Text(isSubmitting ? "正在提交…" : "提交反馈")
                            .fontWeight(.semibold)
                            .contentTransition(reduceMotion ? .opacity : .opacity)
                        Spacer(minLength: 0)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isSubmitting)
                }
                .buttonStyle(.borderedProminent)
                .tint(WatchTheme.accent)
                .disabled(!canSubmit)
                .listRowBackground(Color.clear)
            } footer: {
                Text("版本 \(aboutInfo.version)（\(aboutInfo.build)）· 请勿提交密码或密钥")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: errorMessage)
    }

    private func successView(ticket: FeedbackTicket) -> some View {
        List {
            Section {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(WatchTheme.connected)
                    Text("反馈已收到")
                        .font(.headline)
                    Text("#\(ticket.issueNumber)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(WatchTheme.connected)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }

            Section {
                NavigationLink {
                    WatchFeedbackTicketDetailView(ticket: ticket)
                } label: {
                    Label("查看反馈", systemImage: "arrow.right.circle")
                }
                Button("完成") {
                    dismiss()
                }
                Button("继续反馈") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        submittedTicket = nil
                        selectedPrompts.removeAll()
                        detail = ""
                        title = ""
                        expectedBehavior = ""
                        extraContext = ""
                        errorMessage = nil
                    }
                }
            }
        }
    }

    @MainActor
    private func submitFeedback() async {
        guard canSubmit else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            isSubmitting = true
        }
        errorMessage = nil
        defer {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                isSubmitting = false
            }
        }

        let platforms = accountStore.signedInProviders
            .map(\.rawValue)
            .sorted()
            .joined(separator: ",")
        let extra: [String: String] = [
            "iphoneReachable": companionClient.isReachable ? "yes" : "no",
            "offlineTrackCount": String(offlineManager.items.count),
            "signedInPlatforms": platforms.isEmpty ? "none" : platforms,
            "speakerPlaybackMode": coordinator.speakerPlaybackMode.rawValue,
        ]
        let draft = FeedbackDraft(
            category: category,
            title: title,
            detail: composedDetail,
            reproductionSteps: "",
            expectedBehavior: expectedBehavior,
            actualBehavior: "",
            extraContext: extraContext
        )
        do {
            submittedTicket = try await FeedbackCenterModel.shared.submit(
                draft: draft,
                includeRunLog: includeRunLog,
                extraContext: extra
            )
            await FeedbackPushManager.shared.prepareForFeedbackUpdates()
            WatchCompanionClient.shared.pushFeedbackSnapshot()
        } catch {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                errorMessage = error.localizedDescription
            }
        }
    }
}
