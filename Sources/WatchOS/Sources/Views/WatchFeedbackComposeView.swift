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
    @State private var reproductionSteps = ""
    @State private var expectedBehavior = ""
    @State private var actualBehavior = ""
    @State private var extraContext = ""
    @State private var includeRunLog = true
    @State private var isSubmitting = false
    @State private var submittedTicket: FeedbackTicket?
    @State private var errorMessage: String?
    @State private var didTrackOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var composedDetail: String {
        FeedbackMessageComposer.compose(
            orderedPrompts: category.quickPrompts,
            selectedPrompts: selectedPrompts,
            note: detail
        )
    }

    private var canSubmit: Bool {
        !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && composedDetail.count <= FeedbackService.maxDetailLength
            && title.count <= FeedbackService.maxTitleLength
            && !isSubmitting
    }

    var body: some View {
        Group {
            if let submittedTicket {
                successView(ticket: submittedTicket)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.95)))
            } else {
                form
                    .transition(.opacity)
            }
        }
        .watchLibraryBackground()
        .navigationTitle(category.title)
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
        List {
            Section {
                TextField("轻点听写或输入详细描述", text: $detail, axis: .vertical)
                    .lineLimit(3...7)
                    .accessibilityLabel("详细描述，必填")
            } header: {
                Text("详细描述")
            } footer: {
                Text(
                    composedDetail.count > FeedbackService.maxDetailLength
                        ? "内容已超出 \(FeedbackService.maxDetailLength) 字上限"
                        : "必填"
                )
                .font(.caption2)
                .foregroundStyle(
                    composedDetail.count > FeedbackService.maxDetailLength
                        ? .red
                        : WatchTheme.secondaryText
                )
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
                                    selected ? tint(for: category) : WatchTheme.secondaryText
                                )
                                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                                .symbolEffectsRemoved(reduceMotion)
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selected)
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
                TextField("可复现步骤", text: $reproductionSteps, axis: .vertical)
                TextField("预期行为", text: $expectedBehavior, axis: .vertical)
                TextField("实际行为", text: $actualBehavior, axis: .vertical)
                TextField("其他补充", text: $extraContext, axis: .vertical)
            }

            Section {
                Toggle("附带运行日志", isOn: $includeRunLog)
                    .accessibilityHint("开启后将附带运行日志")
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
                            Text("正在提交…")
                        } else {
                            Text("提交反馈")
                                .fontWeight(.semibold)
                        }
                        Spacer(minLength: 0)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isSubmitting)
                }
                .buttonStyle(.borderedProminent)
                .tint(WatchTheme.accent)
                .disabled(!canSubmit)
                .listRowBackground(Color.clear)
            } footer: {
                Text("日志已脱敏。提交后可在“我的反馈”查看进展。")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
            }
        }
    }

    private func successView(ticket: FeedbackTicket) -> some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 34))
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
                    Label("查看工单", systemImage: "arrow.right.circle")
                }
                Button("完成") {
                    dismiss()
                }
                Button("再提一条") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        submittedTicket = nil
                        selectedPrompts.removeAll()
                        detail = ""
                        title = ""
                        reproductionSteps = ""
                        expectedBehavior = ""
                        actualBehavior = ""
                        extraContext = ""
                        errorMessage = nil
                    }
                }
            }
        }
    }

    private func tint(for category: FeedbackCategory) -> Color {
        switch category {
        case .playback: return WatchTheme.accent
        case .syncOffline: return .blue
        case .searchLyrics: return .purple
        case .accountPlugin: return .orange
        case .suggestion: return .yellow
        case .other: return .gray
        }
    }

    @MainActor
    private func submitFeedback() async {
        guard canSubmit else { return }
        isSubmitting = true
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
            reproductionSteps: reproductionSteps,
            expectedBehavior: expectedBehavior,
            actualBehavior: actualBehavior,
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
