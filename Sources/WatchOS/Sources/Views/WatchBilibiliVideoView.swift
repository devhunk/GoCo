import AVFoundation
import AVKit
import GoCoMusicKit
import SwiftUI
import WatchKit

struct WatchBilibiliVideoPresentation: Identifiable {
    let id = UUID()
    let reference: BilibiliTrackReference
    let title: String
}

private enum WatchBilibiliVideoPage: Hashable {
    case player
    case controls
}

@MainActor
final class WatchBilibiliVideoModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var danmaku: [BilibiliDanmaku] = []
    @Published private(set) var isPlaying = false

    var playbackRate: Float = 1 {
        didSet {
            player.defaultRate = playbackRate
            if player.timeControlStatus == .playing {
                player.rate = playbackRate
            }
        }
    }

    let player = AVPlayer()

    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private var loadTask: Task<Void, Never>?
    private var danmakuTask: Task<Void, Never>?
    private var progressKey: String?
    private var lastProgressSave = Date.distantPast
    private var shouldPublishUIState = true
    private var didActivateAudioSession = false
    private var previousAudioSessionState: (
        category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        policy: AVAudioSession.RouteSharingPolicy,
        options: AVAudioSession.CategoryOptions
    )?

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        player.defaultRate = playbackRate
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPlaying = status == .playing
                if status == .playing, self.player.rate != self.playbackRate {
                    self.player.rate = self.playbackRate
                }
            }
        }
    }

    // MARK: Loading

    func load(reference: BilibiliTrackReference) {
        resetPlayer()
        phase = .loading
        danmaku = []
        progressKey = "goco.bilibili.video.progress.\(reference.stableID)"
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let playback = try await BilibiliMusicAPI.shared.muxedVideoPlayback(reference)
                try Task.checkCancellation()
                guard let url = playback.videoURLs.first else { throw BilibiliError.notPlayable }
                // watchOS has no AVAssetResourceLoader, so the CDN headers go
                // on AVURLAsset directly — the same mechanism Darock-Bili's
                // watch client uses for Bilibili playback.
                let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": playback.headers])
                let item = AVPlayerItem(asset: asset)
                self.observe(item)
                self.player.replaceCurrentItem(with: item)
                if let cid = playback.cid {
                    self.loadDanmaku(cid: cid, headers: playback.headers)
                }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    func setUIUpdatesActive(_ active: Bool) {
        guard shouldPublishUIState != active else { return }
        shouldPublishUIState = active
        if active {
            let seconds = player.currentTime().seconds
            if seconds.isFinite {
                currentTime = seconds
            }
            let itemDuration = player.currentItem?.duration.seconds ?? 0
            if itemDuration.isFinite, itemDuration > 0 {
                duration = itemDuration
            }
            if phase == .ready, timeObserver == nil {
                addTimeObserver()
            }
        } else {
            if let timeObserver {
                player.removeTimeObserver(timeObserver)
                self.timeObserver = nil
            }
            saveProgress(force: true)
        }
    }

    func teardown() {
        saveProgress(force: true)
        resetPlayer()
        restoreAudioSession()
    }

    private func resetPlayer() {
        loadTask?.cancel()
        loadTask = nil
        danmakuTask?.cancel()
        danmakuTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        currentTime = 0
        duration = 0
    }

    private func loadDanmaku(cid: Int64, headers: [String: String]) {
        danmakuTask?.cancel()
        danmakuTask = Task { [weak self] in
            guard let list = try? await BilibiliDanmakuClient.fetch(cid: cid, headers: headers),
                  !Task.isCancelled else { return }
            self?.danmaku = Self.trimmedForWatch(list)
        }
    }

    /// The full feed can be thousands of entries; the watch overlay keeps at
    /// most 200, sampled evenly across the timeline.
    nonisolated static func trimmedForWatch(_ list: [BilibiliDanmaku], limit: Int = 200) -> [BilibiliDanmaku] {
        guard limit > 0, list.count > limit else { return list }
        let step = Double(list.count) / Double(limit)
        return (0..<limit).map { list[Int(Double($0) * step)] }
    }

    // MARK: Playback observation

    private func observe(_ item: AVPlayerItem) {
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            let message = item.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                switch status {
                case .readyToPlay:
                    self.activateAudioSession()
                    let itemDuration = item.duration.seconds
                    self.duration = itemDuration.isFinite ? itemDuration : 0
                    self.restoreProgress()
                    if self.shouldPublishUIState {
                        self.addTimeObserver()
                    }
                    self.phase = .ready
                    self.player.defaultRate = self.playbackRate
                    self.player.play()
                case .failed:
                    self.restoreAudioSession()
                    self.phase = .failed(message ?? String(localized: "视频加载失败"))
                default:
                    break
                }
            }
        }
    }

    private func addTimeObserver() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, self.shouldPublishUIState else { return }
                let seconds = time.seconds
                guard seconds.isFinite else { return }
                self.currentTime = seconds
                let itemDuration = self.player.currentItem?.duration.seconds ?? 0
                if itemDuration.isFinite, itemDuration > 0, self.duration != itemDuration {
                    self.duration = itemDuration
                }
                self.saveProgress()
            }
        }
    }

    // MARK: Progress

    private func restoreProgress() {
        guard let key = progressKey else { return }
        let saved = UserDefaults.standard.double(forKey: key)
        guard saved > 1 else { return }
        if duration > 0, duration - saved <= 10 {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        currentTime = saved
        player.seek(to: CMTime(seconds: saved, preferredTimescale: 600))
    }

    private func saveProgress(force: Bool = false, explicitTime: Double? = nil) {
        guard let key = progressKey, phase == .ready, player.currentItem != nil else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastProgressSave) >= 1.5 else { return }
        lastProgressSave = now
        let time = explicitTime ?? player.currentTime().seconds
        guard time.isFinite, time > 1 else { return }
        if duration > 0, duration - time <= 10 {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(time, forKey: key)
        }
    }

    // MARK: Transport

    func togglePlayPause() {
        if player.timeControlStatus == .playing {
            player.pause()
            let seconds = player.currentTime().seconds
            if seconds.isFinite {
                if shouldPublishUIState {
                    currentTime = seconds
                }
                saveProgress(force: true, explicitTime: seconds)
            }
        } else {
            player.play()
        }
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        let upper = duration > 0 ? duration : seconds
        let clamped = max(0, min(seconds, upper))
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        if shouldPublishUIState {
            currentTime = clamped
        }
        saveProgress(force: true, explicitTime: clamped)
    }

    func skip(by delta: Double) {
        let live = player.currentTime().seconds
        let base = live.isFinite ? live : currentTime
        seek(to: base + delta)
    }

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        if !didActivateAudioSession {
            previousAudioSessionState = (
                category: session.category,
                mode: session.mode,
                policy: session.routeSharingPolicy,
                options: session.categoryOptions
            )
            didActivateAudioSession = true
        }
        try? session.setCategory(.playback, mode: .moviePlayback, policy: .default, options: [])
        try? session.setActive(true)
    }

    private func restoreAudioSession() {
        guard didActivateAudioSession else { return }
        didActivateAudioSession = false
        let previous = previousAudioSessionState
        previousAudioSessionState = nil
        let localPlayer = WatchPlaybackCoordinator.shared.localPlayer
        if !localPlayer.wantsPlayback {
            let session = AVAudioSession.sharedInstance()
            if let previous {
                try? session.setCategory(
                    previous.category,
                    mode: previous.mode,
                    policy: previous.policy,
                    options: previous.options
                )
            } else {
                try? session.setCategory(.playback, mode: .default, policy: .default, options: [])
            }
        }
        localPlayer.reconcileAudioSessionAfterExternalAudio()
    }
}

struct WatchBilibiliVideoView: View {
    let reference: BilibiliTrackReference
    let title: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var model = WatchBilibiliVideoModel()
    @AppStorage("bilibiliVideo.danmakuEnabled") private var danmakuEnabled = true
    @State private var page: WatchBilibiliVideoPage = .player
    @State private var isFullScreen = false
    @State private var playbackSpeed: Double = 1
    @State private var jumpInput = ""
    @State private var seekHapticTrigger = 0
    @State private var zoom: CGFloat = 1
    @State private var zoomOffset: CGSize = .zero
    @State private var dragStart: CGSize = .zero

    private static let speedOptions: [Double] = [0.5, 0.75, 1, 1.5, 2, 3, 5]

    private var barVisible: Bool {
        model.phase != .ready || page == .controls
    }

    private var isSceneActive: Bool {
        !isLuminanceReduced && scenePhase == .active
    }

    private var phaseAnimationKey: String {
        switch model.phase {
        case .loading: return "loading"
        case .failed: return "failed"
        case .ready: return "ready"
        }
    }

    private var canAnimateDanmaku: Bool {
        isSceneActive && !reduceMotion
    }

    var body: some View {
        Group {
            switch model.phase {
            case .loading:
                loadingView
                    .transition(.opacity)
            case .failed(let message):
                failureView(message)
                    .transition(.opacity)
            case .ready:
                readyContent
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: phaseAnimationKey)
        .navigationTitle(barVisible ? title : "")
        .toolbar(barVisible ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("关闭") { dismiss() }
            }
        }
        .task(id: reference) {
            model.load(reference: reference)
        }
        .onChange(of: isSceneActive, initial: true) { _, active in
            model.setUIUpdatesActive(active)
        }
        .onDisappear {
            model.teardown()
        }
    }

    private var loadingView: some View {
        VStack(spacing: 8) {
            ProgressView()
            Text("正在准备视频…")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func failureView(_ message: String) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title3)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") { model.load(reference: reference) }
                Button("关闭") { dismiss() }
            }
            .padding(.horizontal, 8)
        }
    }

    private var readyContent: some View {
        TabView(selection: $page) {
            playerPage
                .tag(WatchBilibiliVideoPage.player)
            controlsPage
                .tag(WatchBilibiliVideoPage.controls)
        }
        .tabViewStyle(.verticalPage)
    }

    // MARK: 画面

    private var playerPage: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
            GeometryReader { geometry in
                let bounds = geometry.size
                ZStack {
                    VideoPlayer(player: model.player)
                    if danmakuEnabled, !model.danmaku.isEmpty, canAnimateDanmaku {
                        WatchDanmakuOverlay(
                            items: model.danmaku,
                            player: model.player,
                            fallbackTime: model.currentTime,
                            isAnimating: model.isPlaying && page == .player && canAnimateDanmaku
                        )
                        .allowsHitTesting(false)
                        .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: danmakuEnabled)
                .rotationEffect(.degrees(isFullScreen ? rotationAngle : 0))
                .frame(
                    width: isFullScreen ? bounds.height : bounds.width,
                    height: isFullScreen ? bounds.width : bounds.height
                )
                .offset(y: isFullScreen ? 19 : 0)
                .scaleEffect(zoom)
                .offset(zoomOffset)
                .ignoresSafeArea()
                .gesture(zoom > 1.01 ? panGesture(in: bounds) : nil)
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded {
                        guard zoom > 1.01 else { return }
                        resetZoom()
                    }
                )
                .animation(reduceMotion ? nil : .smooth, value: isFullScreen)
                .animation(reduceMotion ? nil : .smooth, value: zoom)
                .animation(reduceMotion ? nil : .smooth, value: zoomOffset)
                .onChange(of: isFullScreen) { _, _ in
                    zoomOffset = clampedOffset(zoomOffset, in: bounds)
                    dragStart = zoomOffset
                }
            }
        }
    }

    private var rotationAngle: Double {
        WKInterfaceDevice.current().wristLocation == .left ? 90 : -90
    }

    /// watchOS has no pinch gesture in its public SwiftUI/UIKit surface
    /// (Darock-Bili reaches for runtime gesture recognizers instead), so the
    /// zoom toggle lives in the controls page and drag pans once zoomed.
    private func toggleZoom() {
        if zoom > 1.01 {
            resetZoom()
        } else {
            zoom = 1.5
        }
    }

    private func resetZoom() {
        zoom = 1
        zoomOffset = .zero
        dragStart = .zero
    }

    private func clampedOffset(_ proposed: CGSize, in frameSize: CGSize) -> CGSize {
        let maxX = max(0, (zoom - 1) * frameSize.width / 2)
        let maxY = max(0, (zoom - 1) * frameSize.height / 2)
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    private func panGesture(in frameSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                let proposed = CGSize(
                    width: dragStart.width + value.translation.width,
                    height: dragStart.height + value.translation.height
                )
                zoomOffset = clampedOffset(proposed, in: frameSize)
            }
            .onEnded { _ in
                zoomOffset = clampedOffset(zoomOffset, in: frameSize)
                dragStart = zoomOffset
            }
    }

    // MARK: 控制

    private var controlsPage: some View {
        List {
            Section("画面") {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        isFullScreen.toggle()
                        page = .player
                    }
                } label: {
                    Label(
                        isFullScreen ? "恢复" : "全屏",
                        systemImage: isFullScreen
                            ? "arrow.down.right.and.arrow.up.left"
                            : "arrow.down.left.and.arrow.up.right"
                    )
                }
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        toggleZoom()
                        page = .player
                    }
                } label: {
                    Label(
                        zoom > 1.01 ? "还原画面" : "放大画面",
                        systemImage: zoom > 1.01 ? "minus.magnifyingglass" : "plus.magnifyingglass"
                    )
                }
            }

            Section("弹幕") {
                Toggle("启用", isOn: $danmakuEnabled)
            }

            Section("声音") {
                HStack {
                    WatchSystemVolumeControl(origin: .local, isFocused: false)
                    Text("轻点后转动数码表冠")
                }
                .listRowBackground(Color.clear)
            }

            Section("播放") {
                Picker("播放倍速", selection: $playbackSpeed) {
                    ForEach(Self.speedOptions, id: \.self) { speed in
                        Text(Self.speedTitle(speed)).tag(speed)
                    }
                }
                .onChange(of: playbackSpeed) { _, value in
                    model.playbackRate = Float(value)
                }

                TextField("跳转至…（秒）", text: $jumpInput) {
                    if let seconds = Double(jumpInput) {
                        performSeek { model.seek(to: seconds) }
                    }
                    jumpInput = ""
                }

                Button {
                    performSeek { model.skip(by: -10) }
                } label: {
                    Label("快退 10 秒", systemImage: "gobackward.10")
                }

                Button {
                    performSeek { model.skip(by: 10) }
                } label: {
                    Label("快进 10 秒", systemImage: "goforward.10")
                }
            }
        }
        .watchFeedback(.selection, trigger: seekHapticTrigger)
    }

    private func performSeek(_ seek: () -> Void) {
        let previousTime = model.currentTime
        seek()
        if isSceneActive, model.currentTime != previousTime {
            seekHapticTrigger += 1
        }
    }

    private static func speedTitle(_ speed: Double) -> String {
        switch speed {
        case 0.5: return "0.5x"
        case 0.75: return "0.75x"
        case 1: return "1x"
        case 1.5: return "1.5x"
        case 2: return "2x"
        case 3: return "3x"
        case 5: return "5x"
        default: return "\(speed)x"
        }
    }
}

// MARK: - Danmaku overlay

/// Draws the danmaku that are on screen at `time`. Scrolling entries travel
/// right to left over eight seconds across four lanes; top and bottom entries
/// stay pinned for four seconds.
private struct WatchDanmakuOverlay: View {
    private struct IndexedDanmaku: Identifiable {
        let index: Int
        let item: BilibiliDanmaku
        var id: Int { index }
    }

    let items: [BilibiliDanmaku]
    let player: AVPlayer
    let fallbackTime: Double
    let isAnimating: Bool

    private let travel: TimeInterval = 8
    private let pinnedDuration: TimeInterval = 4

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isAnimating)) { _ in
            let liveSeconds = player.currentTime().seconds
            let time = liveSeconds.isFinite ? liveSeconds : fallbackTime
            GeometryReader { geometry in
                let width = geometry.size.width
                let height = geometry.size.height
                let normal = visibleNormal(at: time)
                let top = visiblePinned(mode: 5, at: time)
                let bottom = visiblePinned(mode: 4, at: time)
                ZStack(alignment: .topLeading) {
                    ForEach(normal) { entry in
                        let progress = min(max((time - entry.item.time) / travel, 0), 1)
                        let textWidth = CGFloat(entry.item.text.count) * 12
                        Text(entry.item.text)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(color(for: entry.item.color))
                            .shadow(color: .black.opacity(0.85), radius: 1, y: 1)
                            .lineLimit(1)
                            .fixedSize()
                            .offset(
                                x: width - CGFloat(progress) * (width + textWidth),
                                y: 4 + CGFloat(entry.index % 4) * 20
                            )
                    }
                    ForEach(Array(top.enumerated()), id: \.element.id) { position, entry in
                        Text(entry.item.text)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(color(for: entry.item.color))
                            .shadow(color: .black.opacity(0.85), radius: 1, y: 1)
                            .lineLimit(1)
                            .frame(width: width, alignment: .center)
                            .offset(y: 6 + CGFloat(position) * 18)
                    }
                    ForEach(Array(bottom.enumerated()), id: \.element.id) { position, entry in
                        Text(entry.item.text)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(color(for: entry.item.color))
                            .shadow(color: .black.opacity(0.85), radius: 1, y: 1)
                            .lineLimit(1)
                            .frame(width: width, alignment: .center)
                            .offset(y: height - 24 - CGFloat(position) * 18)
                    }
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
    }

    private func visibleNormal(at time: Double) -> [IndexedDanmaku] {
        items.enumerated().compactMap { index, item in
            guard item.mode != 4, item.mode != 5,
                  time >= item.time, time <= item.time + travel else { return nil }
            return IndexedDanmaku(index: index, item: item)
        }
    }

    private func visiblePinned(mode: Int, at time: Double) -> [IndexedDanmaku] {
        var result: [IndexedDanmaku] = []
        result.reserveCapacity(2)
        for (index, item) in items.enumerated() where item.mode == mode && time >= item.time && time <= item.time + pinnedDuration {
            result.append(IndexedDanmaku(index: index, item: item))
            if result.count == 2 { break }
        }
        return result
    }

    private func color(for value: UInt32) -> Color {
        let red = Double((value >> 16) & 0xFF) / 255
        let green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        if red + green + blue < 0.05 { return .white }
        return Color(red: red, green: green, blue: blue)
    }
}
