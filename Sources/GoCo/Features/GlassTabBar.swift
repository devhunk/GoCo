#if os(iOS)
import SwiftUI

enum IOSTab: Hashable {
    case home, search, transfer, library
}

extension IOSTab {
    /// Bottom navigation order shared by iPhone and compact windows.
    static let barItems: [GlassTabBar.Item] = [
        .init(tab: .home, title: "主页", icon: "house"),
        .init(tab: .search, title: "浏览", icon: "safari"),
        .init(tab: .transfer, title: "传输", icon: "applewatch"),
        .init(tab: .library, title: "资料库", icon: NavigationSymbol.library),
    ]
}

private struct CompactWindowLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var compactWindowLayout: Bool {
        get { self[CompactWindowLayoutKey.self] }
        set { self[CompactWindowLayoutKey.self] = newValue }
    }
}

/// The phone presentation is shared by iPhone and every compact app window.
struct PhonePageLayout: DynamicProperty {
    var contentInset: CGFloat { isEnabled ? Theme.Spacing.phonePage : Theme.Layout.contentInset }
    @Environment(\.compactWindowLayout) private var compactWindowLayout
    var isEnabled: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone || compactWindowLayout
        #else
        compactWindowLayout
        #endif
    }
}

enum WindowLayout {
    static let compactWidth: CGFloat = 760
    #if os(macOS)
    // Playback needs more room for two columns than browsing with a sidebar.
    static let singleColumnPlayerWidth: CGFloat = 1180
    #endif
    static let minimumWidth: CGFloat = 360
}


/// The navigation capsule stays fully expanded; every tab, search included,
/// is a regular item in it.
struct GlassTabBar: View {
    struct Item: Identifiable {
        let tab: IOSTab
        let title: LocalizedStringKey
        let icon: String
        var id: IOSTab { tab }
    }

    let items: [Item]
    @Binding var selection: IOSTab
    var onReselect: (IOSTab) -> Void = { _ in }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Finger x (in content space) while actively dragging the pill; nil at rest.
    @State private var dragX: CGFloat?
    @State private var isDragging = false
    @GestureState private var isTouching = false
    @State private var suppressNextReselect = false

    private let innerInset: CGFloat = 4
    /// The default bar height, kept as a minimum rather than a hard height so
    /// the bar is not forced into a 56pt box at larger text sizes. The chrome
    /// that hosts the bar reserves a fixed height
    /// (`Theme.Layout.FloatingChrome.tabBarHeight` = 56 + 2 × 4pt), owned by
    /// IOSMainWindow/MainWindow, so the symbol and label sizes are capped just
    /// below what that box holds: uncapped, the accessibility sizes would draw
    /// outside the capsule instead of merely looking small.
    private let contentHeight: CGFloat = 56
    @ScaledMetric(relativeTo: .body) private var scaledIconSize: CGFloat = 23
    @ScaledMetric(relativeTo: .body) private var scaledLibraryIconSize: CGFloat = 26
    @ScaledMetric(relativeTo: .caption2) private var scaledLabelSize: CGFloat = 10
    /// 23pt/10pt/26pt at the default size, growing to 29/15/30 at the largest
    /// text: 30 + 3 + 18 ≈ 51pt of the 56pt content box, so nothing clips.
    private var iconSize: CGFloat { min(scaledIconSize, 29) }
    private var libraryIconSize: CGFloat { min(scaledLibraryIconSize, 30) }
    private var labelSize: CGFloat { min(scaledLabelSize, 15) }
    private var settle: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.82)
    }

    var body: some View {
        GeometryReader { geo in
            let count = max(items.count, 1)
            let cellW = max(geo.size.width, 1) / CGFloat(count)
            let selectedIndex = items.firstIndex { $0.tab == selection } ?? 0
            let restX = cellW * (CGFloat(selectedIndex) + 0.5)
            let pillX = isDragging
                ? min(max(dragX ?? restX, cellW / 2), geo.size.width - cellW / 2)
                : restX

            ZStack(alignment: .leading) {
                selectionPill
                    .frame(width: cellW - 8, height: geo.size.height)
                    .position(x: pillX, y: geo.size.height / 2)
                    .animation(isDragging ? nil : settle, value: selection)

                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    Button {
                        guard !isDragging, !suppressNextReselect else { return }
                        if selection == item.tab { onReselect(item.tab) }
                        else { select(item.tab, animation: settle) }
                    } label: {
                        itemLabel(item)
                    }
                    .buttonStyle(InstantPressFeedbackStyle(reduceMotion: true))
                    .accessibilityAddTraits(selection == item.tab ? .isSelected : [])
                    .frame(width: cellW, height: geo.size.height)
                    .position(x: cellW * (CGFloat(index) + 0.5), y: geo.size.height / 2)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(dragGesture(cellW: cellW, count: count))
        }
        .onChange(of: isTouching) { touching in
            // A cancelled touch never calls `onEnded`; defer so a normal release's
            // `onEnded` commits the final tab first.
            guard !touching, isDragging else { return }
            DispatchQueue.main.async {
                guard isDragging else { return }
                withAnimation(settle) {
                    isDragging = false
                    dragX = nil
                }
            }
        }
        .frame(minHeight: contentHeight)
        .padding(innerInset)
        .blocksTouchPassThrough(in: Capsule())
        .modifier(LegacyTabSurface())
    }

    private func itemLabel(_ item: GlassTabBar.Item) -> some View {
        let isSelected = selection == item.tab
        return VStack(spacing: 3) {
            Group {
                if item.icon == NavigationSymbol.library {
                    LibraryStackIcon().frame(width: libraryIconSize, height: libraryIconSize)
                } else {
                    Image(systemName: item.icon)
                        .font(.system(size: iconSize, weight: .semibold))
                        .symbolVariant(.fill)
                }
            }
            Text(item.title)
                .font(.system(size: labelSize, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(isSelected
                         ? AnyShapeStyle(Theme.accent)
                         : AnyShapeStyle(Color.primary.opacity(0.8)))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : AppAnimation.quick, value: isSelected)
    }

    /// The sliding indicator — a bar-height capsule with Telegram's faint tint.
    private var selectionPill: some View {
        Capsule(style: .continuous)
            .fill(colorScheme == .dark
                  ? Color.white.opacity(0.10)
                  : Color.black.opacity(0.075))
    }

    private func index(for x: CGFloat, cellW: CGFloat, count: Int) -> Int {
        min(max(Int(x / cellW), 0), count - 1)
    }

    private func select(_ tab: IOSTab, animation: Animation?) {
        guard tab != selection else { return }
        withAnimation(animation) { selection = tab }
        AppHaptics.selection()
    }

    private func dragGesture(cellW: CGFloat, count: Int) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($isTouching) { _, state, _ in state = true }
            .onChanged { value in
                guard !items.isEmpty else { return }
                if !isDragging {
                    // Wait for a clear horizontal intent before "lifting" the pill,
                    // so a plain tap slides rather than teleporting to the finger.
                    guard abs(value.translation.width) > abs(value.translation.height),
                          abs(value.translation.width) >= 8 else { return }
                    isDragging = true
                }
                dragX = value.location.x
                let tab = items[index(for: value.location.x, cellW: cellW, count: count)].tab
                select(tab, animation: reduceMotion ? nil : AppAnimation.quick)
            }
            .onEnded { value in
                guard isDragging, !items.isEmpty else { return }
                let tab = items[index(for: value.location.x, cellW: cellW, count: count)].tab
                suppressNextReselect = true
                select(tab, animation: settle)
                withAnimation(settle) { dragX = nil; isDragging = false }
                DispatchQueue.main.async { suppressNextReselect = false }
            }
    }
}

/// Shared floating glass material for the tab capsule.
struct LegacyTabSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.modifier(FloatingGlassSurface(shape: Capsule()))
    }
}

/// Renders mini-player content inside either a system-owned tab accessory or
/// the material-backed compatibility overlay used before iOS 26.
///
/// Do not add a background for `bottomAccessory` or `inlineAccessory`: the
/// tab view owns their Liquid Glass surface and adding another material creates
/// a visibly nested card.
struct IOSMiniPlayerBar: View {
    enum Presentation {
        case bottomAccessory
        case inlineAccessory
        case legacyOverlay
        case compactOverlay

        var isInline: Bool { self == .inlineAccessory || self == .compactOverlay }
        var drawsBackground: Bool { self == .legacyOverlay || self == .compactOverlay }
    }

    @EnvironmentObject private var player: PlayerService
    let presentation: Presentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        playerBarSurface
            .simultaneousGesture(expandGesture)
    }

    @ViewBuilder
    private var playerBarSurface: some View {
        if presentation.drawsBackground {
            content
                .blocksTouchPassThrough(in: Capsule())
                .modifier(FloatingGlassSurface(shape: Capsule()))
        } else {
            content
        }
    }

    // Cover, type, control sizes and spacing follow MeloX's iOS mini player.
    private var content: some View {
        HStack(spacing: presentation.isInline ? 8 : 10) {
            Button(action: showNowPlaying) {
                trackSummary
            }
            .buttonStyle(InstantPressFeedbackStyle(reduceMotion: reduceMotion))
            .accessibilityLabel(nowPlayingAccessibilityLabel)
            .accessibilityHint("打开正在播放")

            if !presentation.isInline {
                PlayerTransportButton(icon: "backward.fill", label: "上一首", size: controlIconSize,
                                      width: controlSize, tint: PlayerControlAppearance.barTint, height: controlSize, disabled: player.isFMMode,
                                      action: player.previousTapped)
                    .transition(presentation.drawsBackground ? .identity : .opacity)
            }

            PlayerPlayPauseButton(isPlaying: player.isPlaying, isLoading: player.showsPlaybackLoading,
                                  size: controlIconSize, width: controlSize, tint: PlayerControlAppearance.barTint,
                                  height: controlSize, action: player.playPauseTapped)

            if !presentation.isInline {
                PlayerTransportButton(icon: "forward.fill", label: "下一首", size: controlIconSize,
                                      width: controlSize, tint: PlayerControlAppearance.barTint, height: controlSize, action: player.nextTapped)
                    .transition(presentation.drawsBackground ? .identity : .opacity)
            }
        }
        .padding(.horizontal, presentation.isInline ? 8 : 12)
        // 44pt controls + 2 × 4pt = the legacy capsule's 52pt exactly, so the
        // capsule does not change size and still fills the 52pt slot the chrome
        // reserves (Theme.Layout.FloatingChrome.miniPlayerHeight). The inline
        // accessory is system-hosted and grows by only 2pt (42 → 44pt).
        .padding(.vertical, presentation.isInline ? 0 : 4)
        .frame(maxWidth: .infinity)
        .animation(AppAnimation.quick, value: presentation.isInline)
    }

    private var trackSummary: some View {
        HStack(spacing: presentation.isInline ? 8 : 10) {
            CachedAsyncImage(url: player.currentTrack?.album.picUrl?.resizedImageURL(128))
                .frame(
                    width: artworkSize,
                    height: artworkSize
                )
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 4, y: 1)

            VStack(alignment: .leading, spacing: 1) {
                Text(player.currentTrack?.name ?? String(localized: "未在播放"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .contentTransition(.opacity)

                // The compact inline accessory has room for the title only.
                if !presentation.isInline {
                    Text(trackSubtitle ?? "GoCo")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? nil : AppAnimation.quick, value: player.currentTrack?.id)
        }
        .contentShape(Rectangle())
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var artworkSize: CGFloat {
        presentation.isInline ? 30 : 40
    }

    /// 44pt minimum hit target (keeping the `.title3`-sized 20pt symbol and
    /// the 36pt pressed-state circle). The bar is dragged to open Now
    /// Playing, so a 36pt target let a small slip during that gesture open
    /// the player instead of pressing the button.
    private let controlSize: CGFloat = 44
    private let controlIconSize: CGFloat = 20

    private var trackSubtitle: String? {
        player.playbackStoppedByFailure ? String(localized: "暂时无法播放") : player.currentTrack?.artistNames
    }

    private var nowPlayingAccessibilityLabel: String {
        let title = player.currentTrack?.name ?? String(localized: "正在播放")
        guard let subtitle = trackSubtitle, !subtitle.isEmpty else {
            return title
        }
        return "\(title)，\(subtitle)"
    }

    private var expandGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onEnded { value in
                #if os(iOS)
                guard NowPlayingPresentationMetrics.shouldExpandFromMiniPlayer(
                    translation: value.translation.height,
                    predictedTranslation: value.predictedEndTranslation.height
                ) else { return }
                #else
                guard value.translation.height < -24 || value.predictedEndTranslation.height < -60 else { return }
                #endif
                showNowPlaying()
            }
    }

    private func showNowPlaying() {
        // The bar stays visible while idle; there is no player page to open yet.
        guard player.hasCurrentTrack else { return }
        #if os(iOS)
        if #available(iOS 18.0, *) {
            player.showNowPlaying = true
        } else {
            withAnimation(reduceMotion ? AppAnimation.quick : NowPlayingPresentationMetrics.presentationAnimation) {
                player.showNowPlaying = true
            }
        }
        #else
        withAnimation(reduceMotion ? AppAnimation.quick : AppAnimation.smooth) { player.showNowPlaying = true }
        #endif
    }
}

private struct InstantPressFeedbackStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.98 : 1)
            .animation(AppAnimation.quick, value: configuration.isPressed)
    }
}

/// Where the round buttons beside the mini player lead.
enum LandscapeShortcut: Hashable {
    case tab(IOSTab)
    case library(Destination)

    static let leading: [LandscapeShortcut] = [.tab(.home), .tab(.search), .tab(.transfer), .tab(.library)]
    static let trailing: [LandscapeShortcut] = [.library(.cloud), .library(.recents), .library(.downloaded), .library(.collections)]

    var icon: String {
        switch self {
        case .tab(.home): return "house"
        case .tab(.search): return "safari"
        case .tab(.transfer): return "applewatch"
        case .tab(.library): return NavigationSymbol.library
        case .library(.cloud): return "icloud"
        case .library(.recents): return "clock"
        case .library(.downloaded): return "arrow.down"
        default: return "star"
        }
    }

    var title: String {
        switch self {
        case .tab(.home): return String(localized: "主页")
        case .tab(.search): return String(localized: "浏览")
        case .tab(.transfer): return String(localized: "传输")
        case .tab(.library): return String(localized: "资料库")
        case .library(.cloud): return String(localized: "云盘")
        case .library(.recents): return String(localized: "最近")
        case .library(.downloaded): return String(localized: "已下载")
        default: return String(localized: "收藏")
        }
    }
}


/// The iPhone's landscape chrome: round shortcuts on both sides of the mini player,
/// in place of the tab bar. Laid out against the whole screen, so it sits the same
/// over Cover Flow and over ordinary pages.
struct LandscapeChromeBar: View {
    static let height: CGFloat = 52
    static let bottomInset: CGFloat = 12
    /// Clears the notch and the rounded corners on either side.
    static let sideInset: CGFloat = 52
    /// What pages keep clear above the screen's bottom edge.
    static let clearance: CGFloat = height + bottomInset

    var current: LandscapeShortcut?
    var transitionNamespace: Namespace.ID? = nil
    let onSelect: (LandscapeShortcut) -> Void

    private let side: CGFloat = 44
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            shortcuts(LandscapeShortcut.leading)
            IOSMiniPlayerBar(presentation: .legacyOverlay)
                .frame(maxWidth: 440)
                .modifier(TransitionSource(namespace: transitionNamespace))
            shortcuts(LandscapeShortcut.trailing)
        }
        .frame(height: Self.height)
        .padding(.horizontal, Self.sideInset)
        .padding(.bottom, Self.bottomInset)
    }

    private func shortcuts(_ items: [LandscapeShortcut]) -> some View {
        HStack(spacing: 8) {
            ForEach(items, id: \.self) { item in
                let isCurrent = item == current
                Button {
                    if !isCurrent { AppHaptics.selection() }
                    onSelect(item)
                } label: {
                    NavigationIcon(name: item.icon)
                        .frame(width: 19, height: 19)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(isCurrent ? Theme.accent : .primary)
                        .frame(width: side, height: side)
                        .compatGlass(interactive: true, in: Circle())
                        .contentShape(Circle())
                        .animation(reduceMotion ? nil : AppAnimation.quick, value: isCurrent)
                }
                .buttonStyle(.pressable)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.quick, value: current)
    }

    private struct TransitionSource: ViewModifier {
        let namespace: Namespace.ID?
        func body(content: Content) -> some View {
            #if os(iOS)
            if let namespace { content.nowPlayingTransitionSource(in: namespace) } else { content }
            #else
            content
            #endif
        }
    }
}
#endif
