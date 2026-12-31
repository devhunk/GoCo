#if os(iOS)
    import GoCoMusicKit
    import SwiftUI

    struct GoCoFeedbackComposeView: View {
        @ObservedObject private var bridge = WatchCompanionBridge.shared
        @ObservedObject private var cloud = CloudSyncEngine.shared
        @State private var category: FeedbackCategory = .playback
        @State private var selectedPrompts: Set<String> = []
        @State private var detail = ""
        @State private var title = ""
        @State private var expectedBehavior = ""
        @State private var extraContext = ""
        @State private var includeRunLog = true
        @State private var logSizeBytes = 0
        @State private var showsOptionalFields = false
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

        private var trimmedDetail: String {
            detail.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private var canSubmit: Bool {
            !trimmedDetail.isEmpty
                && composedDetail.count <= FeedbackService.maxDetailLength
                && title.count <= FeedbackService.maxTitleLength
                && !isSubmitting
        }

        private var logSizeDescription: String {
            ByteCountFormatter.string(fromByteCount: Int64(max(0, logSizeBytes)), countStyle: .file)
        }

        var body: some View {
            Group {
                if let submittedTicket {
                    successView(ticket: submittedTicket)
                        .transition(.opacity)
                } else {
                    formView
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: submittedTicket?.id)
            .navigationTitle("新建反馈")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .onAppear {
                guard !didTrackOpen else { return }
                didTrackOpen = true
                TelemetryManager.shared.track(.feedbackFunnel, properties: [
                    "action": .string("compose_opened"),
                ])
            }
            .task {
                logSizeBytes = await GoCoRunLog.fileSizeBytes()
            }
        }

        private var formView: some View {
            Form {
                Section {
                    Picker("问题类型", selection: $category) {
                        ForEach(FeedbackCategory.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.navigationLink)
                } footer: {
                    Text(category.shortSubtitle)
                        .contentTransition(reduceMotion ? .identity : .opacity)
                }

                Section("常见现象（选填）") {
                    ForEach(category.quickPrompts, id: \.self) { prompt in
                        let isSelected = selectedPrompts.contains(prompt)
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                                if isSelected {
                                    selectedPrompts.remove(prompt)
                                } else {
                                    selectedPrompts.insert(prompt)
                                }
                            }
                        } label: {
                            HStack {
                                Text(prompt)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(Theme.accent)
                                        .transition(reduceMotion ? .opacity : .scale(scale: 0.7).combined(with: .opacity))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .onChange(of: category) { _ in
                    selectedPrompts.removeAll()
                }

                Section {
                    TextField("描述遇到的问题或建议（必填）", text: $detail, axis: .vertical)
                        .lineLimit(4...8)
                } header: {
                    Text("详细描述")
                } footer: {
                    Text(
                        composedDetail.count > FeedbackService.maxDetailLength
                            ? "内容已超出 \(FeedbackService.maxDetailLength) 字上限"
                            : "连同所选现象共 \(composedDetail.count)/\(FeedbackService.maxDetailLength) 字"
                    )
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .foregroundStyle(
                        composedDetail.count > FeedbackService.maxDetailLength
                            ? .red
                            : .secondary
                    )
                    .animation(reduceMotion ? nil : AppAnimation.quick, value: composedDetail.count)
                    .animation(reduceMotion ? nil : AppAnimation.quick, value: composedDetail.count > FeedbackService.maxDetailLength)
                }

                Section("补充信息（选填）") {
                    DisclosureGroup("标题与预期表现", isExpanded: $showsOptionalFields) {
                        TextField("标题（留空自动生成）", text: $title)
                        TextField("预期表现（可选）", text: $expectedBehavior, axis: .vertical)
                        TextField("其他补充（可选）", text: $extraContext, axis: .vertical)
                    }
                }

                Section {
                    Toggle("附带运行日志", isOn: $includeRunLog)
                    Text("当前约 \(logSizeDescription)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : AppAnimation.quick, value: logSizeBytes)
                } footer: {
                    Text(
                        "\(FeedbackPlatform.current.displayName) 版本 \(aboutInfo.version)（构建 \(aboutInfo.build)）· 请勿提交密码或密钥。"
                    )
                }

                Section {
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .transition(.opacity)
                    }
                    Button {
                        Task { await submitFeedback() }
                    } label: {
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            if isSubmitting {
                                ProgressView()
                                    .transition(.opacity)
                                Text("正在提交…")
                                    .transition(.opacity)
                            } else {
                                Text("提交反馈")
                                    .fontWeight(.semibold)
                                    .transition(.opacity)
                            }
                            Spacer(minLength: 0)
                        }
                        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: isSubmitting)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .disabled(!canSubmit)
                    .animation(reduceMotion ? nil : AppAnimation.quick, value: canSubmit)
                }
            }
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: category)
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: errorMessage)
            .pageFormStyle()
        }

        private func successView(ticket: FeedbackTicket) -> some View {
            Form {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(.green)
                        Text("反馈已收到")
                            .font(.title3.weight(.bold))
                        Text("#\(ticket.issueNumber)")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.green)
                        Text("你可以在“我的反馈”中查看处理进度、开发者回复和关联提交。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }

                Section {
                    NavigationLink {
                        GoCoFeedbackDetailView(ticket: ticket)
                    } label: {
                        Label("查看反馈", systemImage: "arrow.right.circle")
                    }
                    Button {
                        submittedTicket = nil
                        selectedPrompts.removeAll()
                        detail = ""
                        title = ""
                        expectedBehavior = ""
                        extraContext = ""
                        errorMessage = nil
                    } label: {
                        Label("继续反馈", systemImage: "square.and.pencil")
                    }
                }
            }
            .pageFormStyle()
        }

        @MainActor
        private func submitFeedback() async {
            guard canSubmit else { return }
            isSubmitting = true
            errorMessage = nil
            defer { isSubmitting = false }

            let extra: [String: String] = [
                "watchReachable": bridge.isReachable ? "yes" : "no",
                "cloudSyncEnabled": cloud.isEnabled ? "yes" : "no",
            ]

            let draft = FeedbackDraft(
                category: category,
                title: title,
                detail: composedDetail,
                reproductionSteps: nil,
                expectedBehavior: expectedBehavior,
                actualBehavior: nil,
                extraContext: extraContext
            )
            do {
                submittedTicket = try await FeedbackCenterModel.shared.submit(
                    draft: draft,
                    includeRunLog: includeRunLog,
                    extraContext: extra
                )
                await FeedbackPushManager.shared.prepareForFeedbackUpdates()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
#endif
