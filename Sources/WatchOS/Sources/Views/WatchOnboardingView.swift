import GoCoMusicKit
import SwiftUI

enum WatchGuide {
    static let version = 1
    static let versionKey = "watch.onboarding.guideVersion"
}

/// Three light cards teaching watch navigation, iPhone account sync and offline listening.
/// Used both as the non-dismissible first-launch sheet and from Settings › About.
struct WatchOnboardingView: View {
    var onFinish: (() -> Void)? = nil
    var showsCloseButton: Bool = false

    @EnvironmentObject private var companionClient: WatchCompanionClient
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(WatchGuide.versionKey) private var guideVersion = 0
    @State private var page = 0
    @State private var isMovingForward = true

    private let pageCount = 3

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Button { complete() } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(.borderless)
                .frame(width: 30, height: 26)
                .accessibilityLabel(showsCloseButton ? "关闭" : "跳过引导")
                .accessibilityIdentifier(showsCloseButton ? "watch.guide.close" : "watch.guide.skip")

                Spacer(minLength: 0)
                Text("使用指南")
                    .font(.caption.weight(.semibold))
                Spacer(minLength: 0)

                Color.clear.frame(width: 30, height: 26)
            }
            .padding(.horizontal, 12)

            VStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(0..<pageCount, id: \.self) { index in
                        Capsule()
                            .fill(index == page ? WatchTheme.accent : WatchTheme.secondarySurface)
                            .frame(width: index == page ? 12 : 5, height: 4)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("第 \(page + 1) 页，共 \(pageCount) 页")
                .accessibilityIdentifier("watch.guide.progress")

                Group {
                    switch page {
                    case 0:
                        cardPage(tag: 0, icon: "hand.draw", title: "手势与页面") {
                            bullet("arrow.left.and.right", "左右轻扫切换主页、资料库与设置")
                            bullet("arrow.up.and.down", "播放页上下轻扫切换控制、歌词与待播清单")
                            bullet("speaker.wave.2", "转动数码表冠调整音量")
                        }
                    case 1:
                        cardPage(tag: 1, icon: "iphone.radiowaves.left.and.right", title: "账户同步") {
                            HStack(spacing: 4) {
                                Image(systemName: companionClient.isReachable ? "iphone.radiowaves.left.and.right" : "iphone.slash")
                                    .font(.caption2)
                                Text(companionClient.isReachable ? "iPhone 已连接" : "iPhone 未连接")
                                    .font(.caption2.weight(.medium))
                                    .contentTransition(.opacity)
                            }
                            .foregroundStyle(companionClient.isReachable ? WatchTheme.connected : WatchTheme.secondaryText)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: companionClient.isReachable)
                            bullet("puzzlepiece.extension", "先在 iPhone 上安装插件并登录")
                            bullet("arrow.triangle.2.circlepath", "再前往“设置”>“同步”同步账户")
                        }
                    default:
                        cardPage(tag: 2, icon: "arrow.down.circle", title: "离线与扬声器") {
                            bullet("music.note.list", "可将歌曲下载至 Apple Watch 离线播放")
                            bullet("tray.full", "已下载歌曲位于“资料库”>“已下载”")
                            bullet("speaker.wave.2", "在“设置”>“扬声器播放”中调整模式")
                        }
                    }
                }
                .id(page)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .move(edge: isMovingForward ? .trailing : .leading),
                            removal: .move(edge: isMovingForward ? .leading : .trailing)
                        ).combined(with: .opacity)
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 24)
                        .onEnded { value in
                            guard abs(value.translation.width) > 20 else { return }
                            let forward = value.translation.width < 0
                            isMovingForward = forward
                            withAnimation(reduceMotion ? nil : .spring(duration: 0.3)) {
                                if forward {
                                    if page + 1 < pageCount { page += 1 }
                                } else if page > 0 {
                                    page -= 1
                                }
                            }
                        }
                )

                Spacer(minLength: 0)

                Button {
                    if page + 1 < pageCount {
                        isMovingForward = true
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { page += 1 }
                    } else {
                        complete()
                    }
                } label: {
                    Text(page + 1 < pageCount ? "继续" : "开始使用")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(WatchTheme.accent)
                .controlSize(.mini)
                .padding(.horizontal, 22)
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.black.ignoresSafeArea())
        .onDisappear {
            guideVersion = max(guideVersion, WatchGuide.version)
        }
    }

    private func cardPage<Content: View>(
        tag: Int,
        icon: String,
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(WatchTheme.accent)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
        }
        .padding(.horizontal, 20)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("第 \(tag + 1) 页，共 \(pageCount) 页：\(title)")
    }

    private func bullet(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(WatchTheme.accent)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption2)
                .foregroundStyle(WatchTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func complete() {
        guideVersion = WatchGuide.version
        if let onFinish {
            onFinish()
        } else {
            dismiss()
        }
    }
}
