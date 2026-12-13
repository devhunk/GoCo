import AVFoundation
import ComusicMusicKit
import SwiftUI
import WatchKit

// MARK: - Watch Color Palette

enum WatchTheme {
    static let accentUI = UIColor(red: 0.83, green: 0.73, blue: 0.58, alpha: 1)
    static let accent = Color(uiColor: accentUI)
    static let accentInk = Color(red: 0.13, green: 0.10, blue: 0.07)
    static let primaryText = Color(red: 0.98, green: 0.96, blue: 0.93)
    static let secondaryText = Color(red: 0.85, green: 0.82, blue: 0.78)
    static let connected = Color(red: 0.64, green: 0.80, blue: 0.69)
    static let secondarySurface = primaryText.opacity(0.12)
    static let elevatedSurface = primaryText.opacity(0.20)
    static let listRowSurface = Color(red: 0.16, green: 0.17, blue: 0.18)
    static let ambientStone = Color(red: 0.41, green: 0.40, blue: 0.37)
    static let ambientSlate = Color(red: 0.25, green: 0.30, blue: 0.32)
    static let playerStone = Color(red: 0.57, green: 0.55, blue: 0.51)
    static let playerSlate = Color(red: 0.40, green: 0.45, blue: 0.46)
    static let cardCornerRadius: CGFloat = 14
    static let artworkCornerRatio: CGFloat = 0.16

    static let libraryBackground = LinearGradient(
        colors: [
            Color(red: 0.14, green: 0.15, blue: 0.16),
            Color(red: 0.06, green: 0.07, blue: 0.08)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let radioCard = [
        Color(red: 0.43, green: 0.34, blue: 0.27),
        Color(red: 0.24, green: 0.19, blue: 0.16)
    ]

    static let dailyCard = [
        Color(red: 0.28, green: 0.37, blue: 0.40),
        Color(red: 0.14, green: 0.20, blue: 0.23)
    ]

    static let favoritesArtwork = LinearGradient(
        colors: [
            Color(red: 0.46, green: 0.34, blue: 0.32),
            Color(red: 0.26, green: 0.17, blue: 0.19)
        ],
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

    var body: some View {
        Group {
            if let cgImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .scaledToFill()
            } else {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image
                            .resizable()
                            .scaledToFill()
                    } else {
                        placeholder
                    }
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(.rect(cornerRadius: min(width, height) * cornerRadiusRatio, style: .continuous))
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [WatchTheme.listRowSurface, WatchTheme.ambientSlate],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: min(width, height) * 0.36, weight: .semibold))
                .foregroundStyle(WatchTheme.accent)
        }
    }
}

// MARK: - Playback Backdrop

struct WatchNowPlayingBackdrop: View {
    let artworkURL: String?
    let cgImage: CGImage?
    let artworkRGB: [Double]?
    var dimmed: Bool = false

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private var artworkTint: Color {
        guard let rgb = artworkRGB, rgb.count >= 3, rgb.prefix(3).allSatisfy(\.isFinite) else {
            return dimmed ? WatchTheme.ambientStone : WatchTheme.playerStone
        }
        let lift = dimmed ? 0 : 0.10
        return Color(
            red: 0.29 + lift + 0.33 * min(max(rgb[0], 0), 1),
            green: 0.28 + lift + 0.33 * min(max(rgb[1], 0), 1),
            blue: 0.26 + lift + 0.33 * min(max(rgb[2], 0), 1)
        )
    }

    var body: some View {
        Group {
            if isLuminanceReduced {
                Color.black
            } else {
                GeometryReader { geometry in
                    ZStack {
                        LinearGradient(
                            colors: dimmed
                                ? [WatchTheme.ambientStone, WatchTheme.ambientSlate]
                                : [WatchTheme.playerStone, WatchTheme.playerSlate],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )

                        RadialGradient(
                            colors: [artworkTint.opacity(0.85), .clear],
                            center: UnitPoint(x: 0.16, y: 0.56),
                            startRadius: 0,
                            endRadius: geometry.size.height * 0.78
                        )

                        if !dimmed {
                            blurredArtwork
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .saturation(0.43)
                                .blur(radius: 23)
                                .opacity(0.29)
                        }

                        LinearGradient(
                            colors: [
                                .black.opacity(dimmed ? 0.47 : 0.08),
                                .black.opacity(dimmed ? 0.70 : 0.29)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var blurredArtwork: some View {
        if let cgImage {
            Image(decorative: cgImage, scale: 1.0)
                .resizable()
                .scaledToFill()
        } else if let artworkURL, let url = URL(string: artworkURL) {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image
                        .resizable()
                        .scaledToFill()
                }
            }
        }
    }
}

// MARK: - Now Playing Toolbar Button

struct WatchNowPlayingToolbarButton: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var router: WatchNavigationRouter

    private var hasActiveTrack: Bool {
        coordinator.currentTrack != nil
    }

    var body: some View {
        Button {
            router.openNowPlaying(subPage: .controls)
        } label: {
            Image(systemName: hasActiveTrack ? "waveform" : "play.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WatchTheme.primaryText)
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: coordinator.isPlaying && hasActiveTrack)
        }
        .accessibilityLabel("正在播放")
        .accessibilityHint("轻点打开正在播放控制界面")
    }
}

// MARK: - Track Row

struct WatchTrackRowView: View {
    let track: Track
    var isCurrent: Bool = false
    var showsProvider: Bool = false
    var isOffline: Bool = false
    var downloadProgress: Double? = nil

    /// An imported file has no platform. `Track.provider` still falls back to
    /// NetEase for such tracks, so name it "本地文件" rather than labelling
    /// the user's own audio with a music service.
    private var providerLabel: String {
        track.platformSong == nil ? "本地文件" : track.provider.name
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
        if isOffline { parts.append("已离线缓存") }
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
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(isCurrent ? WatchTheme.accent : WatchTheme.primaryText)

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
        if let progress = downloadProgress {
            ProgressView(value: progress)
                .progressViewStyle(.circular)
                .frame(width: 16, height: 16)
                .tint(WatchTheme.accent)
        } else if isCurrent {
            Image(systemName: "waveform")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(WatchTheme.accent)
        } else if isOffline {
            Image(systemName: "arrow.down.circle.fill")
                .font(.caption2)
                .foregroundStyle(WatchTheme.secondaryText)
        }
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
    func watchLibraryBackground() -> some View {
        scrollContentBackground(.hidden)
            .background {
                WatchLibraryBackground()
            }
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

private struct WatchLibraryBackground: View {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        Group {
            if isLuminanceReduced {
                Color.black
            } else {
                WatchTheme.libraryBackground
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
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
                        Label("移除缓存", systemImage: "trash")
                    }
                } else {
                    Button(action: onDownload) {
                        Label("下载到手表", systemImage: "arrow.down.circle")
                    }
                    .tint(WatchTheme.accent)
                }
            }
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                    showActionDialog = true
                }
            )
            .confirmationDialog(track.name, isPresented: $showActionDialog, titleVisibility: .visible) {
                if isOffline {
                    Button("移除离线缓存", role: .destructive, action: onRemove)
                } else {
                    Button("下载到手表", action: onDownload)
                }
            }
    }
}

// MARK: - Watch Audio Route Observer & System Route Picker Helper

@MainActor
final class WatchAudioOutputRouteMonitor: ObservableObject {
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
    func presentSystemRoutePicker() async {
        guard !isPresentingPicker else { return }
        isPresentingPicker = true
        pickerFeedback = nil
        defer {
            isPresentingPicker = false
            refreshCurrentRoute()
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
