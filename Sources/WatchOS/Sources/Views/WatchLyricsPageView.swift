import Combine
import GoCoMusicKit
import SwiftUI

struct WatchLyricsPageView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator

    var body: some View {
        WatchLyricsContent(
            coordinator: coordinator,
            track: coordinator.currentTrack,
            artworkImage: coordinator.artworkImage
        )
        .equatable()
    }
}

private struct WatchLyricsContent: View, Equatable {
    let coordinator: WatchPlaybackCoordinator
    let track: Track?
    let artworkImage: CGImage?

    @EnvironmentObject private var lyrics: WatchLyricsController
    @EnvironmentObject private var router: WatchNavigationRouter
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @FocusState private var hasCrownFocus: Bool
    @State private var manualLineIndex: Int?
    @State private var lockResetTask: Task<Void, Never>?
    @State private var showOptionsSheet = false
    @State private var seekHapticTrigger = 0

    private struct ScrollTarget: Equatable {
        let trackID: Int?
        let lineID: TimedLyricLine.ID
        let index: Int
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.coordinator === rhs.coordinator
            && lhs.track == rhs.track
            && lhs.artworkImage === rhs.artworkImage
    }

    private var isLyricsPageVisible: Bool {
        router.isShowingNowPlaying && router.nowPlayingSubPage == .lyrics
    }

    private var canBrowseWithCrown: Bool {
        isLyricsPageVisible && !isLuminanceReduced && !showOptionsSheet && lyrics.lines.count > 1
    }

    private var scrollTarget: ScrollTarget? {
        guard isLyricsPageVisible, track?.id == lyrics.trackID else { return nil }
        let index = manualLineIndex ?? lyrics.highlightedIndex ?? 0
        guard lyrics.lines.indices.contains(index) else { return nil }
        return ScrollTarget(trackID: track?.id, lineID: lyrics.lines[index].id, index: index)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isLuminanceReduced {
                lyricsHeaderBar
            }

            lyricsBody
        }
        .background {
            WatchArtworkBackdrop(
                cgImage: artworkImage,
                bleed: 40
            )
        }
        .ignoresSafeArea(edges: .bottom)
        // The backdrop is artwork, dimmed: the page always reads as dark,
        // whatever appearance the watch is set to.
        .environment(\.colorScheme, .dark)
        .watchFeedback(.selection, trigger: seekHapticTrigger)
        .sheet(isPresented: $showOptionsSheet) {
            lyricsOptionsSheet
        }
        .onChange(of: isLyricsPageVisible) { _, visible in
            if !visible { resumeFollowing() }
        }
        .onChange(of: track?.id) { _, _ in
            resumeFollowing()
        }
        .onDisappear {
            resumeFollowing()
        }
    }

    // MARK: - Top Header & Translation / Romaji Menu

    /// The lyrics page keeps only the song's title and artist above the lines:
    /// the lyrics themselves need the height. The translation / romaji switch
    /// sits at the end of the row.
    private var lyricsHeaderBar: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(track?.name ?? "歌词")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let artistNames = track?.artistNames, !artistNames.isEmpty {
                    Text(artistNames)
                        .font(.system(size: 11))
                        .foregroundStyle(.primary.opacity(0.72))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 2)

            if manualLineIndex != nil {
                Button {
                    resumeFollowing()
                } label: {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.borderless)
                .buttonBorderShape(.circle)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.75)))
                .accessibilityLabel("回到当前歌词")
            }

            Button {
                showOptionsSheet = true
            } label: {
                Image(systemName: "captions.bubble")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.borderless)
            .buttonBorderShape(.circle)
            .accessibilityValue((lyrics.showTranslation || lyrics.showRomaji) ? "已显示翻译或罗马音" : "未显示")
            .accessibilityLabel("歌词显示选项")
            .accessibilityHint("切换翻译与罗马音显示")
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
        .padding(.bottom, 2)
        .animation((reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.2), value: manualLineIndex != nil)
        .animation((reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.2), value: track?.id)
    }

    // MARK: - Apple Music Live Lyrics Stream

    @ViewBuilder
    private var lyricsBody: some View {
        Group {
            if track == nil {
                emptyState(text: "播放歌曲后显示实时歌词")
            } else if lyrics.isLoading {
                VStack(spacing: 6) {
                    ProgressView()
                    Text("正在载入歌词…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
            } else if let errorMessage = lyrics.errorMessage {
                VStack(spacing: 8) {
                    Text(errorMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("重试") {
                        lyrics.load(
                            for: track,
                            catalog: coordinator.catalog,
                            playbackTime: coordinator.elapsed
                        )
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if lyrics.isInstrumental {
                emptyState(text: "纯音乐，请欣赏")
            } else if lyrics.lines.isEmpty {
                emptyState(text: "此歌曲无同步歌词")
            } else {
                karaokeScrollView
            }
        }
        .transition(.opacity)
        .animation((reduceMotion || isLuminanceReduced) ? nil : .easeInOut(duration: 0.22), value: lyricsStateKey)
    }

    private var lyricsStateKey: String {
        if track == nil { return "no-track" }
        if lyrics.isLoading { return "loading" }
        if lyrics.errorMessage != nil { return "error" }
        if lyrics.isInstrumental { return "instrumental" }
        if lyrics.lines.isEmpty { return "empty" }
        return "lyrics"
    }

    private var karaokeScrollView: some View {
        GeometryReader { geometry in
            // The first and last lines rest at the middle of the lyrics area,
            // so the current line always sits where the eye already is.
            lyricScroller(edgePadding: geometry.size.height * 0.36)
        }
    }

    private func lyricScroller(edgePadding: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(lyrics.lines) { line in
                        lyricRow(line)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, edgePadding)
            }
            .scrollIndicators(.hidden)
            // Keep vertical swipes available for changing the playback page.
            .scrollDisabled(true)
            .focusable(canBrowseWithCrown)
            .focused($hasCrownFocus)
            .digitalCrownRotation(
                detent: crownSelection,
                from: 0,
                through: max(1, lyrics.lines.count - 1),
                by: 1,
                sensitivity: .medium,
                onIdle: scheduleAutoFollow
            )
            .onChange(of: canBrowseWithCrown, initial: true) { _, canBrowse in
                hasCrownFocus = canBrowse
            }
            .onChange(of: scrollTarget, initial: true) { previous, target in
                guard let target else { return }
                let animation = scrollAnimation(from: previous, to: target)
                withAnimation(animation) {
                    proxy.scrollTo(target.lineID, anchor: .center)
                }
            }
        }
    }

    private func lyricRow(_ line: TimedLyricLine) -> some View {
        let isActive = lyrics.activeLineIDs.contains(line.id) || lyrics.highlightedLineID == line.id
        return WatchKaraokeLyricLineRow(
            line: line,
            segments: isActive ? lyrics.wordSegments(for: line) : [],
            translation: lyrics.translationText(for: line),
            romaji: lyrics.romajiText(for: line),
            isActive: isActive,
            isPast: lyrics.isBeforeHighlightedLine(line),
            isAOD: isLuminanceReduced,
            shouldAnimateHighlight: isLyricsPageVisible && manualLineIndex == nil && !reduceMotion,
            coordinator: coordinator,
            controller: lyrics
        )
        .equatable()
        .id(line.id)
        .contentShape(Rectangle())
        .onTapGesture {
            seekHapticTrigger += 1
            coordinator.seek(to: line.time)
            resumeFollowing()
        }
    }

    // MARK: - Options Sheet (Translation / Romaji)

    private var lyricsOptionsSheet: some View {
        List {
            Section("歌词辅助显示") {
                Toggle(isOn: $lyrics.showTranslation) {
                    Label("显示翻译", systemImage: "character.book.closed")
                }
                .accessibilityHint(lyrics.hasTranslation ? "开启或关闭歌词翻译" : "当前歌曲无翻译")

                Toggle(isOn: $lyrics.showRomaji) {
                    Label("显示罗马音", systemImage: "textformat.abc")
                }
                .accessibilityHint(lyrics.hasRomaji ? "开启或关闭罗马音注音" : "当前歌曲无罗马音")
            }

            Section {
                HStack {
                    Text("同步模式")
                    Spacer()
                    Text(lyrics.hasWordTiming ? "逐字歌词" : "逐行同步")
                        .foregroundStyle(.secondary)
                }
                .font(.caption2)
                .accessibilityElement(children: .combine)
            }
        }
        .navigationTitle("歌词选项")
        .listStyle(.plain)
    }

    // MARK: - Helpers

    private var crownSelection: Binding<Int> {
        Binding {
            scrollTarget?.index ?? 0
        } set: { index in
            guard let target = scrollTarget,
                  canBrowseWithCrown,
                  index != target.index,
                  lyrics.lines.indices.contains(index) else { return }
            manualLineIndex = index
            scheduleAutoFollow()
        }
    }

    private func scrollAnimation(from previous: ScrollTarget?, to target: ScrollTarget) -> Animation? {
        guard !reduceMotion, !isLuminanceReduced,
              let previous, previous.trackID == target.trackID, previous != target,
              abs(target.index - previous.index) <= 3 else { return nil }
        // A spring preserves velocity when another detent or line retargets it.
        return .spring(response: manualLineIndex == nil ? 0.24 : 0.16, dampingFraction: 0.99)
    }

    private func emptyState(text: String) -> some View {
        VStack {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scheduleAutoFollow() {
        lockResetTask?.cancel()
        guard manualLineIndex != nil else { return }
        lockResetTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            manualLineIndex = nil
            lockResetTask = nil
        }
    }

    private func resumeFollowing() {
        lockResetTask?.cancel()
        lockResetTask = nil
        if reduceMotion || isLuminanceReduced {
            manualLineIndex = nil
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                manualLineIndex = nil
            }
        }
    }
}

// MARK: - Apple Music Word-by-Word Karaoke Line Row

private struct WatchKaraokeLyricLineRow: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    fileprivate static let lyricFont = Font.headline.weight(.semibold)

    let line: TimedLyricLine
    let segments: [WatchLyricWordSegment]
    let translation: String?
    let romaji: String?
    let isActive: Bool
    let isPast: Bool
    let isAOD: Bool
    let shouldAnimateHighlight: Bool
    let coordinator: WatchPlaybackCoordinator
    let controller: WatchLyricsController

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line
            && lhs.segments == rhs.segments
            && lhs.translation == rhs.translation
            && lhs.romaji == rhs.romaji
            && lhs.isActive == rhs.isActive
            && lhs.isPast == rhs.isPast
            && lhs.isAOD == rhs.isAOD
            && (!lhs.isActive || lhs.shouldAnimateHighlight == rhs.shouldAnimateHighlight)
            && lhs.coordinator === rhs.coordinator
            && lhs.controller === rhs.controller
    }

    private var accessibilityText: String {
        var parts = [line.text]
        if let translation { parts.append(translation) }
        if let romaji { parts.append(romaji) }
        return parts.joined(separator: "，")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            // The same text determines the row height before, during and after
            // playback. The highlight cannot rewrap the stack during scrolling.
            Text(line.text)
                .font(Self.lyricFont)
                .foregroundStyle(WatchTheme.primaryText.opacity(isActive ? 1 : (isPast ? 0.40 : 0.56)))
                .fixedSize(horizontal: false, vertical: true)
                .opacity(isActive && shouldAnimateHighlight && !isAOD ? 0 : 1)
                .overlay(alignment: .topLeading) {
                    if isActive && shouldAnimateHighlight && !isAOD {
                        WatchLyricHighlight(
                            line: line,
                            segments: segments,
                            coordinator: coordinator,
                            controller: controller
                        )
                        .transition(.opacity)
                    }
                }
                .animation((reduceMotion || isAOD) ? nil : .easeInOut(duration: 0.22), value: isActive)

            if let romaji {
                Text(romaji)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(WatchTheme.primaryText.opacity(isActive ? 0.74 : 0.42))
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
                    .animation((reduceMotion || isAOD) ? nil : .easeInOut(duration: 0.2), value: isActive)
            }

            if let translation {
                Text(translation)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.primaryText.opacity(isActive ? 0.74 : 0.42))
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
                    .animation((reduceMotion || isAOD) ? nil : .easeInOut(duration: 0.2), value: isActive)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation((reduceMotion || isAOD) ? nil : .easeInOut(duration: 0.24), value: isActive)
        .animation((reduceMotion || isAOD) ? nil : .easeInOut(duration: 0.24), value: isPast)
        .animation((reduceMotion || isAOD) ? nil : .easeInOut(duration: 0.2), value: romaji)
        .animation((reduceMotion || isAOD) ? nil : .easeInOut(duration: 0.2), value: translation)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityValue(isActive ? "当前唱句" : "")
        .accessibilityHint("跳转到这句歌词")
    }
}

private struct WatchLyricHighlight: View {
    let line: TimedLyricLine
    let segments: [WatchLyricWordSegment]
    let coordinator: WatchPlaybackCoordinator
    let controller: WatchLyricsController

    @Environment(\.scenePhase) private var scenePhase
    @State private var clock: LyricPlaybackClock
    @State private var isPlaying: Bool
    @State private var duration: TimeInterval

    @MainActor
    init(
        line: TimedLyricLine,
        segments: [WatchLyricWordSegment],
        coordinator: WatchPlaybackCoordinator,
        controller: WatchLyricsController
    ) {
        self.line = line
        self.segments = segments
        self.coordinator = coordinator
        self.controller = controller
        let playing = coordinator.wantsPlayback && !coordinator.isBuffering
        var initialClock = LyricPlaybackClock()
        initialClock.reanchor(to: coordinator.elapsed, rate: playing ? 1 : 0)
        _clock = State(initialValue: initialClock)
        _isPlaying = State(initialValue: playing)
        _duration = State(initialValue: coordinator.duration)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying || scenePhase != .active)) { context in
            let playbackTime = clock.position(at: context.date, duration: duration)
            Group {
                if segments.isEmpty {
                    lineRevealText(at: playbackTime)
                } else {
                    wordKaraokeText(at: playbackTime)
                }
            }
            .font(WatchKaraokeLyricLineRow.lyricFont)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onReceive(
            coordinator.$elapsed.combineLatest(coordinator.$wantsPlayback, coordinator.$isBuffering, coordinator.$duration)
                .removeDuplicates { previous, current in previous == current }
        ) { elapsed, wantsPlayback, isBuffering, duration in
            let playing = wantsPlayback && !isBuffering
            clock.reanchor(to: elapsed, rate: playing ? 1 : 0)
            isPlaying = playing
            self.duration = duration
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            let playing = coordinator.wantsPlayback && !coordinator.isBuffering
            clock.reanchor(to: coordinator.elapsed, rate: playing ? 1 : 0)
            isPlaying = playing
            duration = coordinator.duration
        }
    }

    private func wordKaraokeText(at playbackTime: TimeInterval) -> Text {
        var text = AttributedString()
        for segment in segments {
            let progress = controller.wordRevealProgress(for: segment, at: playbackTime)
            var word = AttributedString(segment.text)
            word.foregroundColor = WatchTheme.primaryText.opacity(0.50 + 0.50 * progress)
            text.append(word)
        }
        return Text(text)
    }

    private func lineRevealText(at playbackTime: TimeInterval) -> some View {
        let progress = controller.lineRevealProgress(for: line, at: playbackTime)
        return Text(line.text)
            .foregroundStyle(
                LinearGradient(
                    stops: [
                        .init(color: WatchTheme.primaryText, location: 0),
                        .init(color: WatchTheme.primaryText, location: max(0.01, progress)),
                        .init(color: WatchTheme.primaryText.opacity(0.50), location: min(1.0, progress + 0.08)),
                        .init(color: WatchTheme.primaryText.opacity(0.50), location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
    }
}
