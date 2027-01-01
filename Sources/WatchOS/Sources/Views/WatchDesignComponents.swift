import AVFoundation
import GoCoMusicKit
import SwiftUI
import WatchKit

// MARK: - Watch Color Palette

enum WatchTheme {
    /// The app tint. Leaving it to `Color.accentColor` keeps the watch on the
    /// system accent instead of a hand-picked hue, so every control, focus
    /// ring and page indicator matches what watchOS draws around it.
    static let accent = Color.accentColor
    /// Label colour on a filled accent surface, as the system uses for
    /// prominent buttons.
    static let accentInk = Color.white
    static let primaryText = Color.primary
    static let secondaryText = Color.secondary
    static let connected = Color.green
    /// Fill for chips and unselected capsules. A hierarchical secondary at low
    /// opacity adapts to the system background in both appearances.
    static let secondarySurface = Color.secondary.opacity(0.16)
    static let listRowSurface = Color.secondary.opacity(0.14)
    static let artworkCornerRatio: CGFloat = 0.16
    static let favoritesArtwork = LinearGradient(
        colors: [.pink, .red],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

// MARK: - Formatting Helpers

enum WatchFormatters {
    static func timestamp(_ seconds: TimeInterval) -> String {
        let clamped = seconds.isFinite ? Int(min(max(seconds, 0), 359_999)) : 0
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }

    static func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

// MARK: - Artwork View

struct WatchArtworkView: View {
    let urlString: String?
    let cgImage: CGImage?
    private let width: CGFloat
    private let height: CGFloat
    private let cornerRadiusRatio: CGFloat

    init(
        urlString: String?,
        cgImage: CGImage? = nil,
        size: CGFloat,
        cornerRadiusRatio: CGFloat = WatchTheme.artworkCornerRatio
    ) {
        self.init(urlString: urlString, cgImage: cgImage, width: size, height: size, cornerRadiusRatio: cornerRadiusRatio)
    }

    init(
        urlString: String?,
        cgImage: CGImage? = nil,
        width: CGFloat,
        height: CGFloat,
        cornerRadiusRatio: CGFloat = WatchTheme.artworkCornerRatio
    ) {
        self.urlString = urlString
        self.cgImage = cgImage
        self.width = width
        self.height = height
        self.cornerRadiusRatio = cornerRadiusRatio
    }

    private var url: URL? {
        guard let urlString, !urlString.isEmpty else { return nil }
        return URL(string: urlString)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let cgImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .scaledToFill()
            } else {
                AsyncImage(
                    url: url,
                    transaction: Transaction(animation: reduceMotion ? nil : .easeInOut(duration: 0.22))
                ) { phase in
                    if let image = phase.image {
                        image
                            .resizable()
                            .scaledToFill()
                            .transition(.opacity)
                    } else {
                        placeholder
                    }
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(.rect(cornerRadius: min(width, height) * cornerRadiusRatio, style: .continuous))
        .accessibilityHidden(true)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: urlString)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: cgImage != nil)
    }

    private var placeholder: some View {
        ZStack {
            WatchTheme.listRowSurface
            Image(systemName: "music.note")
                .font(.system(size: min(width, height) * 0.36, weight: .semibold))
                .foregroundStyle(WatchTheme.secondaryText)
        }
    }
}

// MARK: - Playback Backdrop

/// The Now Playing backdrop Apple Music uses on watchOS: the cover itself,
/// enlarged and blurred so its colours wash the whole screen, with a light
/// scrim only where the text and controls sit. Always-on display falls back
/// to plain black so the dimmed screen never renders a large blur.
struct WatchArtworkBackdrop: View {
    let urlString: String?
    let cgImage: CGImage?
    /// How far the wash extends past its container on every side. A page that
    /// sits inside the watch's safe area needs this to reach the screen edges.
    var bleed: CGFloat = 0

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isLuminanceReduced {
                Color.black
            } else {
                ZStack {
                    Color.black
                    artwork
                        .saturation(1.25)
                        .blur(radius: 34)
                        .scaleEffect(1.6)
                        .opacity(0.95)
                        // The blur is enlarged past its own bounds; left
                        // unclipped, the spill below the page escapes the
                        // scrim and shows as a bright band under the controls.
                        .clipped()
                    LinearGradient(
                        colors: [.black.opacity(0.08), .black.opacity(0.22), .black.opacity(0.48)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(-bleed)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation((reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.3), value: urlString)
        .animation((reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.3), value: cgImage != nil)
    }

    @ViewBuilder
    private var artwork: some View {
        if let cgImage {
            Image(decorative: cgImage, scale: 1.0)
                .resizable()
                .scaledToFill()
                .transition(.opacity)
        } else if let urlString, let url = URL(string: urlString) {
            AsyncImage(
                url: url,
                transaction: Transaction(animation: (reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.3))
            ) { phase in
                if let image = phase.image {
                    image
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                }
            }
        }
    }
}

// MARK: - Now Playing Toolbar Button

struct WatchNowPlayingToolbarButton: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var router: WatchNavigationRouter
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasActiveTrack: Bool {
        coordinator.currentTrack != nil
    }

    private var isWaveformAnimating: Bool {
        coordinator.isPlaying
            && hasActiveTrack
            && !isLuminanceReduced
            && scenePhase == .active
            && !reduceMotion
            && !router.isShowingNowPlaying
    }

    var body: some View {
        Button {
            router.openNowPlaying(subPage: .controls)
        } label: {
            // Apple Music keeps the same now-playing glyph on every page and
            // animates it only while something plays.
            Image(systemName: "waveform")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hasActiveTrack ? WatchTheme.primaryText : WatchTheme.secondaryText)
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: isWaveformAnimating)
                .symbolEffectsRemoved(reduceMotion || isLuminanceReduced)
        }
        .accessibilityLabel("正在播放")
        .accessibilityHint(hasActiveTrack ? "打开正在播放" : "无正在播放的内容")
    }
}

// MARK: - Home List Row

struct WatchHomeListRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let title: String
    var subtitle: String? = nil
    let systemImage: String
    var tint: Color = WatchTheme.accent
    var detail: String? = nil
    var isLoading: Bool = false

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.20))
                if isLoading {
                    ProgressView()
                        .tint(tint)
                        .scaleEffect(0.75)
                        .transition(.opacity)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                        .transition(.opacity)
                }
            }
            .frame(width: 28, height: 28)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isLoading)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(WatchTheme.primaryText)
                    .lineLimit(1)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                        .lineLimit(1)
                }
            }

            if let detail {
                Spacer(minLength: 4)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.vertical, 2)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: detail)
    }
}

// MARK: - Track Row

struct WatchTrackRowView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let track: Track
    var isCurrent: Bool = false
    var showsProvider: Bool = false
    var isOffline: Bool = false
    var downloadProgress: Double? = nil

    /// An imported file has no platform. `Track.provider` still falls back to
    /// NetEase for such tracks, so name it "本地文件" rather than labelling
    /// the user's own audio with a music service.
    private var providerLabel: String {
        track.isGoCoLocal ? "本地文件" : track.provider.name
    }

    private var subtitle: String {
        var parts: [String] = []
        if !track.artistNames.isEmpty {
            parts.append(track.artistNames)
        }
        if showsProvider {
            parts.append(providerLabel)
        }
        return parts.joined(separator: " · ")
    }

    private var accessibilityDescription: String {
        var parts = [track.name]
        if !track.artistNames.isEmpty { parts.append(track.artistNames) }
        if showsProvider { parts.append(providerLabel) }
        if isCurrent { parts.append("正在播放") }
        if isOffline { parts.append("已下载") }
        else if let downloadProgress {
            parts.append("正在下载 \(Int(downloadProgress * 100))%")
        }
        return parts.joined(separator: "，")
    }

    var body: some View {
        HStack(spacing: 9) {
            WatchArtworkView(urlString: track.album.picUrl, size: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.name)
                    .font(.headline)
                    .lineLimit(1)
                    .foregroundStyle(isCurrent ? WatchTheme.accent : WatchTheme.primaryText)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isCurrent)

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            trailingBadge
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    }

    @ViewBuilder
    private var trailingBadge: some View {
        ZStack {
            if downloadProgress != nil {
                ProgressView(value: downloadProgress)
                    .progressViewStyle(.circular)
                    .frame(width: 16, height: 16)
                    .animation(reduceMotion ? nil : .linear(duration: 0.2), value: downloadProgress)
                    .transition(.opacity)
            } else if isCurrent {
                Image(systemName: "waveform")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WatchTheme.accent)
                    .transition(.opacity)
            } else if isOffline {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            }
        }
        .frame(minWidth: downloadProgress == nil && !isCurrent && !isOffline ? 0 : 16)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: downloadProgress != nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isCurrent)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isOffline)
    }
}

// MARK: - WatchKit System Volume Control (Digital Crown)

struct WatchSystemVolumeControl: WKInterfaceObjectRepresentable {
    let origin: WKInterfaceVolumeControl.Origin
    let isFocused: Bool

    final class Coordinator {
        var isFocused = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        WKInterfaceVolumeControl(origin: origin)
    }

    func updateWKInterfaceObject(_ wkInterfaceObject: WKInterfaceVolumeControl, context: Context) {
        guard context.coordinator.isFocused != isFocused else { return }
        context.coordinator.isFocused = isFocused
        if isFocused {
            wkInterfaceObject.focus()
        } else {
            wkInterfaceObject.resignFocus()
        }
    }

    static func dismantleWKInterfaceObject(_ wkInterfaceObject: WKInterfaceVolumeControl, coordinator: Coordinator) {
        if coordinator.isFocused { wkInterfaceObject.resignFocus() }
    }
}

// MARK: - watchOS 11+ Double-Tap Primary Action Gesture

struct WatchPrimaryActionGestureModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(watchOS 11.0, *) {
            content.handGestureShortcut(.primaryAction)
        } else {
            content
        }
    }
}

extension View {
    func watchFeedback(_ feedback: SensoryFeedback, trigger: Int) -> some View {
        sensoryFeedback(feedback, trigger: trigger) { _, _ in
            HapticFeedbackPreference.isEnabled()
        }
    }

    func watchLibraryBackground() -> some View {
        listStyle(.automatic)
    }

    func watchPrimaryHandGesture() -> some View {
        modifier(WatchPrimaryActionGestureModifier())
    }

    func watchTrackOfflineActions(
        track: Track,
        playlistID: Int? = nil,
        isOffline: Bool,
        onDownload: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) -> some View {
        modifier(
            WatchTrackOfflineActionsModifier(
                track: track,
                isOffline: isOffline,
                onDownload: onDownload,
                onRemove: onRemove
            )
        )
    }
}

private struct WatchTrackOfflineActionsModifier: ViewModifier {
    let track: Track
    let isOffline: Bool
    let onDownload: () -> Void
    let onRemove: () -> Void

    @State private var showActionDialog = false

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if isOffline {
                    Button(role: .destructive, action: onRemove) {
                        Label("移除下载", systemImage: "trash")
                    }
                } else {
                    Button(action: onDownload) {
                        Label("下载至 Apple Watch", systemImage: "arrow.down.circle")
                    }
                }
            }
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                    showActionDialog = true
                }
            )
            .sheet(isPresented: $showActionDialog) {
                WatchTrackActionsSheet(
                    track: track,
                    isOffline: isOffline,
                    onDownload: onDownload,
                    onRemove: onRemove
                )
            }
    }
}

/// Apple Music's long-press sheet for a song: its title and artist on top,
/// then what can be done to it on this device.
struct WatchTrackActionsSheet: View {
    let track: Track
    let isOffline: Bool
    let onDownload: () -> Void
    let onRemove: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var router: WatchNavigationRouter

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.name)
                        .font(.headline)
                        .foregroundStyle(WatchTheme.primaryText)
                        .lineLimit(2)
                    Text(track.artistNames)
                        .font(.caption)
                        .foregroundStyle(WatchTheme.secondaryText)
                        .lineLimit(1)
                }
            }

            Section {
                if isOffline {
                    Button(role: .destructive) {
                        onRemove()
                        dismiss()
                    } label: {
                        actionLabel("从资料库删除", systemImage: "trash")
                    }
                    .accessibilityHint("从已下载中移除这首歌")

                    Button {
                        onRemove()
                        dismiss()
                    } label: {
                        actionLabel("移除下载项", systemImage: "xmark.circle")
                    }
                } else if !track.isGoCoLocal {
                    Button {
                        onDownload()
                        dismiss()
                    } label: {
                        actionLabel("下载至 Apple Watch", systemImage: "arrow.down.circle")
                    }
                }

                Button {
                    coordinator.playNext(track)
                    dismiss()
                    router.openNowPlaying(subPage: .queueOutput)
                } label: {
                    actionLabel("下一首播放", systemImage: "music.note.list")
                }
                .accessibilityHint("将这首歌加入待播清单顶部")
            }
        }
        .navigationTitle("")
        .listStyle(.plain)
    }

    private func actionLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        HStack {
            Text(title)
                .font(.headline)
            Spacer(minLength: 6)
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
        }
    }
}

// MARK: - Watch Audio Route Observer & System Route Picker Helper

@MainActor
final class WatchAudioOutputRouteMonitor: ObservableObject {
    /// The route as it stands right now, for a toolbar button that shows the
    /// output without owning an observer of its own.
    static var currentSymbol: String {
        WatchAudioOutputRouteMonitor.describe().symbol
    }

    static var currentName: String {
        WatchAudioOutputRouteMonitor.describe().name
    }

    private static func describe() -> (name: String, symbol: String) {
        guard let output = AVAudioSession.sharedInstance().currentRoute.outputs.first else {
            return ("选择音频输出", "airplayaudio")
        }
        let name = output.portName.isEmpty ? "蓝牙音频" : output.portName
        switch output.portType {
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            let symbol = name.localizedCaseInsensitiveContains("AirPods") ? "airpodspro" : "headphones"
            return (name, symbol)
        case .airPlay:
            return (name, "airplayaudio")
        case .builtInSpeaker:
            return (name, "applewatch.radiowaves.left.and.right")
        default:
            return (name, "hifispeaker.fill")
        }
    }

    @Published private(set) var currentOutputName: String = "手表扬声器"
    @Published private(set) var currentOutputSymbol: String = "applewatch.radiowaves.left.and.right"
    @Published private(set) var isExternalOutputConnected: Bool = false
    @Published private(set) var isPresentingPicker: Bool = false
    @Published private(set) var pickerFeedback: String?

    private var routeObserver: NSObjectProtocol?

    init() {
        refreshCurrentRoute()
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshCurrentRoute()
            }
        }
    }

    deinit {
        if let routeObserver {
            NotificationCenter.default.removeObserver(routeObserver)
        }
    }

    func refreshCurrentRoute() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard let output = outputs.first else {
            currentOutputName = "选择音频输出"
            currentOutputSymbol = "airplayaudio"
            isExternalOutputConnected = false
            return
        }

        currentOutputName = output.portName.isEmpty ? "蓝牙音频" : output.portName
        switch output.portType {
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            currentOutputSymbol = output.portName.localizedCaseInsensitiveContains("AirPods")
                ? "airpodspro"
                : "headphones"
            isExternalOutputConnected = true
        case .airPlay:
            currentOutputSymbol = "airplayaudio"
            isExternalOutputConnected = true
        case .builtInSpeaker:
            currentOutputSymbol = "applewatch.radiowaves.left.and.right"
            isExternalOutputConnected = false
        default:
            currentOutputSymbol = "hifispeaker.fill"
            isExternalOutputConnected = true
        }
    }

    /// Triggers the watchOS system Bluetooth / AirPlay audio output picker via
    /// `AVAudioSession` `.longFormAudio` activation (the native watchOS equivalent of `AVRoutePickerView`).
    func presentSystemRoutePicker(onComplete: (@MainActor () -> Void)? = nil) async {
        guard !isPresentingPicker else { return }
        isPresentingPicker = true
        pickerFeedback = nil
        defer {
            isPresentingPicker = false
            refreshCurrentRoute()
            onComplete?()
        }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try await session.activate(options: [])
            refreshCurrentRoute()
        } catch {
            pickerFeedback = error.localizedDescription
        }
    }
}
