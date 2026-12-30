import GoCoMusicKit
import SwiftUI

struct WatchFeedbackDeviceMessageView: View {
    let message: FeedbackDeviceMessage
    @ObservedObject var manager: FeedbackDeviceMessageManager
    @State private var selections: [String: Set<String>] = [:]
    @State private var otherText: [String: String] = [:]
    @State private var confirmsDecline = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        List {
            Section {
                Text(message.title)
                    .font(.headline)
                if !message.description.isEmpty {
                    Text(message.description)
                        .font(.caption)
                        .foregroundStyle(WatchTheme.secondaryText)
                }
            }

            ForEach(message.questions) { question in
                Section(question.question) {
                    if question.type != .text {
                        ForEach(question.options) { option in
                            Button {
                                toggle(option.id, for: question)
                            } label: {
                                HStack {
                                    Image(systemName: selections[question.id, default: []].contains(option.id)
                                        ? "checkmark.circle.fill"
                                        : "circle")
                                        .foregroundStyle(
                                            selections[question.id, default: []].contains(option.id)
                                                ? WatchTheme.accent
                                                : WatchTheme.secondaryText
                                        )
                                        .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                                        .symbolEffectsRemoved(reduceMotion)
                                        .animation(
                                            reduceMotion ? nil : .easeInOut(duration: 0.2),
                                            value: selections[question.id, default: []].contains(option.id)
                                        )
                                    Text(option.label)
                                        .font(.caption)
                                        .foregroundStyle(WatchTheme.primaryText)
                                    Spacer(minLength: 0)
                                }
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selections[question.id, default: []])
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if question.allowOther || question.type == .text {
                        TextField(
                            question.type == .text ? "请输入回答" : "补充回答",
                            text: Binding(
                                get: { otherText[question.id, default: ""] },
                                set: { otherText[question.id] = String($0.prefix(1000)) }
                            ),
                            axis: .vertical
                        )
                    }
                }
                .disabled(manager.isSubmitting || manager.isClosed)
            }

            Section {
                if let error = manager.errorMessage {
                    Text(error)
                        .font(.caption2)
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
                            Text(manager.isSubmitting
                                ? "发送中…"
                                : (message.questions.isEmpty ? "知道了" : "提交回答"))
                                .fontWeight(.semibold)
                        }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: manager.isSubmitting)
                    }
                    .disabled(!canSubmit)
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
                }
            }
        }
        .watchLibraryBackground()
        .navigationTitle("开发者留言")
        .alert("关闭这条留言？", isPresented: $confirmsDecline) {
            Button("取消", role: .cancel) {}
            Button("不再回答", role: .destructive) {
                Task { await manager.declineCurrentMessage() }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: manager.isClosed)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: manager.errorMessage)
    }

    private func toggle(_ optionID: String, for question: FeedbackSurveyQuestion) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            if question.type == .singleSelect {
                selections[question.id] = selections[question.id] == [optionID]
                    ? []
                    : [optionID]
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
