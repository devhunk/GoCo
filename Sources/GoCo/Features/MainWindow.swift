import SwiftUI

struct MainWindow: View {
    private let externalPath: Binding<[Destination]>?
#if os(macOS)
    @State private var destinationAfterPlayerDismissal: Destination?
#endif
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.nowPlayingTransitionNamespace) private var compactPlayerNamespace
    @Environment(\.iPadChrome) private var iPadChrome
    @Environment(\.legacyIPadSystemInsets) private var legacySystemInsets
    @Environment(\.legacyIPadKeyboardOverlap) private var legacyKeyboardOverlap
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    // App-switcher snapshots can temporarily propose a compact size class.
    // Letting the split view adapt then destroys the entire detail subtree.
    // Real foreground multitasking changes must still adapt normally.
    @State private var activeSizeClass: UserInterfaceSizeClass?
    @StateObject private var scrollPositions = SceneScrollPositionStore()
    @State private var viewportSize = SceneViewportSize()
    @State private var compactPageBackground: Color?
    #endif
    #if os(macOS)
    // Observe only the chrome flags. Every other PlayerService change (queue,
    // buffering, lyrics, quality) would otherwise re-render the window and
    // re-diff the whole hosted navigation tree.
    @ObservedObject private var playerChrome = PlayerChromeState.shared
    private var player: PlayerService { PlayerService.shared }
    private var showNowPlayingBinding: Binding<Bool> {
        Binding(get: { PlayerService.shared.showNowPlaying },
                set: { PlayerService.shared.showNowPlaying = $0 })
    }
    #else
    @EnvironmentObject private var player: PlayerService
    #endif
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var toasts: ToastCenter

    #if os(macOS)
    @StateObject private var artworkStore = NowPlayingArtworkStore()
    @State private var browsingViewportSize: CGSize?
    #else
    @EnvironmentObject private var artworkStore: NowPlayingArtworkStore
    #endif
    @State private var compactWindowLayout = false
    @State private var compactLibraryVisible = false
    @State private var selection: SidebarItem = .home
    @State private var sidebarSearchFocusRequested = false
    @State private var localPath: [Destination] = []
    @State private var showLogin = false
    @State private var mainColumnGeometry = MainColumnGeometry()

    init(path: Binding<[Destination]>? = nil) {
        externalPath = path
    }

    private var path: [Destination] {
        get { externalPath?.wrappedValue ?? localPath }
        nonmutating set {
            if let externalPath {
                externalPath.wrappedValue = newValue
            } else {
                localPath = newValue
            }
        }
    }

    private var pathBinding: Binding<[Destination]> {
        externalPath ?? $localPath
    }

    private var sidebarSelection: Binding<SidebarItem> {
        Binding(get: { selection }, set: selectSidebarItem)
    }

    private func selectSidebarItem(_ item: SidebarItem) {
        compactLibraryVisible = false
        path = []
        selection = item
    }

    private func navigate(to destination: Destination) {
        if compactWindowLayout {
            path.appendIfNotCurrent(destination)
        } else if let item = destination.sidebarRoot {
            selectSidebarItem(item)
        } else {
            path.appendIfNotCurrent(destination)
        }
    }

    var body: some View {
        Group {
            #if os(iOS)
            GeometryReader { viewport in
                let size = viewportSize.resolved(viewport.size, active: scenePhase == .active)
                windowContent
                    .environment(\.sceneScrollStore, scrollPositions)
                    .environment(\.horizontalSizeClass,
                        UIDevice.current.userInterfaceIdiom == .pad ? (compactWindowLayout ? .compact : .regular) :
                            (scenePhase == .active ? horizontalSizeClass : (activeSizeClass ?? horizontalSizeClass)))
                    .frame(width: size.width, height: size.height)
                    .onAppear {
                        if scenePhase == .active { compactWindowLayout = viewport.size.width < WindowLayout.compactWidth }
                        viewportSize.record(viewport.size, active: scenePhase == .active)
                        if scenePhase == .active { activeSizeClass = horizontalSizeClass }
                    }
                    .onChange(of: horizontalSizeClass) { sizeClass in
                        if scenePhase == .active { activeSizeClass = sizeClass }
                    }
                    .onChange(of: viewport.size) { size in
                        if scenePhase == .active { compactWindowLayout = size.width < WindowLayout.compactWidth }
                        viewportSize.record(size, active: scenePhase == .active)
                    }
                    .onChange(of: scenePhase) { phase in
                        viewportSize.record(viewport.size, active: phase == .active)
                        if phase == .active {
                            compactWindowLayout = viewport.size.width < WindowLayout.compactWidth
                            activeSizeClass = horizontalSizeClass
                        }
                    }
            }
            #else
            GeometryReader { viewport in
                // The opaque player covers browsing content. Keep that content's
                // layout stable during live resize instead of reflowing both pages.
                let browsingSize = player.showNowPlaying ? (browsingViewportSize ?? viewport.size) : viewport.size
                windowContent
                    .frame(width: browsingSize.width, height: browsingSize.height, alignment: .topLeading)
                    .clipped()
                    .onAppear {
                        browsingViewportSize = viewport.size
                        compactWindowLayout = viewport.size.width < WindowLayout.compactWidth
                    }
                    .onGeometryChange(for: Bool.self) { geometry in
                        geometry.size.width < WindowLayout.compactWidth
                    } action: { compact in
                        if !player.showNowPlaying { compactWindowLayout = compact }
                    }
                    .onChange(of: player.showNowPlaying) { _ in
                        browsingViewportSize = viewport.size
                        compactWindowLayout = viewport.size.width < WindowLayout.compactWidth
                    }
            }
            // The wide canvas already extends under the hidden titlebar. The
            // resize-stabilizing frame must receive that full height as well;
            // otherwise its clip cuts off the child's safe-area extension.
            .ignoresSafeArea(.container, edges: compactWindowLayout ? [] : .top)
            #endif
        }
        #if os(iOS)
        .modifier(IPadSplitStyle())
        #endif
        #if os(iOS)
        .background {
            if iPadChrome == .native && !compactWindowLayout {
                IPadMainColumnGeometryReader(geometry: mainColumnGeometry)
            }
        }
        #endif
        #if os(iOS)
        .backgroundPreferenceValue(AppPageBackgroundKey.self) { color in
            (color ?? Theme.LikedMusic.background(colorScheme))
                .ignoresSafeArea(.container)
        }
        #endif
        .coordinateSpace(name: "mainWindow")
        .playerChrome(geometry: mainColumnGeometry)
        .environment(\.compactWindowLayout, compactWindowLayout)
        #if os(macOS)
        .modifier(OfflinePlaybackAlert(player: player, onDownloads: { openDestination(.downloaded) }))
        .modifier(MeteredDownloadAlert())
        .modifier(AddToPlaylistPresentation())
        #endif
        .environment(\.openLogin, { showLogin = true })
        .environment(\.openDestination, openDestination)
        #if os(macOS)
        .modifier(PlaybackLifecycle())
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .showDownloadedMusic)) { _ in
            openDestination(.downloaded)
        }
        .onReceive(NotificationCenter.default.publisher(for: .showSettings)) { _ in
            player.showNowPlaying = false
            selectSidebarItem(.settings)
        }
        #if os(macOS)
        .environmentObject(artworkStore)
        #endif
        .task {
#if os(macOS)
            artworkStore.setArtworkNeeded(needsCurrentArtwork)
#endif
            DesktopLyricsController.shared.sync(with: settings.showDesktopLyrics)
            await DownloadManager.shared.start()
            if GoCoPaths.isOfflineUITest { selection = .downloaded }
            await account.bootstrap()
        }
        .onChange(of: account.sessionRevision) { _ in
            path = []
            if selection != .settings { selection = .home }
        }
        .onChange(of: settings.showDesktopLyrics) { _ in
            DesktopLyricsController.shared.sync(with: settings.showDesktopLyrics)
        }
        #if os(macOS)
        .onChange(of: settings.showMainWindowAmbientBackground) { _ in
            artworkStore.setArtworkNeeded(needsCurrentArtwork)
        }
        // Warm the cover as soon as a track loads: the now-playing page only
        // slides in smoothly when the artwork is already in memory.
        .onChange(of: player.hasCurrentTrack) { _ in
            artworkStore.setArtworkNeeded(needsCurrentArtwork)
        }
        #endif
        .onChange(of: player.showNowPlaying) { _ in
            #if os(macOS)
            artworkStore.setArtworkNeeded(needsCurrentArtwork)
            #endif
        }
        .sheet(isPresented: $showLogin) {
            LoginSheet()
        }
        .modifier(FirstLaunchOnboarding())
        #if os(macOS)
        // iOS presents Now Playing exclusively in IOSMainWindow. Adding it
        // here as well leaves a second player visible behind a dragged cover.
        .overlay {
            // Preserve the surface across Dock and Mission Control transitions.
            // Animation leaves observe visibility themselves; the navigation
            // and hosting trees must not rebuild when occlusion changes.
                DesktopNowPlayingPresentation(isPresented: showNowPlayingBinding,
                    onDismissed: {
                        if let destination = destinationAfterPlayerDismissal {
                            destinationAfterPlayerDismissal = nil
                            navigate(to: destination)
                        }
                    }) {
                    NowPlayingView(onOpenDestination: openDestination,
                        backgroundColorScheme: settings.appearance.colorScheme ?? colorScheme)
                        .environmentObject(artworkStore)
                        .background(ArrowCursorOverride())
                        .modifier(ToastOverlay(topPadding: 12))
                }
                .ignoresSafeArea(.container)
        }
        // iOS shows toasts once, from IOSMainWindow, which embeds this view.
        .modifier(ToastOverlay(enabled: !player.showNowPlaying, topPadding: 12))
        #endif
    }

    @ViewBuilder
    private var windowContent: some View {
        if compactWindowLayout {
            compactInterface
        } else {
        #if os(iOS)
        // Keep chrome outside navigation so pushes preserve its identity.
        // Each destination reserves its own sidebar and playback clearance.
        if iPadChrome == .legacy {
            legacyFloatingInterface
        } else {
            ZStack(alignment: .bottom) {
                splitInterface
                IPadMainColumnPlayerBar(geometry: mainColumnGeometry)
            }
        }
        #else
        desktopFloatingInterface
        #endif
        }
    }

    private var compactTab: Binding<IOSTab> {
        Binding(get: {
            if compactLibraryVisible { return .library }
            switch selection {
            case .home: return .home
            case .search: return .search
            #if os(iOS)
            case .transfer: return .transfer
            #endif
            default: return .library
            }
        }, set: { tab in
            if tab == .library {
                path = []
                compactLibraryVisible = true
            } else {
                #if os(iOS)
                let target: SidebarItem = switch tab {
                case .home: .home
                case .search: .search
                case .transfer: .transfer
                case .library: .account
                }
                selectSidebarItem(target)
                #else
                selectSidebarItem(tab == .home ? .home : .search)
                #endif
            }
        })
    }

    private var compactBottomChromeHeight: CGFloat {
        let metrics = Theme.Layout.FloatingChrome.self
        return metrics.fullChromeClearance - metrics.extraPadding
    }

    private var compactInterface: some View {
        GeometryReader { viewport in
            Group {
                #if os(iOS)
                if iPadChrome == .legacy {
                    CompactChromeHost(chromeHeight: compactBottomChromeHeight,
                                      onPageBackgroundChange: { compactPageBackground = $0 }) {
                        compactNavigation(width: viewport.size.width)
                    } chrome: {
                        compactBottomChrome
                    }
                    // Preferences do not cross a hosting-controller boundary.
                    .preference(key: AppPageBackgroundKey.self, value: compactPageBackground)
                } else {
                    compactSwiftUIInterface(width: viewport.size.width)
                }
                #else
                compactSwiftUIInterface(width: viewport.size.width)
                #endif
            }
            #if os(iOS)
            .padding(.bottom, iPadChrome == .legacy ? legacyKeyboardOverlap : 0)
            #endif
            .onAppear { mainColumnGeometry.update(.init(frame: CGRect(origin: .zero, size: viewport.size))) }
            .onChange(of: viewport.size) { mainColumnGeometry.update(.init(frame: CGRect(origin: .zero, size: $0))) }
        }
    }

    private func compactNavigation(width: CGFloat) -> some View {
        detailStack
            .environment(\.musicLibraryContentWidth, width)
            .safeAreaInset(edge: .bottom, spacing: Theme.Layout.FloatingChrome.extraPadding) {
                Color.clear.frame(height: compactBottomChromeHeight)
            }
            .clipped()
    }

    private func compactSwiftUIInterface(width: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            compactNavigation(width: width)
            compactBottomChrome.zIndex(1)
        }
    }

    private var compactBottomChrome: some View {
        VStack(spacing: Theme.Layout.FloatingChrome.barSpacing) {
            IOSMiniPlayerBar(presentation: .legacyOverlay)
                .frame(height: Theme.Layout.FloatingChrome.miniPlayerHeight)
                .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
                #if os(iOS)
                .nowPlayingTransitionSource(in: compactPlayerNamespace)
                #else
                .modifier(NowPlayingZoomSourceReporter())
                #endif
            GlassTabBar(items: IOSTab.barItems, selection: compactTab, onReselect: { _ in path = [] })
            .frame(height: Theme.Layout.FloatingChrome.tabBarHeight)
            .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
        }
        .padding(.bottom, Theme.Layout.FloatingChrome.bottomMargin)
        .frame(height: compactBottomChromeHeight)
        .background {
            // Transparent padding and gaps belong to the chrome too. A hit
            // shape alone stops taps reaching the page; a tap gesture here
            // would win iPadOS 16's fuzzy finger hit-testing over the buttons.
            Color.clear
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
    }

    #if os(macOS)
    /// Navigation owns the canvas; the sidebar and dock float above it.
    private var desktopFloatingInterface: some View {
        GeometryReader { viewport in
            // Match the iPad's floating sidebar before falling back to phone navigation.
            let sidebarWidth = min(Theme.Layout.sidebarWidth, max(180, viewport.size.width * 0.32))
            let leadingClearance = sidebarWidth + 20
            let layout = MainColumnGeometry.Layout(frame: CGRect(
                x: leadingClearance, y: 0,
                width: max(0, viewport.size.width - leadingClearance),
                height: viewport.size.height))
            ZStack(alignment: .leading) {
                DesktopNavigationTransition(selection: selection, path: path) {
                    detailStack
                }
                    // Match the sidebar canvas; DesktopContentClearance owns the top inset.
                    .ignoresSafeArea(.container, edges: .top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .overlay {
                        if settings.showMainWindowAmbientBackground {
                            MainWindowAmbientBackground(
                                colors: artworkStore.colors,
                                intensity: settings.mainWindowAmbientBackgroundIntensity
                            )
                            .ignoresSafeArea()
                        }
                    }
                SidebarView(selection: sidebarSelection, onSearchSelected: {
                    path = []
                    sidebarSearchFocusRequested = true
                })
                    .frame(width: sidebarWidth)
                    .modifier(DesktopFloatingSurface())
                    .padding(.leading, SidebarLayout.outerInset)
                    .padding(.top, DesktopChromeLayout.topInset)
                    .padding(.bottom, SidebarLayout.outerInset)
            }
            .background(Theme.LikedMusic.background(colorScheme))
            .onAppear { mainColumnGeometry.update(layout) }
            .onChange(of: layout) { mainColumnGeometry.update($0) }
        }
        .ignoresSafeArea(.container, edges: .top)
    }
    #endif

    #if os(iOS)
    /// The navigation stack owns the full canvas. Chrome is composed above it,
    /// while each destination reserves space for controls without splitting
    /// the underlying page background into separate columns.
    private var legacyFloatingInterface: some View {
        GeometryReader { viewport in
            let sidebarWidth = min(Theme.Layout.sidebarWidth, max(180, viewport.size.width * 0.32))
            let leadingClearance = sidebarWidth + 20
            let layout = MainColumnGeometry.Layout(frame: CGRect(
                x: leadingClearance, y: 0,
                width: max(0, viewport.size.width - leadingClearance),
                height: viewport.size.height))
            ZStack(alignment: .leading) {
                detailStack
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // The full-screen canvas includes system indicator areas;
                    // shelves still cannot draw outside the window.
                    .clipped()
                    .overlay {
                        if settings.showMainWindowAmbientBackground {
                            MainWindowAmbientBackground(
                                colors: artworkStore.colors,
                                intensity: settings.mainWindowAmbientBackgroundIntensity
                            )
                            .ignoresSafeArea(.container)
                        }
                    }
                SidebarView(selection: sidebarSelection, onSearchSelected: {
                    path = []
                    sidebarSearchFocusRequested = true
                })
                    .frame(width: sidebarWidth)
                    .modifier(IPadFloatingSurface())
                    .padding(.top, legacySystemInsets.top + SidebarLayout.outerInset)
                    .padding(.bottom, legacySystemInsets.bottom + legacyKeyboardOverlap + SidebarLayout.outerInset)
                    .padding(.leading, SidebarLayout.outerInset)
            }
            .overlay(alignment: .bottom) {
                IPadMainColumnPlayerBar(geometry: mainColumnGeometry)
                    .padding(.bottom, legacySystemInsets.bottom + legacyKeyboardOverlap)
            }
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            .onAppear { mainColumnGeometry.update(layout) }
            .onChange(of: layout) { next in
                if scenePhase == .active { mainColumnGeometry.update(next) }
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active { mainColumnGeometry.update(layout) }
            }
        }
    }
    #endif

    #if os(iOS)
    private var splitInterface: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            sidebarColumn
        } detail: {
            IPadDetailColumnContent(geometry: mainColumnGeometry) {
                detailStack
            }
            .overlay {
                if settings.showMainWindowAmbientBackground {
                    MainWindowAmbientBackground(
                        colors: artworkStore.colors,
                        intensity: settings.mainWindowAmbientBackgroundIntensity
                    )
                    .ignoresSafeArea(.container, edges: [.top, .bottom])
                }
            }
        }
    }

    @ViewBuilder
    private var sidebarColumn: some View {
        let sidebar = SidebarView(selection: sidebarSelection, onSearchSelected: {
            path = []
            sidebarSearchFocusRequested = true
        })
        if #available(iOS 26.0, *), iPadChrome == .native {
            sidebar
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.hidden, for: .navigationBar)
                .toolbar(removing: .sidebarToggle)
        } else {
            sidebar.navigationSplitViewColumnWidth(min: 300, ideal: 332, max: 360)
        }
    }
    #endif

    private var detailStack: some View {
        NavigationStack(path: pathBinding) {
            // A sidebar selection is the stack's root, not a pushed page.
            // iPadOS can rebuild the stack when the scene returns to the
            // foreground; its root must still represent the selected section.
            Group {
                if compactLibraryVisible && compactWindowLayout {
                    LibraryView(showLogin: $showLogin)
                } else {
                    SidebarDestinationView(item: selection, searchFocusRequested: $sidebarSearchFocusRequested, onPlaylistDeleted: { selection = .home })
                }
            }
                .desktopContentClearance()
                .legacyIPadContentClearance(geometry: mainColumnGeometry)
                #if os(iOS)
                .environment(\.sceneScrollPage, .init(section: selection, path: []))
                #endif
                .playerContentInset()
                .appDestinations()
        }
        .environment(\.mainColumnGeometry, mainColumnGeometry)
        .environment(\.popDestination, {
            guard !path.isEmpty else { return }
            path.removeLast()
        })
        #if os(iOS)
        .ignoresSafeArea(.keyboard, edges: iPadChrome == .legacy ? .bottom : [])
        .environment(\.sceneScrollPage, .init(section: selection, path: []))
        #endif
        .onChange(of: path) { destinations in
            // NavigationLink and the outer iPad player also enter through this path.
            // Only explicit sidebar routes replace the root. Links inside pages
            // remain pushed destinations with their own back navigation.
            if !compactWindowLayout, let item = destinations.last?.sidebarRoot {
                selectSidebarItem(item)
            }
        }
        #if os(iOS)
        .onChange(of: path) { destinations in
            if !destinations.isEmpty { sidebarSearchFocusRequested = false }
            dismissLegacyIPadKeyboard()
            // A popped screen starts at the top on its next visit. Keep the
            // positions of screens still in the stack for back navigation.
            scrollPositions.offsets = scrollPositions.offsets.filter { key, _ in
                key.page.section != selection || key.page.path.isEmpty
                    || key.page.path.allSatisfy { destinations.contains($0) }
            }
        }
        #endif
        .onChange(of: selection) { next in
            if next != .search { sidebarSearchFocusRequested = false }
            // Only an explicit section change clears the detail history.
            #if os(iOS)
            dismissLegacyIPadKeyboard()
            #endif
            path = []
        }
    }

    #if os(iOS)
    private func dismissLegacyIPadKeyboard() {
        guard iPadChrome == .legacy else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
    }
    #endif

    private func openDestination(_ destination: Destination) {
        #if os(macOS)
        guard player.showNowPlaying else {
            navigate(to: destination)
            return
        }

        destinationAfterPlayerDismissal = destination
        player.showNowPlaying = false
        #else
        player.showNowPlaying = false
        navigate(to: destination)
        #endif
    }

    #if os(macOS)
    private var needsCurrentArtwork: Bool {
        settings.showMainWindowAmbientBackground || player.hasCurrentTrack
    }

    #endif
}

#if os(macOS)
// MARK: - Cursor override

/// Claims the arrow cursor over the whole now-playing page. AppKit cursor
/// rects ignore hit-testing, so without this the split-view divider's resize
/// cursor leaks through the full-window overlay wherever the divider sits (#6).
struct ArrowCursorOverride: NSViewRepresentable {
    func makeNSView(context: Context) -> CursorOverrideView { CursorOverrideView() }

    func updateNSView(_ nsView: CursorOverrideView, context: Context) {}

    final class CursorOverrideView: NSView {
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .arrow)
        }
    }
}

#endif

// MARK: - Toast

struct ToastView: View {
    let toast: Toast

    var body: some View {
        Text(toast.message)
            .font(.system(size: 12.5, weight: .medium))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .compatGlass(in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
    }
}

/// Shows the current toast at the top of a surface. The now-playing page is
/// presented above the window root (a full-screen cover on iOS, an AppKit
/// surface on macOS), so it hosts its own copy while the root hides theirs.
struct ToastOverlay: ViewModifier {
    @ObservedObject private var center = ToastCenter.shared
    var enabled = true
    var topPadding: CGFloat = 8

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            ZStack {
                if enabled, let toast = center.current {
                    ToastView(toast: toast)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .padding(.top, topPadding)
                        .frame(maxWidth: 460)
                        .padding(.horizontal, 16)
                }
            }
            .allowsHitTesting(false)
            .animation(.spring(duration: 0.3), value: center.current)
        }
    }
}

/// The same page content can be the initial root or a native navigation destination.
struct SidebarDestinationView: View {
    let item: SidebarItem
    var searchFocusRequested: Binding<Bool> = .constant(false)
    var onPlaylistDeleted: (() -> Void)? = nil
    @EnvironmentObject private var account: AccountStore
    @Environment(\.openLogin) private var openLogin

    @ViewBuilder
    var body: some View {
        switch item {
        case .downloaded:
            DownloadedMusicView()
        case .home:
            HomeView()
        case .fm:
            FMView()
        case .account:
            AccountDetailsView()
        case .settings:
            SettingsView()
                .navigationTitle("设置")
        case .search:
            // 探索 (search plus the 精选 shelves) lives in the detail column on both Mac and iPad.
            SearchView(query: "", focusRequested: searchFocusRequested).id(account.sessionRevision)
        #if os(iOS)
        case .transfer:
            WatchTransferTabView()
        #endif
        case .likedSongs:
            if account.likedSongsPlaylist != nil || !AggregateMode.shared.providers.isEmpty {
                LikedSongsView()
            } else {
                loginPrompt
            }
        case .daily:
            DailySongsView()
        case .recents:
            RecentsView()
        case .collections:
            CollectionsView()
        case .cloud:
            CloudView()
        case .playlist(let id):
            PlaylistDetailView(playlistID: id, onDeleted: onPlaylistDeleted)
                .id(id)
        }
    }

    private var loginPrompt: some View {
        VStack(spacing: 16) {
            Image(systemName: "heart.circle")
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)
            Text("登录后查看你喜欢的音乐")
                .font(.headline)
            Button("登录") { openLogin() }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}
