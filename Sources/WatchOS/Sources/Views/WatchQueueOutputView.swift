import GoCoMusicKit
import SwiftUI

/// The third page of Now Playing: what plays next and where it plays. App-wide
/// settings (accounts, sync, storage) live on the home screen, not here.
struct WatchQueueOutputView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var router: WatchNavigationRouter
    @StateObject private var audioRouteMonitor = WatchAudioOutputRouteMonitor()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var actionHapticTrigger = 0
    @State private var boundaryHapticTrigger = 0

    private var repeatModeLabel: String {
        switch coordinator.repeatMode {
        case .off: return "循环"
        case .all: return "列表循环"
        case .one: return "单曲循环"
        }
    }

    private var repeatModeIcon: String {
        coordinator.repeatMode == .one ? "repeat.1" : "repeat"
    }

    var body: some View {
        List {
            playingNextHeaderSection
            outputAndRouteSection
            queueSection
        }
        .watchLibraryBackground()
        .sensoryFeedback(.selection, trigger: actionHapticTrigger)
        .sensoryFeedback(.impact(weight: .light), trigger: boundaryHapticTrigger)
    }

    // MARK: - Shuffle and Repeat

    private var playingNextHeaderSection: some View {
        Section("待播清单") {
            HStack(spacing: 8) {
                Button {
                    actionHapticTrigger += 1
                    coordinator.toggleShuffle()
                } label: {
                    Label("随机", systemImage: "shuffle")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(coordinator.isShuffleEnabled ? WatchTheme.accent : WatchTheme.secondaryText)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.isShuffleEnabled)
                .accessibilityLabel("随机播放")
                .accessibilityValue(coordinator.isShuffleEnabled ? "已开启" : "已关闭")

                Button {
                    actionHapticTrigger += 1
                    coordinator.cycleRepeatMode()
                } label: {
                    Label(repeatModeLabel, systemImage: repeatModeIcon)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: repeatModeLabel)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(coordinator.repeatMode != .off ? WatchTheme.accent : WatchTheme.secondaryText)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.repeatMode != .off)
                .accessibilityLabel("循环模式：\(repeatModeLabel)")
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - Playback Device & Audio Output

    private var outputAndRouteSection: some View {
        Section("音频输出") {
            HStack(spacing: 6) {
                routeToggleButton(
                    title: "手表播放",
                    icon: "applewatch",
                    selected: coordinator.route == .local
                ) {
                    actionHapticTrigger += 1
                    coordinator.switchRoute(to: .local)
                }

                routeToggleButton(
                    title: "控制 iPhone",
                    icon: "iphone",
                    selected: coordinator.route == .remoteIPhone
                ) {
                    actionHapticTrigger += 1
                    coordinator.switchRoute(to: .remoteIPhone)
                }
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)

            Group {
                if coordinator.route == .local {
                    Button {
                        actionHapticTrigger += 1
                        Task { await coordinator.handoffToIPhone() }
                    } label: {
                        HStack {
                            Label("接续至 iPhone", systemImage: "iphone.and.arrow.forward")
                            Spacer()
                            if coordinator.isHandingOff {
                                ProgressView()
                                    .transition(.opacity)
                            }
                        }
                    }
                    .disabled(coordinator.currentTrack == nil || coordinator.isHandingOff)
                    .accessibilityLabel("接续至 iPhone")
                } else {
                    Button {
                        actionHapticTrigger += 1
                        Task { await coordinator.handoffToWatch() }
                    } label: {
                        HStack {
                            Label("接续至 Apple Watch", systemImage: "applewatch.and.arrow.forward")
                            Spacer()
                            if coordinator.isHandingOff {
                                ProgressView()
                                    .transition(.opacity)
                            }
                        }
                    }
                    .disabled(coordinator.isHandingOff)
                    .accessibilityLabel("接续至 Apple Watch")
                }
            }
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.isHandingOff)

            Button {
                actionHapticTrigger += 1
                Task {
                    await audioRouteMonitor.presentSystemRoutePicker {
                        coordinator.reconcileAudioSessionAfterRoutePicker()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: audioRouteMonitor.currentOutputSymbol)
                        .foregroundStyle(WatchTheme.accent)
                        .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                        .symbolEffectsRemoved(reduceMotion)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: audioRouteMonitor.currentOutputSymbol)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("AirPlay / AirPods")
                            .font(.caption.weight(.semibold))
                        Text(outputSubtitle)
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                            .lineLimit(1)
                            .contentTransition(reduceMotion ? .opacity : .opacity)
                    }
                    Spacer()
                    if audioRouteMonitor.isPresentingPicker {
                        ProgressView()
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: audioRouteMonitor.isPresentingPicker)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: outputSubtitle)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("音频输出设备，\(outputSubtitle)")

            Group {
                if let feedback = audioRouteMonitor.pickerFeedback {
                    Text(feedback)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: audioRouteMonitor.pickerFeedback)

            if coordinator.route == .remoteIPhone {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Label("iPhone 音量", systemImage: "speaker.wave.2")
                            .font(.caption2)
                        Spacer()
                        Text("\(Int((coordinator.remoteVolume * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(WatchTheme.secondaryText)
                            .contentTransition(reduceMotion ? .opacity : .numericText())
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: Int((coordinator.remoteVolume * 100).rounded()))
                    }
                    Slider(
                        value: Binding(
                            get: { Double(coordinator.remoteVolume) },
                            set: { coordinator.setRemoteVolume(Float($0)) }
                        ),
                        in: 0...1,
                        step: 0.05
                    )
                    .tint(WatchTheme.accent)
                }
                .transition(.opacity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("iPhone 音量")
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: coordinator.route)
    }

    private var outputSubtitle: String {
        if coordinator.route == .local && coordinator.isUsingSpeakerCompatMode && !audioRouteMonitor.isExternalOutputConnected {
            return "Apple Watch 扬声器 · 兼容模式"
        }
        return audioRouteMonitor.currentOutputName
    }

    private func routeToggleButton(
        title: String,
        icon: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(selected ? WatchTheme.accent : WatchTheme.secondaryText)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "已选中" : "未选中")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: - Queue Section

    private var queueSection: some View {
        Section("待播清单（\(coordinator.queue.count)）") {
            if coordinator.queue.isEmpty {
                Text("待播清单为空")
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            } else {
                ForEach(Array(coordinator.queue.enumerated()), id: \.offset) { index, track in
                    Button {
                        actionHapticTrigger += 1
                        coordinator.jump(to: index)
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            router.nowPlayingSubPage = .controls
                        }
                    } label: {
                        WatchTrackRowView(
                            track: track,
                            isCurrent: index == coordinator.currentIndex,
                            showsProvider: true,
                            isOffline: offlineManager.isOffline(track),
                            downloadProgress: offlineManager.activeDownloads[track.id]
                        )
                    }
                    .onAppear {
                        if index == 0 || index == coordinator.queue.count - 1 {
                            boundaryHapticTrigger += 1
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.currentIndex)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.queue.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: coordinator.queue.map(\.id))
    }

}
