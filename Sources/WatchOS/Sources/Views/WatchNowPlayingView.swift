import GoCoMusicKit
import SwiftUI
import WatchKit

struct WatchNowPlayingView: View {
    @EnvironmentObject private var router: WatchNavigationRouter
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showMoreSheet = false
    @Namespace private var artworkZoomNamespace

    private var showsControls: Bool {
        router.nowPlayingSubPage == .controls
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $router.nowPlayingSubPage) {
                WatchNowPlayingControlsPage(
                    showMoreSheet: $showMoreSheet,
                    artworkZoomNamespace: artworkZoomNamespace
                )
                    .tag(WatchNowPlayingSubPage.controls)

                WatchLyricsPageView()
                    .tag(WatchNowPlayingSubPage.lyrics)

                WatchQueueOutputView()
                    .tag(WatchNowPlayingSubPage.queueOutput)
            }
            .tabViewStyle(.verticalPage)
            .navigationDestination(for: WatchArtworkZoomDestination.self) { _ in
                WatchArtworkZoomView(namespace: artworkZoomNamespace)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if showsControls {
                            router.dismissNowPlaying()
                        } else {
                            if reduceMotion {
                                router.nowPlayingSubPage = .controls
                            } else {
                                withAnimation(.easeInOut(duration: 0.22)) {
                                    router.nowPlayingSubPage = .controls
                                }
                            }
                        }
                    } label: {
                        Image(systemName: showsControls ? "xmark" : "chevron.backward")
                            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                            .symbolEffectsRemoved(reduceMotion)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsControls)
                    }
                    .accessibilityLabel(showsControls ? "关闭正在播放" : "返回播放控制")
                }

                if showsControls {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showMoreSheet = true
                        } label: {
                            // Apple Music shows the current audio route here and
                            // opens the track's actions from the same button.
                            Image(systemName: routeSymbol)
                                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                                .symbolEffectsRemoved(reduceMotion)
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: routeSymbol)
                        }
                        .accessibilityLabel("音频输出与更多选项")
                        .accessibilityValue(routeName)
                    }
                }
            }
        }
    }

    private var routeSymbol: String {
        if coordinator.route == .remoteIPhone { return "iphone" }
        return WatchAudioOutputRouteMonitor.currentSymbol
    }

    private var routeName: String {
        if coordinator.route == .remoteIPhone { return "iPhone" }
        return WatchAudioOutputRouteMonitor.currentName
    }
}

private struct WatchNowPlayingControlsPage: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var router: WatchNavigationRouter
    @ObservedObject private var downloader = WatchOfflineDownloadCoordinator.shared
    @StateObject private var audioRouteMonitor = WatchAudioOutputRouteMonitor()
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var skipHapticTrigger = 0
    @State private var selectionHapticTrigger = 0
    @State private var sheetHapticTrigger = 0
    @State private var isLoadingQuickStart = false
    @Binding var showMoreSheet: Bool
    let artworkZoomNamespace: Namespace.ID

    private var shouldFocusVolumeCrown: Bool {
        router.isShowingNowPlaying && router.nowPlayingSubPage == .controls
            && !showMoreSheet && !isLuminanceReduced
    }

    private var volumeOrigin: WKInterfaceVolumeControl.Origin {
        coordinator.route == .remoteIPhone ? .companion : .local
    }

    private var iPhoneBanner: WatchRemoteTrackSummary? {
        guard coordinator.isIPhoneActivelyPlaying, coordinator.route == .local, !isLuminanceReduced else {
            return nil
        }
        return coordinator.iPhoneRemoteTrackSummary
    }

    var body: some View {
        Group {
            if let track = coordinator.currentTrack {
                GeometryReader { geometry in
                    // The artwork is what gives way: it is sized from the height
                    // left after the fixed rows, so the progress bar and the
                    // transport controls can never be pushed off the bottom.
                    let artworkSize = max(72, min(geometry.size.width * 0.62,
                                                  geometry.size.height - PlayerMetrics.chrome))
                    VStack(spacing: 0) {
                        if isLuminanceReduced {
                            Spacer(minLength: 0)
                            trackDetails(track)
                                .frame(height: PlayerMetrics.detailsHeight)
                                .padding(.bottom, PlayerMetrics.detailsSpacing)
                            playbackProgress
                                .padding(.bottom, PlayerMetrics.progressSpacing)
                            Spacer(minLength: 0)
                        } else {
                            Spacer(minLength: 0)
                            NavigationLink(value: WatchArtworkZoomDestination()) {
                                WatchArtworkView(
                                    urlString: track.album.picUrl,
                                    cgImage: coordinator.artworkImage,
                                    size: artworkSize,
                                    cornerRadiusRatio: 0.12
                                )
                                .contentShape(.rect(cornerRadius: artworkSize * 0.12))
                                .scaleEffect(!isLuminanceReduced && !reduceMotion && !coordinator.isPlaying ? 0.92 : 1)
                                .animation(
                                    reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.78),
                                    value: coordinator.isPlaying
                                )
                                .modifier(WatchArtworkZoomSourceModifier(
                                    namespace: artworkZoomNamespace,
                                    isEnabled: !reduceMotion
                                ))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("专辑封面")
                            .accessibilityHint("放大封面")
                            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                            .padding(.bottom, PlayerMetrics.artworkSpacing)

                            trackDetails(track)
                                .frame(height: PlayerMetrics.detailsHeight)
                                .padding(.bottom, PlayerMetrics.detailsSpacing)

                            playbackProgress
                                .padding(.bottom, PlayerMetrics.progressSpacing)

                            transportRow
                                .frame(height: PlayerMetrics.transportHeight)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, PlayerMetrics.bottomInset)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottom)
                }
                .overlay(alignment: .topTrailing) { volumeControl }
                .background {
                    WatchArtworkBackdrop(
                        urlString: track.album.picUrl,
                        cgImage: coordinator.artworkImage,
                        bleed: 40
                    )
                    .animation((reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.3), value: track.album.picUrl)
                    .animation((reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.3), value: coordinator.artworkImage != nil)
                }
                // The backdrop must reach the very bottom of the screen, so the
                // page itself extends past the safe area instead of ending at it.
                .ignoresSafeArea(edges: .bottom)
            } else {
                emptyPlayerContent
            }
        }
        // The backdrop is artwork, dimmed: the page always reads as dark,
        // whatever appearance the watch is set to.
        .environment(\.colorScheme, .dark)
        .animation((reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.25), value: coordinator.currentTrack?.id)
        .watchFeedback(.impact(weight: .medium), trigger: skipHapticTrigger)
        .watchFeedback(.selection, trigger: selectionHapticTrigger)
        .sheet(isPresented: $showMoreSheet, onDismiss: handleMoreSheetDismiss) {
            moreOptionsSheet(track: coordinator.currentTrack)
                .watchFeedback(.selection, trigger: sheetHapticTrigger)
        }
        .sheet(isPresented: $showTrackActions, onDismiss: presentPendingBilibiliVideoIfNeeded) {
            trackActionsSheet(track: coordinator.currentTrack)
        }
        .sheet(item: $bilibiliVideo) { presentation in
            NavigationStack {
                WatchBilibiliVideoView(reference: presentation.reference, title: presentation.title)
            }
        }
    }

    /// Heights the controls page always needs below the artwork. The system
    /// progress bar is budgeted at its full intrinsic height so a taller bar
    /// on a future watchOS still leaves the transport row inside the screen.
    private enum PlayerMetrics {
        static let artworkSpacing: CGFloat = 10
        static let detailsHeight: CGFloat = 40
        static let detailsSpacing: CGFloat = 8
        static let progressHeight: CGFloat = 30
        static let progressSpacing: CGFloat = 8
        static let transportHeight: CGFloat = 52
        static let bottomInset: CGFloat = 4
        static var chrome: CGFloat {
            artworkSpacing + detailsHeight + detailsSpacing
                + progressHeight + progressSpacing + transportHeight + bottomInset
        }
    }

    private var volumeControl: some View {
        WatchSystemVolumeControl(origin: volumeOrigin, isFocused: shouldFocusVolumeCrown)
            .id(volumeOrigin)
            .frame(width: 20, height: 20)
            // The system presents volume feedback while the Crown has focus.
            .opacity(0.001)
            .accessibilityHidden(true)
    }

    private func trackDetails(_ track: Track) -> some View {
        Button {
            showTrackActions = true
        } label: {
            VStack(spacing: 2) {
                Text(track.name)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                    .contentTransition(.interpolate)
                Text(coordinator.errorMessage ?? coordinator.handoffMessage ?? track.artistNames)
                    .font(.caption)
                    .foregroundStyle(.primary.opacity(0.72))
                    .contentTransition(.opacity)
            }
            .lineLimit(1)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLuminanceReduced)
        .accessibilityHint("轻点打开歌曲操作")
        .animation((reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.22), value: track.name)
        .animation((reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.2), value: coordinator.errorMessage ?? coordinator.handoffMessage)
    }

    @ViewBuilder
    private var playbackProgress: some View {
        Group {
            if coordinator.duration.isFinite, coordinator.duration > 0 {
                let elapsed = coordinator.elapsed.isFinite ? coordinator.elapsed : 0
                ProgressView(value: min(max(0, elapsed), coordinator.duration), total: coordinator.duration)
                    .progressViewStyle(.linear)
                    .tint(.white)
                    .transition(.opacity)
                    .accessibilityLabel("播放进度")
                    .accessibilityValue("\(WatchFormatters.timestamp(elapsed)) / \(WatchFormatters.timestamp(coordinator.duration))")
            }
        }
        .animation((reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.2), value: coordinator.duration.isFinite && coordinator.duration > 0)
    }

    @ViewBuilder
    private var transportRow: some View {
        #if compiler(>=6.2)
        if #available(watchOS 26.0, *) {
            GlassEffectContainer {
                transportButtons
            }
        } else {
            transportButtons
        }
        #else
        transportButtons
        #endif
    }

    private var transportButtons: some View {
        HStack(spacing: 0) {
            skipButton("上一首", symbol: "backward.end.fill", isEnabled: coordinator.canGoBack) {
                coordinator.previous()
            }

            Spacer(minLength: 0)

            Button {
                selectionHapticTrigger += 1
                coordinator.togglePlayback()
            } label: {
                ZStack {
                    if coordinator.isBuffering {
                        ProgressView()
                            .tint(.white)
                            .accessibilityHidden(true)
                            .transition(.opacity)
                    } else {
                        Image(systemName: coordinator.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                            .symbolEffectsRemoved(reduceMotion)
                            .transition(.opacity)
                    }
                }
                .frame(width: PlayerMetrics.transportHeight, height: PlayerMetrics.transportHeight)
                .watchLiquidGlassCircle(interactive: true)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.isPlaying)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.isBuffering)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(coordinator.isPlaying ? "暂停" : "播放")
            .accessibilityValue(coordinator.isBuffering ? "正在缓冲" : "")

            Spacer(minLength: 0)

            skipButton("下一首", symbol: "forward.end.fill", isEnabled: coordinator.canAdvance) {
                coordinator.next()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func skipButton(
        _ title: LocalizedStringKey,
        symbol: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            skipHapticTrigger += 1
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white.opacity(isEnabled ? 1 : 0.35))
                .frame(width: 40, height: 40)
                .watchLiquidGlassCircle(interactive: isEnabled, fallbackOpacity: isEnabled ? 0.22 : 0.10)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isEnabled)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(title)
    }

    // MARK: - More Options

    @State private var showTrackActions = false
    @State private var pendingShowTrackActions = false
    @State private var bilibiliVideo: WatchBilibiliVideoPresentation?
    @State private var pendingBilibiliVideo: WatchBilibiliVideoPresentation?
    @State private var actionError: String?

    private func handleMoreSheetDismiss() {
        if pendingShowTrackActions {
            pendingShowTrackActions = false
            showTrackActions = true
            return
        }
        presentPendingBilibiliVideoIfNeeded()
    }

    private func presentPendingBilibiliVideoIfNeeded() {
        guard let pending = pendingBilibiliVideo else { return }
        pendingBilibiliVideo = nil
        bilibiliVideo = pending
    }

    /// The `…` sheet, in Apple Music's order: the audio route, the queue, then
    /// what can be done to the song itself. GoCo-specific entries (lyrics,
    /// repeat, handoff, offline) sit in their own sections so the top of the
    /// sheet reads exactly like the system one.
    private func moreOptionsSheet(track: Track?) -> some View {
        List {
            Section {
                // 隔空播放 <设备名>
                Button {
                    showMoreSheet = false
                    if coordinator.route == .remoteIPhone {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                            router.nowPlayingSubPage = .queueOutput
                        }
                    } else {
                        Task {
                            await audioRouteMonitor.presentSystemRoutePicker {
                                coordinator.reconcileAudioSessionAfterRoutePicker()
                            }
                        }
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("隔空播放")
                                .font(.caption2)
                                .foregroundStyle(WatchTheme.secondaryText)
                            Text(routeDisplayName)
                                .font(.headline)
                                .foregroundStyle(WatchTheme.primaryText)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Image(systemName: routeDisplaySymbol)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(WatchTheme.primaryText)
                            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                            .symbolEffectsRemoved(reduceMotion)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: routeDisplaySymbol)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("隔空播放，\(routeDisplayName)")
                .accessibilityHint("选择音频输出设备")

                // 待播清单
                Button {
                    showMoreSheet = false
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                        router.nowPlayingSubPage = .queueOutput
                    }
                } label: {
                    HStack {
                        Text("待播清单")
                            .font(.headline)
                        Spacer(minLength: 6)
                        Image(systemName: "list.bullet")
                            .font(.system(size: 17, weight: .semibold))
                    }
                }
                .accessibilityLabel("待播清单")

                if track != nil {
                    Button {
                        pendingShowTrackActions = true
                        showMoreSheet = false
                    } label: {
                        HStack {
                            Text("歌曲操作")
                                .font(.headline)
                            Spacer(minLength: 6)
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 17, weight: .semibold))
                        }
                    }
                    .accessibilityHint("下载、移除或安排下一首播放")
                }
            }

            Section {
                // 随机播放
                Button {
                    sheetHapticTrigger += 1
                    coordinator.toggleShuffle()
                } label: {
                    HStack {
                        Text("随机播放")
                            .font(.headline)
                        Spacer(minLength: 6)
                        Image(systemName: "shuffle")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(coordinator.isShuffleEnabled ? WatchTheme.accent : WatchTheme.primaryText)
                            .symbolEffect(.bounce, options: .nonRepeating, value: coordinator.isShuffleEnabled)
                            .symbolEffectsRemoved(reduceMotion)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.isShuffleEnabled)
                    }
                }
                .accessibilityLabel("随机播放")
                .accessibilityValue(coordinator.isShuffleEnabled ? "已开启" : "已关闭")
                .accessibilityAddTraits(coordinator.isShuffleEnabled ? [.isSelected] : [])

                // 喜爱
                if let track, !track.isGoCoLocal {
                    Button {
                        selectionHapticTrigger += 1
                        coordinator.toggleFavorite()
                        showMoreSheet = false
                    } label: {
                        HStack {
                            Text("喜爱")
                                .font(.headline)
                            Spacer(minLength: 6)
                            Image(systemName: coordinator.isFavorite ? "star.fill" : "star")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(coordinator.isFavorite ? WatchTheme.accent : WatchTheme.primaryText)
                            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                            .symbolEffect(.bounce, options: .nonRepeating, value: coordinator.isFavorite)
                            .symbolEffectsRemoved(reduceMotion)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.isFavorite)
                        }
                    }
                    .accessibilityLabel(coordinator.isFavorite ? "取消喜爱" : "喜爱")
                }

                // 减少推荐 — only a NetEase recommendation can be dismissed.
                if let track, track.provider == .netease {
                    Button {
                        showMoreSheet = false
                        Task { await dismissRecommendation(track) }
                    } label: {
                        HStack {
                            Text("减少推荐")
                                .font(.headline)
                            Spacer(minLength: 6)
                            Image(systemName: "hand.thumbsdown")
                                .font(.system(size: 17, weight: .semibold))
                        }
                    }
                    .accessibilityHint("让网易云音乐少推荐这类歌曲")
                }
            }

            if let track {
                Section {
                    if let artist = track.artists.first {
                        Button {
                            showMoreSheet = false
                            router.openArtist(id: artist.id, name: artist.name)
                        } label: {
                            HStack {
                                Text("前往艺人")
                                    .font(.headline)
                                Spacer(minLength: 6)
                                Image(systemName: "mic.fill")
                                    .font(.system(size: 17, weight: .semibold))
                            }
                        }
                        .accessibilityLabel("前往艺人，\(artist.name)")
                    }

                    if track.album.id != 0, !track.album.name.isEmpty {
                        Button {
                            showMoreSheet = false
                            router.openAlbum(id: track.album.id, name: track.album.name)
                        } label: {
                            HStack {
                                Text("前往专辑")
                                    .font(.headline)
                                Spacer(minLength: 6)
                                Image(systemName: "square.stack")
                                    .font(.system(size: 17, weight: .semibold))
                            }
                        }
                        .accessibilityLabel("前往专辑，\(track.album.name)")
                    }
                }
            }

            Section {
                Button {
                    showMoreSheet = false
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                        router.nowPlayingSubPage = .lyrics
                    }
                } label: {
                    HStack {
                        Text("实时歌词")
                            .font(.headline)
                        Spacer(minLength: 6)
                        Image(systemName: "quote.bubble")
                            .font(.system(size: 17, weight: .semibold))
                    }
                }

                if let reference = track?.platformSong?.bilibili {
                    Button {
                        coordinator.pause()
                        pendingBilibiliVideo = WatchBilibiliVideoPresentation(
                            reference: reference,
                            title: track?.name ?? ""
                        )
                        showMoreSheet = false
                    } label: {
                        HStack {
                            Text("播放视频")
                                .font(.headline)
                            Spacer(minLength: 6)
                            Image(systemName: "play.rectangle")
                                .font(.system(size: 17, weight: .semibold))
                        }
                    }
                    .accessibilityHint("在手表上播放这个视频")
                }

                Button {
                    sheetHapticTrigger += 1
                    coordinator.cycleRepeatMode()
                } label: {
                    HStack {
                        Text("循环播放")
                            .font(.headline)
                        Spacer(minLength: 6)
                        Image(systemName: coordinator.repeatMode == .one ? "repeat.1" : "repeat")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(coordinator.repeatMode == .off ? WatchTheme.primaryText : WatchTheme.accent)
                            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                            .symbolEffectsRemoved(reduceMotion)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.repeatMode)
                    }
                }
                .accessibilityLabel("循环播放，\(repeatModeText)")

                if coordinator.duration > 0 {
                    HStack {
                        Text("播放进度")
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                        Spacer(minLength: 6)
                        Text("\(WatchFormatters.timestamp(coordinator.elapsed)) / \(WatchFormatters.timestamp(coordinator.duration))")
                            .font(.caption2)
                            .foregroundStyle(WatchTheme.secondaryText)
                            .monospacedDigit()
                            .contentTransition((reduceMotion || isLuminanceReduced) ? .opacity : .numericText())
                            .animation((reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.15), value: Int(coordinator.elapsed))
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            Section {
                if coordinator.route == .local {
                    Button {
                        if !coordinator.isHandingOff, coordinator.currentTrack != nil {
                            selectionHapticTrigger += 1
                        }
                        showMoreSheet = false
                        Task { await coordinator.handoffToIPhone() }
                    } label: {
                        Label("接续至 iPhone", systemImage: "iphone.and.arrow.forward")
                    }
                    .transition(.opacity)
                } else {
                    Button {
                        if !coordinator.isHandingOff { selectionHapticTrigger += 1 }
                        showMoreSheet = false
                        Task { await coordinator.handoffToWatch() }
                    } label: {
                        Label("接续至 Apple Watch", systemImage: "applewatch.and.arrow.forward")
                    }
                    .transition(.opacity)
                }
            }

            if let iPhoneBanner {
                Section("iPhone 正在播放") {
                    Text(iPhoneBanner.title).lineLimit(1)
                    Button("控制 iPhone", systemImage: "iphone") {
                        selectionHapticTrigger += 1
                        showMoreSheet = false
                        coordinator.switchRoute(to: .remoteIPhone)
                    }
                }
                .transition(.opacity)
            }

            if let actionError {
                Text(actionError)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: actionError)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: coordinator.route)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: iPhoneBanner != nil)
        .navigationTitle("选项")
        .listStyle(.plain)
    }

    /// Apple Music's track sheet: header, then what the watch can do to this
    /// song's storage. Playlists are edited on the iPhone, where the full
    /// library lives.
    private func trackActionsSheet(track: Track?) -> some View {
        List {
            if let track {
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
                    if offlineManager.isOffline(track) {
                        Button(role: .destructive) {
                            Task { await offlineManager.removeTrack(trackID: track.id) }
                        } label: {
                            HStack {
                                Text("从资料库删除")
                                    .font(.headline)
                                Spacer(minLength: 6)
                                Image(systemName: "trash")
                                    .font(.system(size: 17, weight: .semibold))
                            }
                        }
                        .accessibilityHint("从已下载中移除这首歌")

                        Button {
                            Task { await offlineManager.removeTrack(trackID: track.id) }
                        } label: {
                            HStack {
                                Text("移除下载项")
                                    .font(.headline)
                                Spacer(minLength: 6)
                                Image(systemName: "xmark.circle")
                                    .font(.system(size: 17, weight: .semibold))
                            }
                        }
                    } else if !track.isGoCoLocal {
                        Button {
                            Task { await downloader.downloadTrack(track) }
                        } label: {
                            HStack {
                                Text("下载至 Apple Watch")
                                    .font(.headline)
                                Spacer(minLength: 6)
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 17, weight: .semibold))
                            }
                        }
                    }

                    Button {
                        selectionHapticTrigger += 1
                        coordinator.playNext(track)
                        showTrackActions = false
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                            router.nowPlayingSubPage = .queueOutput
                        }
                    } label: {
                        HStack {
                            Text("下一首播放")
                                .font(.headline)
                            Spacer(minLength: 6)
                            Image(systemName: "text.line.first.and.arrowtriangle.forward")
                                .font(.system(size: 17, weight: .semibold))
                        }
                    }
                    .accessibilityHint("把这首歌加入待播清单的下一首")

                    if let reference = track.platformSong?.bilibili {
                        Button {
                            coordinator.pause()
                            pendingBilibiliVideo = WatchBilibiliVideoPresentation(
                                reference: reference,
                                title: track.name
                            )
                            showTrackActions = false
                        } label: {
                            HStack {
                                Text("播放视频")
                                    .font(.headline)
                                Spacer(minLength: 6)
                                Image(systemName: "play.rectangle")
                                    .font(.system(size: 17, weight: .semibold))
                            }
                        }
                        .accessibilityHint("在手表上播放这个视频")
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: track.map { offlineManager.isOffline($0) })
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: track?.id)
        .navigationTitle("")
        .listStyle(.plain)
    }

    private var routeDisplayName: String {
        coordinator.route == .remoteIPhone ? "iPhone" : audioRouteMonitor.currentOutputName
    }

    private var routeDisplaySymbol: String {
        coordinator.route == .remoteIPhone ? "iphone" : audioRouteMonitor.currentOutputSymbol
    }

    /// Replaces the song with NetEase's own next recommendation, so the queue
    /// keeps its length and the platform stops suggesting this one.
    private func dismissRecommendation(_ track: Track) async {
        do {
            let replacement = try await NeteaseAPI.dislikeRecommendedSong(id: track.id)
            PlatformMusicAPI.shared.restore(replacement)
            var queue = coordinator.queue
            guard let index = coordinator.currentIndex, queue.indices.contains(index) else { return }
            queue[index] = replacement
            coordinator.play(queue, startingAt: index, source: .daily)
            actionError = nil
        } catch {
            actionError = "无法减少推荐：\(error.localizedDescription)"
        }
    }

    private var repeatModeText: String {
        switch coordinator.repeatMode {
        case .off: return "关闭"
        case .all: return "列表"
        case .one: return "单曲"
        }
    }

    // MARK: - Empty Now Playing State

    private var emptyPlayerContent: some View {
        ScrollView {
            VStack(spacing: 8) {
                if let iPhoneBanner {
                    Label("iPhone 正在播放", systemImage: "iphone")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(iPhoneBanner.title)
                        .font(.headline)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Button("控制", systemImage: "iphone") {
                        selectionHapticTrigger += 1
                        coordinator.switchRoute(to: .remoteIPhone)
                    }
                    Button("接续", systemImage: "applewatch.and.arrow.forward") {
                        if !coordinator.isHandingOff { selectionHapticTrigger += 1 }
                        Task { await coordinator.handoffToWatch() }
                    }
                } else {
                    Text("未在播放")
                        .font(.headline)
                    Button("私人漫游", systemImage: "dot.radiowaves.left.and.right") {
                        startQuickPlayback { await coordinator.playPersonalFM() }
                    }
                    .disabled(isLoadingQuickStart)
                    Button(
                        offlineManager.items.isEmpty ? "每日推荐" : "已下载",
                        systemImage: offlineManager.items.isEmpty ? "sparkles" : "arrow.down.circle"
                    ) {
                        if offlineManager.items.isEmpty {
                            startQuickPlayback { await coordinator.playDailyRecommendations() }
                        } else {
                            selectionHapticTrigger += 1
                            coordinator.playOfflineLibrary()
                        }
                    }
                    .disabled(isLoadingQuickStart)
                }

                if let message = coordinator.handoffMessage ?? coordinator.errorMessage {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .transition(.opacity)
                }
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topTrailing) {
                if isLoadingQuickStart {
                    ProgressView()
                        .padding(8)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.handoffMessage ?? coordinator.errorMessage)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isLoadingQuickStart)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: iPhoneBanner?.title)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: offlineManager.items.isEmpty)
        }
    }

    private func startQuickPlayback(_ action: @escaping () async -> Void) {
        selectionHapticTrigger += 1
        isLoadingQuickStart = true
        Task {
            defer { isLoadingQuickStart = false }
            await action()
        }
    }
}

private extension View {
    @ViewBuilder
    func watchLiquidGlassCircle(interactive: Bool = true, fallbackOpacity: Double = 0.22) -> some View {
        #if compiler(>=6.2)
        if #available(watchOS 26.0, *) {
            self
                .contentShape(Circle())
                .glassEffect(interactive ? .regular.interactive() : .regular, in: Circle())
        } else {
            self
                .background(.white.opacity(fallbackOpacity), in: Circle())
                .contentShape(Circle())
        }
        #else
        self
            .background(.white.opacity(fallbackOpacity), in: Circle())
            .contentShape(Circle())
        #endif
    }
}

private struct WatchArtworkZoomDestination: Hashable {}

private struct WatchArtworkZoomSourceModifier: ViewModifier {
    let namespace: Namespace.ID
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if #available(watchOS 11.0, *), isEnabled {
            content
                .matchedTransitionSource(id: "watchArtwork", in: namespace)
        } else {
            content
        }
    }
}

private struct WatchArtworkZoomView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let namespace: Namespace.ID

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            ZStack {
                if isLuminanceReduced {
                    Color.black
                    VStack(spacing: 4) {
                        Text(coordinator.currentTrack?.name ?? "")
                            .font(.headline)
                            .lineLimit(2)
                        Text(coordinator.currentTrack?.artistNames ?? "")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                } else if let cgImage = coordinator.artworkImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .modifier(WatchArtworkZoomDestinationModifier(
                            namespace: namespace,
                            isEnabled: !reduceMotion
                        ))
                } else {
                    AsyncImage(
                        url: artworkURL,
                        transaction: Transaction(animation: (reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.22))
                    ) { phase in
                        if let image = phase.image {
                            image
                                .resizable()
                                .scaledToFill()
                                .transition(.opacity)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                    .modifier(WatchArtworkZoomDestinationModifier(
                        namespace: namespace,
                        isEnabled: !reduceMotion
                    ))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .onTapGesture {
                dismiss()
            }
        }
        .ignoresSafeArea()
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("专辑封面大图")
        .accessibilityHint("关闭")
        .accessibilityAddTraits(.isButton)
    }

    private var artworkURL: URL? {
        guard let urlString = coordinator.currentTrack?.album.picUrl, !urlString.isEmpty else {
            return nil
        }
        return URL(string: urlString)
    }
}

private struct WatchArtworkZoomDestinationModifier: ViewModifier {
    let namespace: Namespace.ID
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if #available(watchOS 11.0, *), isEnabled {
            content
                .navigationTransition(.zoom(sourceID: "watchArtwork", in: namespace))
        } else {
            content
        }
    }
}
