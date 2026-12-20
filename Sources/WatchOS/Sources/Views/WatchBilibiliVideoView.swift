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

    func teardown() {
        saveProgress(force: true)
        resetPlayer()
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
                    self.addTimeObserver()
                    self.phase = .ready
                    self.player.defaultRate = self.playbackRate
                    self.player.play()
                case .failed:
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
                guard let self else { return }
                let seconds = time.seconds
                guard seconds.isFinite else { return }
                self.currentTime = seconds
                let itemDuration = self.player.currentItem?.duration.seconds ?? 0
                if itemDuration.isFinite, itemDuration > 0 {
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

    private func saveProgress(force: Bool = false) {
        guard let key = progressKey, phase == .ready, player.currentItem != nil else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastProgressSave) >= 1.5 else { return }
        lastProgressSave = now
        let time = player.currentTime().seconds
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
        currentTime = clamped
    }

    func skip(by delta: Double) {
        seek(to: currentTime + delta)
    }

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }
}

struct WatchBilibiliVideoView: View {
    let reference: BilibiliTrackReference
    let title: String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = WatchBilibiliVideoModel()
    @AppStorage("bilibiliVideo.danmakuEnabled") private var danmakuEnabled = true
    @State private var page: WatchBilibiliVideoPage = .player
    @State private var isFullScreen = false
    @State private var playbackSpeed: Double = 1
    @State private var jumpInput = ""
    @State private var zoom: CGFloat = 1
    @State private var zoomOffset: CGSize = .zero
    @State private var dragStart: CGSize = .zero

    private static let speedOptions: [Double] = [0.5, 0.75, 1, 1.5, 2, 3, 5]

    private var barVisible: Bool {
        model.phase != .ready || page == .controls
    }

    var body: some View {
        Group {
            switch model.phase {
            case .loading:
                loadingView
            case .failed(let message):
                failureView(message)
            case .ready:
                readyContent
            }
        }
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
                ZStack {
                    VideoPlayer(player: model.player)
                    if danmakuEnabled, !model.danmaku.isEmpty {
                        WatchDanmakuOverlay(items: model.danmaku, time: model.currentTime)
                            .allowsHitTesting(false)
                    }
                }
                .rotationEffect(.degrees(isFullScreen ? rotationAngle : 0))
                .frame(
                    width: isFullScreen ? geometry.size.height : geometry.size.width,
                    height: isFullScreen ? geometry.size.width : geometry.size.height
                )
                .offset(y: isFullScreen ? 19 : 0)
                .scaleEffect(zoom)
                .offset(zoomOffset)
                .ignoresSafeArea()
                .simultaneousGesture(panGesture)
                .animation(.smooth, value: zoom)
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
            zoom = 1
            zoomOffset = .zero
            dragStart = .zero
        } else {
            zoom = 1.5
        }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard zoom > 1.01 else { return }
                zoomOffset = CGSize(
                    width: dragStart.width + value.translation.width,
                    height: dragStart.height + value.translation.height
                )
            }
            .onEnded { _ in
                dragStart = zoomOffset
            }
    }

    // MARK: 控制

    private var controlsPage: some View {
        List {
            Section("画面") {
                Button {
                    isFullScreen.toggle()
                    page = .player
                } label: {
                    Label(
                        isFullScreen ? "恢复" : "全屏",
                        systemImage: isFullScreen
                            ? "arrow.down.right.and.arrow.up.left"
                            : "arrow.down.left.and.arrow.up.right"
                    )
                }
                Button {
                    toggleZoom()
                    page = .player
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
                    Text("轻触后滑动数码表冠")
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

                TextField("跳转到…(秒)", text: $jumpInput) {
                    if let seconds = Double(jumpInput) {
                        model.seek(to: seconds)
                    }
                    jumpInput = ""
                }

                Button {
                    model.skip(by: -10)
                } label: {
                    Label("快退 10 秒", systemImage: "gobackward.10")
                }

                Button {
                    model.skip(by: 10)
                } label: {
                    Label("快进 10 秒", systemImage: "goforward.10")
                }
            }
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
    let items: [BilibiliDanmaku]
    let time: Double

    private let travel: TimeInterval = 8
    private let pinnedDuration: TimeInterval = 4

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let normal = visibleNormal
            let top = visiblePinned(mode: 5)
            let bottom = visiblePinned(mode: 4)
            ZStack(alignment: .topLeading) {
                ForEach(normal, id: \.index) { entry in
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
                ForEach(Array(top.enumerated()), id: \.offset) { position, entry in
                    Text(entry.text)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(color(for: entry.color))
                        .shadow(color: .black.opacity(0.85), radius: 1, y: 1)
                        .lineLimit(1)
                        .frame(width: width, alignment: .center)
                        .offset(y: 6 + CGFloat(position) * 18)
                }
                ForEach(Array(bottom.enumerated()), id: \.offset) { position, entry in
                    Text(entry.text)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(color(for: entry.color))
                        .shadow(color: .black.opacity(0.85), radius: 1, y: 1)
                        .lineLimit(1)
                        .frame(width: width, alignment: .center)
                        .offset(y: height - 24 - CGFloat(position) * 18)
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
    }

    private var visibleNormal: [(index: Int, item: BilibiliDanmaku)] {
        items.enumerated().compactMap { index, item in
            guard item.mode != 4, item.mode != 5,
                  time >= item.time, time <= item.time + travel else { return nil }
            return (index, item)
        }
    }

    private func visiblePinned(mode: Int) -> [BilibiliDanmaku] {
        Array(items.filter { item in
            item.mode == mode && time >= item.time && time <= item.time + pinnedDuration
        }.prefix(2))
    }

    private func color(for value: UInt32) -> Color {
        let red = Double((value >> 16) & 0xFF) / 255
        let green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        if red + green + blue < 0.05 { return .white }
        return Color(red: red, green: green, blue: blue)
    }
}
