#if os(iOS)
import GoCoMusicKit
import SwiftUI

struct GoCoDeviceMessageView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let message: FeedbackDeviceMessage
    @ObservedObject var manager: FeedbackDeviceMessageManager
    @State private var selections: [String: Set<String>] = [:]
    @State private var otherText: [String: String] = [:]
    @State private var confirmsDecline = false

    private var canSubmit: Bool {
        !manager.isSubmitting && message.questions.allSatisfy { question in
            guard question.required else { return true }
            let selected = selections[question.id, default: []]
            let text = otherText[question.id, default: ""]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return !selected.isEmpty || !text.isEmpty
        }
    }

    var body: some View {
        Form {
            Section {
                Text(message.title)
                    .font(.headline)
                if !message.description.isEmpty {
                    Text(message.description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("回答只保存在开发者的反馈服务中，不会发布到 GitHub，也不会发送到聊天模型。")
            }

            ForEach(message.questions) { question in
                Section {
                    if question.type != .text {
                        ForEach(question.options) { option in
                            Button {
                                toggle(option.id, for: question)
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    SelectionCheckmarkIcon(isSelected: isSelected(option.id, for: question), size: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(option.label)
                                            .foregroundStyle(.primary)
                                        if let description = option.description,
                                           !description.isEmpty {
                                            Text(description)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                    if question.allowOther || question.type == .text {
                        TextField(
                            question.type == .text ? "请输入回答" : "补充回答（选填）",
                            text: Binding(
                                get: { otherText[question.id, default: ""] },
                                set: { otherText[question.id] = String($0.prefix(1000)) }
                            ),
                            axis: .vertical
                        )
                        .lineLimit(2...5)
                    }
                } header: {
                    Text(question.question)
                } footer: {
                    if question.required {
                        Text("必答")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(manager.isSubmitting || manager.isClosed)
            }

            Section {
                if let error = manager.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .transition(.opacity)
                }
                if !manager.isClosed {
                    Button {
                        Task { await submit() }
                    } label: {
                        HStack(spacing: 6) {
                            if manager.isSubmitting {
                                ProgressView()
                                    .transition(.opacity)
                            }
                            Text(manager.isSubmitting ? "正在发送…" : (message.questions.isEmpty ? "好" : "提交回答"))
                                .fontWeight(.semibold)
                                .contentTransition(reduceMotion ? .identity : .opacity)
                        }
                        .frame(maxWidth: .infinity)
                        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.quick, value: manager.isSubmitting)
                    }
                    .disabled(!canSubmit)
                    .animation(reduceMotion ? nil : AppAnimation.quick, value: canSubmit)
                    .transition(.opacity)
                }
                Button("稍后再说") {
                    manager.postpone()
                }
                .disabled(manager.isSubmitting)
                if !manager.isClosed {
                    Button("不再回答", role: .destructive) {
                        confirmsDecline = true
                    }
                    .disabled(manager.isSubmitting)
                    .transition(.opacity)
                }
            } footer: {
                Text("发送后此留言将自动关闭；轻点“稍后再说”会保留至下次启动。")
            }
        }
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: manager.errorMessage)
        .animation(reduceMotion ? AppAnimation.quick : AppAnimation.standard, value: manager.isClosed)
        .navigationTitle("开发者留言")
        .interactiveDismissDisabled()
        .alert("要关闭此留言且不回答吗？", isPresented: $confirmsDecline) {
            Button("取消", role: .cancel) {}
            Button("不再回答", role: .destructive) {
                Task { await manager.declineCurrentMessage() }
            }
        }
    }

    private func isSelected(_ optionID: String, for question: FeedbackSurveyQuestion) -> Bool {
        selections[question.id, default: []].contains(optionID)
    }

    private func toggle(_ optionID: String, for question: FeedbackSurveyQuestion) {
        guard !reduceMotion else { applyToggle(optionID, for: question); return }
        withAnimation(AppAnimation.snappy) { applyToggle(optionID, for: question) }
    }

    private func applyToggle(_ optionID: String, for question: FeedbackSurveyQuestion) {
        if question.type == .singleSelect {
            if selections[question.id] == [optionID] {
                selections[question.id] = []
            } else {
                selections[question.id] = [optionID]
            }
            otherText[question.id] = ""
        } else {
            var selected = selections[question.id, default: []]
            if selected.contains(optionID) {
                selected.remove(optionID)
            } else {
                selected.insert(optionID)
            }
            selections[question.id] = selected
        }
    }

    private func submit() async {
        let answers = message.questions.map { question in
            FeedbackDeviceMessageAnswer(
                questionID: question.id,
                selectedOptionIDs: Array(selections[question.id, default: []]).sorted(),
                otherText: normalized(otherText[question.id])
            )
        }
        await manager.respond(answers: answers)
    }

    private func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
#endif
