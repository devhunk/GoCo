#if os(iOS)
    import GoCoMusicKit
    import SwiftUI

    struct GoCoFeedbackComposeView: View {
        #if os(iOS)
            @ObservedObject private var bridge = WatchCompanionBridge.shared
            @ObservedObject private var cloud = CloudSyncEngine.shared
        #endif
        @Environment(\.colorScheme) private var colorScheme
        @State private var category: FeedbackCategory = .playback
        @State private var selectedPrompts: Set<String> = []
        @State private var detail = ""
        @State private var title = ""
        @State private var reproductionSteps = ""
        @State private var expectedBehavior = ""
        @State private var actualBehavior = ""
        @State private var extraContext = ""
        @State private var includeRunLog = true
        @State private var logSizeBytes = 0
        @State private var showsOptionalFields = false
        @State private var isSubmitting = false
        @State private var submittedTicket: FeedbackTicket?
        @State private var errorMessage: String?
        @State private var didTrackOpen = false

        private let aboutInfo = AppAboutInfo()
        private let twoColumnGrid = [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10),
        ]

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
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let submittedTicket {
                        successCard(ticket: submittedTicket)
                    } else {
                        categorySection
                        promptsSection
                        detailSection
                        optionalSection
                        diagnosticsSection
                        submitSection
                    }
                }
                .frame(maxWidth: 544)
                .padding(.horizontal, 18)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.LikedMusic.groupedBackground(colorScheme).ignoresSafeArea())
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

        private var categorySection: some View {
            VStack(alignment: .leading, spacing: 10) {
                Text("问题类型")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)

                LazyVGrid(columns: twoColumnGrid, spacing: 10) {
                    ForEach(FeedbackCategory.allCases) { item in
                        let isSelected = category == item
                        Button {
                            if category != item {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    category = item
                                    selectedPrompts.removeAll()
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(
                                            item.feedbackAccentTint.opacity(
                                                isSelected ? 0.22 : 0.14))
                                    Image(systemName: item.systemImage)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(item.feedbackAccentTint)
                                }
                                .frame(width: 32, height: 32)
                                .accessibilityHidden(true)

                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Spacer(minLength: 0)

                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                isSelected
                                    ? Theme.LikedMusic.selection(colorScheme)
                                    : Theme.LikedMusic.surface(colorScheme),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(
                                        isSelected ? Theme.accent : Color.primary.opacity(0.06),
                                        lineWidth: isSelected ? 1.5 : 1
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
        }

        private var promptsSection: some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("发生现象")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("支持多选")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                ZStack(alignment: .top) {
                    LazyVGrid(columns: twoColumnGrid, spacing: 8) {
                        ForEach(category.quickPrompts, id: \.self) { prompt in
                            let isSelected = selectedPrompts.contains(prompt)
                            Button {
                                withAnimation(.easeInOut(duration: 0.14)) {
                                    if isSelected {
                                        selectedPrompts.remove(prompt)
                                    } else {
                                        selectedPrompts.insert(prompt)
                                    }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.caption2.weight(.bold))
                                    }
                                    Text(prompt)
                                        .font(.caption.weight(isSelected ? .semibold : .medium))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                }
                                .foregroundStyle(isSelected ? .white : .primary)
                                .frame(maxWidth: .infinity, minHeight: 36)
                                .padding(.horizontal, 10)
                                .background(
                                    isSelected ? Theme.accent : Color.secondary.opacity(0.12),
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .id(category)
                    .transition(.opacity)
                }
            }
            .padding(16)
            .background(
                Theme.LikedMusic.surface(colorScheme),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }

        private var detailSection: some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("详细描述")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(composedDetail.count)/\(FeedbackService.maxDetailLength)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(
                            composedDetail.count > FeedbackService.maxDetailLength
                                ? .red
                                : .secondary
                        )
                }

                TextField(
                    "请描述遇到的问题、复现步骤或建议（必填）",
                    text: $detail,
                    axis: .vertical
                )
                .lineLimit(4...8)
                .textFieldStyle(.plain)
                .padding(12)
                .background(
                    Color.secondary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            }
            .padding(16)
            .background(
                Theme.LikedMusic.surface(colorScheme),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }

        private var optionalSection: some View {
            DisclosureGroup(isExpanded: $showsOptionalFields) {
                VStack(alignment: .leading, spacing: 12) {
                    optionalField("标题（留空自动生成）", text: $title, axis: .horizontal)
                    optionalField("可复现步骤（可选）", text: $reproductionSteps)
                    optionalField("预期行为（可选）", text: $expectedBehavior)
                    optionalField("实际行为（可选）", text: $actualBehavior)
                    optionalField("补充信息（可选）", text: $extraContext)
                }
                .padding(.top, 10)
            } label: {
                Text("补充标题与复现细节（选填）")
                    .font(.subheadline.weight(.semibold))
            }
            .padding(16)
            .background(
                Theme.LikedMusic.surface(colorScheme),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }

        private func optionalField(
            _ prompt: String,
            text: Binding<String>,
            axis: Axis = .vertical
        ) -> some View {
            TextField(prompt, text: text, axis: axis)
                .lineLimit(axis == .vertical ? 3...6 : 1...1)
                .textFieldStyle(.plain)
                .padding(10)
                .background(
                    Color.secondary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
        }

        private var diagnosticsSection: some View {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: $includeRunLog) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("附带运行日志")
                            .font(.subheadline.weight(.semibold))
                        Text("当前约 \(logSizeDescription)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(Theme.accent)

                Divider()

                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(
                        "\(FeedbackPlatform.current.displayName) 版本 \(aboutInfo.version)（构建 \(aboutInfo.build)）"
                    )
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .background(
                Theme.LikedMusic.surface(colorScheme),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }

        private var submitSection: some View {
            VStack(alignment: .leading, spacing: 12) {
                if let errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(
                        Color.red.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                }

                Button {
                    Task { await submitFeedback() }
                } label: {
                    HStack(spacing: 8) {
                        if isSubmitting {
                            ProgressView()
                                .tint(.white)
                            Text("正在提交…")
                        } else {
                            Text("提交反馈")
                                .fontWeight(.semibold)
                        }
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(
                        Theme.accent,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .opacity(canSubmit ? 1 : 0.45)
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
            }
        }

        private func successCard(ticket: FeedbackTicket) -> some View {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color.green.opacity(0.14))
                        .frame(width: 72, height: 72)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.green)
                }
                .padding(.top, 8)

                Text("反馈已收到")
                    .font(.title3.weight(.bold))

                Text("反馈 #\(ticket.issueNumber)")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color.green.opacity(0.12), in: Capsule())

                Text("你可以在“我的反馈”中查看处理进度、开发者回复和关联提交。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                NavigationLink {
                    GoCoFeedbackDetailView(ticket: ticket)
                } label: {
                    Label("查看反馈", systemImage: "arrow.right.circle")
                        .frame(minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)

                Button {
                    submittedTicket = nil
                    selectedPrompts.removeAll()
                    detail = ""
                    title = ""
                    reproductionSteps = ""
                    expectedBehavior = ""
                    actualBehavior = ""
                    extraContext = ""
                    errorMessage = nil
                } label: {
                    Text("继续反馈")
                        .frame(minHeight: 32)
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
            .background(
                Theme.LikedMusic.surface(colorScheme),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
        }

        @MainActor
        private func submitFeedback() async {
            guard canSubmit else { return }
            isSubmitting = true
            errorMessage = nil
            defer { isSubmitting = false }

            #if os(iOS)
                let extra: [String: String] = [
                    "watchReachable": bridge.isReachable ? "yes" : "no",
                    "cloudSyncEnabled": cloud.isEnabled ? "yes" : "no",
                ]
            #else
                let extra: [String: String] = [:]
            #endif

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
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
#endif
