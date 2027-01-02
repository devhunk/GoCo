#if os(iOS)
import SwiftUI
import Combine
import UIKit

enum TrackRowStyle {
    /// Artwork + album column (playlists, search, daily).
    case full
    /// Track number, no artwork (album pages).
    case albumTrack
    /// Compact with artwork, no album column (artist hot songs, panels).
    case compact
    /// Spacious rows in the iPad liked music panel.
    case likedMusic

    var desktopRowHeight: CGFloat { Theme.Layout.trackRowHeight }
}

enum RecommendationContext {
    case daily
    case radar
}

/// Song rows need playback identity and indicator state, never the playback clock.
@MainActor
private final class TrackRowPlaybackState: ObservableObject {
    struct Snapshot: Equatable {
        var trackID: Int?
        var isPlaying: Bool
        var showNowPlaying: Bool
    }

    static let shared = TrackRowPlaybackState()
    @Published private(set) var snapshot: Snapshot
    private var subscription: AnyCancellable?

    private init() {
        let player = PlayerService.shared
        snapshot = Snapshot(trackID: player.currentTrack?.id, isPlaying: player.isPlaying,
                            showNowPlaying: player.showNowPlaying)
        subscription = Publishers.CombineLatest3(
            player.$currentTrack.map { $0?.id }.removeDuplicates(),
            player.$isPlaying.removeDuplicates(),
            player.$showNowPlaying.removeDuplicates()
        )
        .map { Snapshot(trackID: $0.0, isPlaying: $0.1, showNowPlaying: $0.2) }
        .removeDuplicates()
        .sink { [weak self] in self?.snapshot = $0 }
    }
}

// MARK: - Row

private struct DenseTrackRowsKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Song rows use the compact home metrics.
    var denseTrackRows: Bool {
        get { self[DenseTrackRowsKey.self] }
        set { self[DenseTrackRowsKey.self] = newValue }
    }
}

private struct TrackVersionsKey: EnvironmentKey {
    static let defaultValue: [Int: [AggregateSearch.Hit<Track>]] = [:]
}
extension EnvironmentValues {
    /// The platforms offering each listed song, the listed one first.
    var trackVersions: [Int: [AggregateSearch.Hit<Track>]] {
        get { self[TrackVersionsKey.self] }
        set { self[TrackVersionsKey.self] = newValue }
    }
}

private struct ShowsTrackPlatformMarksKey: EnvironmentKey {
    static let defaultValue = true
}
extension EnvironmentValues {
    /// Whether rows mark the platforms in `trackVersions`; the versions still
    /// drive the playing state and the version menu when hidden.
    var showsTrackPlatformMarks: Bool {
        get { self[ShowsTrackPlatformMarksKey.self] }
        set { self[ShowsTrackPlatformMarksKey.self] = newValue }
    }
}

struct TrackRow: View {
    /// Shared with the home chart header to keep its disclosure on the rank centerline.
    static let chartRankColumnWidth: CGFloat = 52

    let track: Track
    let index: Int
    var style: TrackRowStyle = .full
    var showsLikeButton = true
    var highlightsTopRanks = false
    var chartRank: Int?
    var chartGrowthRatio: Double?
    var previousChartRank: Int?
    var showsDuration = true
    var showsTrailingActions = true
    var showsAlbumSubtitle = false
    var playability: TrackPlayability = .playable
    /// Extra trailing text (e.g. play count for recents).
    var trailingText: String?
    /// Set when the row lives inside a user's own playlist (enables 删除).
    var removableFromPlaylistID: Int?
    var onRemoved: (() -> Void)?
    var onRecommendationReduced: ((Track) -> Void)?
    var onDeleteFromCloud: ((Track) -> Void)?
    let onPlay: () -> Void

    private let player = PlayerService.shared
    @ObservedObject private var playback = TrackRowPlaybackState.shared
    @EnvironmentObject private var account: AccountStore
    @Environment(\.openDestination) private var openDestination
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var compactArtworkSize: CGFloat = Theme.Layout.trackArtworkSize
    @ScaledMetric(relativeTo: .body) private var compactRowHeight: CGFloat = Theme.Layout.trackRowHeight
    @ScaledMetric(relativeTo: .body) private var denseArtworkSize: CGFloat = Theme.Layout.denseTrackArtworkSize
    @ScaledMetric(relativeTo: .body) private var denseRowHeight: CGFloat = Theme.Layout.denseTrackRowHeight
    @Environment(\.denseTrackRows) private var denseRows
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.trackVersions) private var trackVersions
    @Environment(\.showsTrackPlatformMarks) private var showsPlatformMarks
    @ScaledMetric(relativeTo: .body) private var compactAlbumRowHeight: CGFloat = 50
    // Native cells retain this view graph when rebound to another song. Scope
    // transient state and asynchronous completions to the song they belong to.
    @State private var hoveredTrackID: Int?
    #if os(iOS)
    /// The song whose row is showing the tap highlight (cell-reuse safe).
    @State private var tapHighlightTrackID: Int?
    @State private var tapHighlightTask: Task<Void, Never>?
    #endif
    @State private var reducingRecommendationIDs: Set<Int> = []
    /// Only this track's download state, so another row's transfer cannot
    /// re-evaluate this body four times a second.
    @ObservedObject private var downloadState: TrackDownloadState

    init(track: Track, index: Int, style: TrackRowStyle = .full, playability: TrackPlayability = .playable,
         highlightsTopRanks: Bool = false, showsDuration: Bool = true, showsTrailingActions: Bool = true, showsLikeButton: Bool = true, showsAlbumSubtitle: Bool = false,
         chartRank: Int? = nil, previousChartRank: Int? = nil, chartGrowthRatio: Double? = nil,
         trailingText: String? = nil, removableFromPlaylistID: Int? = nil, onRemoved: (() -> Void)? = nil,
         onRecommendationReduced: ((Track) -> Void)? = nil, onDeleteFromCloud: ((Track) -> Void)? = nil, onPlay: @escaping () -> Void) {
        self.chartGrowthRatio = chartGrowthRatio
        self.chartRank = chartRank
        self.previousChartRank = previousChartRank
        self.onDeleteFromCloud = onDeleteFromCloud
        self.track = track
        self.index = index
        self.style = style
        self.showsTrailingActions = showsTrailingActions
        self.showsDuration = showsDuration
        self.highlightsTopRanks = highlightsTopRanks
        self.showsLikeButton = showsLikeButton
        self.showsAlbumSubtitle = showsAlbumSubtitle
        self.playability = playability
        self.trailingText = trailingText
        self.removableFromPlaylistID = removableFromPlaylistID
        self.onRemoved = onRemoved
        self.onRecommendationReduced = onRecommendationReduced
        self.onPlay = onPlay
        _downloadState = ObservedObject(wrappedValue: DownloadManager.shared.trackState(for: track.id))
    }

    private var versions: [AggregateSearch.Hit<Track>] { trackVersions[track.id] ?? [] }
    private var isCurrent: Bool {
        guard let playing = playback.snapshot.trackID else { return false }
        return playing == track.id || versions.contains { $0.item.id == playing }
    }
    private var isHovering: Bool { hoveredTrackID == track.id }
    private var isReducingRecommendation: Bool { reducingRecommendationIDs.contains(track.id) }
    private var isOffline: Bool { downloadState.isOffline }
    private var isPlayable: Bool { playability == .playable || isOffline }
    private var needsNetwork: Bool { downloadState.needsNetwork }
    private var showsArtwork: Bool {
        #if os(iOS)
        return true
        #else
        return style != .albumTrack
        #endif
    }

    private var hidesLeadingIndex: Bool {
        if chartRank != nil { return true }
        #if os(iOS)
        return !highlightsTopRanks
        #else
        return !highlightsTopRanks
        #endif
    }

    private var isCompact: Bool { true }

    var body: some View {
        HStack(spacing: Theme.Spacing.control) {
            if !hidesLeadingIndex {
                leadingIndicator
            }

            if showsArtwork {
                artwork
            }

            VStack(alignment: .leading, spacing: denseRows ? Theme.Spacing.micro : Theme.Spacing.tight) {
                songTitle
                    .lineLimit(titleLineLimit)
                    .truncationMode(.tail)
                HStack(spacing: Theme.Spacing.tight + 2) {
                    if showsPlatformMarks { PlatformMarkRow(providers: versions.map(\.provider), size: 14) }
                    if showsAlbumSubtitle, !track.album.name.isEmpty {
                        Text("\(track.artistNames)\(!isCompact && style == .likedMusic ? " · " : " - ")\(track.album.name)")
                            .font(Theme.Typography.secondary)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        artistLinks
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if style == .full && !isCompact {
                if track.album.id != 0, !track.album.name.isEmpty {
                    Button {
                        openDestination(.album(track.album.id))
                    } label: {
                        Text(track.album.name)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开专辑：\(track.album.name)")
                    .frame(maxWidth: 220, alignment: .leading)
                } else {
                    Text(track.album.name)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 220, alignment: .leading)
                }
            }

            if let reason = playability.reason, !isOffline {
                Text(reason)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
            }

            if let trailingText {
                Text(trailingText)
                    .font(Theme.Typography.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            if showsTrailingActions {
                likeAndDuration
                    .padding(.leading, Theme.Spacing.control)
            }
        }
        .padding(.horizontal, Theme.Layout.trackRowHorizontalInset)
        .padding(.vertical, rowVerticalPadding)
        // Keep the row and its virtual scroll extent in agreement (#3).
        .frame(height: rowHeight)
        .opacity(isPlayable && !needsNetwork ? 1 : 0.45)
        #if os(iOS)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
                .fill(.primary.opacity(tapHighlightTrackID == track.id ? 0.08 : 0))
        )
        #endif
        .contentShape(Rectangle())
        .scrollAwareHover { hovering in
            // Scrolling moves many rows beneath the pointer. Avoid starting a
            // new implicit animation for every row crossed during a scroll.
            hoveredTrackID = hovering ? track.id : nil
        }
        #if os(macOS)
        .onTapGesture(count: 2) {
            playSelectedTrack()
        }
        #else
        .onTapGesture {
            flashTapHighlight()
            playSelectedTrack()
        }
        #endif
        .contextMenu { contextMenuItems }
        .onChange(of: track.id) { _ in
            hoveredTrackID = nil
            #if os(iOS)
            tapHighlightTask?.cancel()
            tapHighlightTask = nil
            tapHighlightTrackID = nil
            #endif
        }
    }

    #if os(iOS)
    /// Table-cell style select-then-fade, since the row is a tap gesture and
    /// has no pressed state of its own.
    private func flashTapHighlight() {
        let id = track.id
        tapHighlightTask?.cancel()
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { tapHighlightTrackID = id }
        tapHighlightTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            withAnimation(.easeOut(duration: 0.4)) {
                if tapHighlightTrackID == id { tapHighlightTrackID = nil }
            }
        }
    }
    #endif

    private func playSelectedTrack() {
        if needsNetwork { ToastCenter.shared.show(String(localized: "此歌曲需要联网播放")) }
        else if isPlayable {
            AppHaptics.lightImpact()
            onPlay()
        }
    }

    @ViewBuilder
    private var artwork: some View {
        #if os(iOS)
        Button {
            AppHaptics.lightImpact()
            onPlay()
        } label: {
            artworkImage
        }
        .buttonStyle(PressableButtonStyle(pressScale: 0.92))
        .disabled(!isPlayable)
        .accessibilityLabel("播放：\(track.name)")
        #else
        if track.album.id != 0, !track.album.name.isEmpty {
            Button {
                openDestination(.album(track.album.id))
            } label: {
                artworkImage
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开专辑：\(track.album.name)")
        } else {
            artworkImage
        }
        #endif
    }

    @ViewBuilder
    private var artworkImage: some View {
        if isCompact {
            CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(160), animated: false)
                .frame(width: artworkSize, height: artworkSize)
                #if os(iOS)
                .compositingGroup()
                #endif
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
        } else {
            CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(96), animated: false)
                .frame(width: style == .likedMusic ? 48 : 42, height: style == .likedMusic ? 48 : 42)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
        }
    }

    @ViewBuilder
    private var artistLinks: some View {
        #if os(iOS)
        Text(track.artistNames)
            .font(Theme.Typography.secondary)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        #else
        let artists = track.artists.filter { $0.id != 0 && !$0.name.isEmpty }
        if artists.isEmpty {
            Text(track.artistNames)
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            HStack(spacing: 0) {
                ForEach(Array(artists.enumerated()), id: \.offset) { index, artist in
                    if index > 0 {
                        Text(" / ")
                    }
                    Button {
                        openDestination(.artist(artist.id))
                    } label: {
                        Text(artist.name)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看艺人：\(artist.name)")
                }
            }
            .font(Theme.Typography.secondary)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        #endif
    }

    private var artworkSize: CGFloat { denseRows ? denseArtworkSize : compactArtworkSize }

    /// The row height already scales with Dynamic Type, but a single line still
    /// truncates once the text grows. Give the title a second line at the
    /// accessibility sizes; default sizes keep the one-line design. Dense home
    /// shelves are scaled less generously, so they keep one line: a second one
    /// could not fit and would just be dropped by the fixed row height.
    private var titleLineLimit: Int {
        dynamicTypeSize.isAccessibilitySize && !denseRows ? 2 : 1
    }

    /// Reclaims the inner padding for that second line. The scaled row height
    /// itself is untouched, so the list's virtual scroll extent is unchanged.
    private var rowVerticalPadding: CGFloat {
        if denseRows { return Theme.Spacing.tight }
        return dynamicTypeSize.isAccessibilitySize ? 0 : Theme.Spacing.small
    }

    private var rowHeight: CGFloat {
        if denseRows { return denseRowHeight }
        if isCompact { return compactRowHeight }
        if style == .likedMusic { return 64 }
        if style == .albumTrack {
            return isCompact ? compactAlbumRowHeight : style.desktopRowHeight
        }
        return isCompact ? compactRowHeight : style.desktopRowHeight
    }

    @ViewBuilder
    private var leadingIndicator: some View {
        ZStack {
            if isCurrent && !highlightsTopRanks {
                PlayingIndicator(animating: playback.snapshot.isPlaying && !playback.snapshot.showNowPlaying)
            } else if isHovering, isPlayable, !highlightsTopRanks {
                Button(action: onPlay) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.pressable)
            } else {
                Text(String(index))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(highlightsTopRanks && index <= 3 ? AnyShapeStyle(Theme.accent) : (style == .likedMusic ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary)))
            }
        }
        .frame(width: 28)
    }

    private var songTitle: Text {
        let title = Text(track.name)
            .font(Theme.Typography.trackTitle)
            .foregroundColor(isCurrent ? (!isCompact && style == .likedMusic ? Theme.LikedMusic.accent(colorScheme) : Theme.accent) : .primary)
        guard let subtitle = track.subtitle, !subtitle.isEmpty, !isCompact else { return title }
        // One text run truncates once, after giving the main title its full width.
        return title + Text("  (\(subtitle))")
            .font(.system(size: 12))
            .foregroundColor(Color.secondary.opacity(0.6))
    }

    private var likeAndDuration: some View {
        HStack(spacing: 8) {
            #if os(macOS)
            // A saved track already keeps the button visible through its own state.
            TrackDownloadButton(track: track, isVisible: isHovering)
                // Keep download confirmation and in-flight button state bound
                // to their original song without replacing the whole row.
                .id(track.id)
            #else
            TrackDownloadButton(track: track, isVisible: false)
                .id(track.id)
            #endif
            if showsLikeButton && account.provider(for: track).supportsFavoriteChanges {
                let liked = account.isLiked(track.id)
                PlayerHeartIcon(liked: liked, size: 18)
                    .id(track.id)
                    .frame(width: 24, height: 24)
                    .opacity(liked ? 1 : 0)
                    .animation(reduceMotion ? nil : AppAnimation.quick, value: liked)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("已喜爱")
                    .accessibilityHidden(!liked)
            }

            if let chartRank {
                ZStack(alignment: .center) {
                    if isCurrent {
                        PlayingIndicator(animating: playback.snapshot.isPlaying && !playback.snapshot.showNowPlaying)
                            .foregroundStyle(Theme.accent)
                            .accessibilityLabel(playback.snapshot.isPlaying ? "正在播放" : "已暂停")
                            .transition(.opacity)
                    } else {
                        VStack(alignment: .center, spacing: 3) {
                            Text(String(chartRank))
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                                .foregroundStyle(chartRank <= 3 ? Theme.accent : Color.secondary)
                            chartMovement(rank: chartRank)
                        }
                        .transition(.opacity)
                    }
                }
                .frame(width: Self.chartRankColumnWidth, alignment: .center)
                .animation(reduceMotion ? nil : AppAnimation.quick, value: isCurrent)
            } else if showsDuration {
                // Keep duration text and its playback replacement on the same centerline.
                ZStack(alignment: .center) {
                    Text(Formatters.duration(track.duration))
                        .font(Theme.Typography.caption.monospacedDigit())
                        .foregroundStyle(!isCompact && style == .likedMusic ? .secondary : .tertiary)
                        .opacity(isCompact && isCurrent ? 0 : 1)
                        .accessibilityHidden(isCompact && isCurrent)
                    if isCompact && isCurrent {
                        PlayingIndicator(animating: playback.snapshot.isPlaying && !playback.snapshot.showNowPlaying)
                            .foregroundStyle(Theme.accent)
                            .accessibilityLabel(playback.snapshot.isPlaying ? "正在播放" : "已暂停")
                            .transition(.opacity)
                    }
                }
                .frame(width: 36, alignment: .center)
                .animation(reduceMotion ? nil : AppAnimation.quick, value: isCurrent)
            }
        }
    }

    @ViewBuilder
    private func chartMovement(rank: Int) -> some View {
        if let ratio = chartGrowthRatio, ratio.isFinite {
            HStack(spacing: 2) {
                if ratio != 0 {
                    Image(systemName: ratio > 0 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                        .font(.system(size: 7))
                }
                Text("\(abs(ratio).formatted(.number.precision(.fractionLength(0...1))))%")
                    .font(.system(size: 10).monospacedDigit())
            }
            .foregroundStyle(ratio > 0 ? Color.red : ratio < 0 ? Color.green : Color.secondary)
            .accessibilityLabel("涨跌幅 \(ratio.formatted())%")
        } else if let previousChartRank {
            if previousChartRank <= 0 {
                Text("NEW")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .accessibilityLabel("新上榜")
            } else {
                let change = previousChartRank - rank
                HStack(spacing: 2) {
                    if change != 0 {
                        Image(systemName: change > 0 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                            .font(.system(size: 7))
                    }
                    Text(change == 0 ? "—" : String(abs(change)))
                        .font(.system(size: 10).monospacedDigit())
                }
                .foregroundStyle(change > 0 ? Color.red : change < 0 ? Color.green : Color.secondary)
                .accessibilityLabel(change == 0 ? "排名不变" : "\(change > 0 ? "上升" : "下降") \(abs(change)) 名")
            }
        } else {
            Text("—")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .accessibilityLabel("无排名变化数据")
        }
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        Button("播放") {
            AppHaptics.lightImpact()
            onPlay()
        }
        TrackDownloadActions(track: track)
        #if os(iOS)
        Button("传输至 Apple Watch", systemImage: "applewatch") {
            Task {
                await WatchCompanionBridge.shared.enqueueTracksForWatch([track])
                await MainActor.run { AppHaptics.lightImpact() }
                ToastCenter.shared.show(String(localized: "已将“\(track.name)”加入 Apple Watch 传输队列"))
            }
        }
        Button("添加到 Apple Watch 播放列表…", systemImage: "text.badge.plus") {
            AppHaptics.lightImpact()
            TrackRowSheetPresenter.shared.sheet = .watchPlaylist(track)
        }
        #endif
        Button("下一首播放") {
            player.addToPlayNext(track)
            AppHaptics.selection()
        }
        if versions.count > 1 {
            Menu("播放平台") {
                ForEach(versions, id: \.provider) { version in
                    Button(version.provider.name) {
                        AppHaptics.lightImpact()
                        player.play(tracks: [version.item], source: .none)
                    }
                }
            }
        }
        Divider()
        if account.provider(for: track).isBuiltIn && account.provider(for: track) == .qq {
            Button("歌曲相关内容") { openDestination(.qqBrowse(.songRelated(track.id))) }
        }
        let liked = account.isLiked(track.id)
        if account.provider(for: track).supportsFavoriteChanges {
        Button(liked ? String(localized: "从“喜爱歌曲”中移除") : String(localized: "添加到“喜爱歌曲”")) {
            Task { await PlayerFavoriteButton.toggleFavorite(trackID: track.id, account: account) }
        }
        }
        if account.provider(for: track).supports(.playlistTrackAddition) {
        Button("添加到播放列表…") {
            AppHaptics.lightImpact()
            #if os(macOS)
            AddToPlaylistPresenter.shared.track = track
            #else
            TrackRowSheetPresenter.shared.sheet = .addToPlaylist(track)
            #endif
        }
        }
        if let onDeleteFromCloud, track.provider.canDeleteCloudMusic {
            Button("从云盘中删除", role: .destructive) {
                AppHaptics.lightImpact()
                onDeleteFromCloud(track)
            }
        }
        if let pid = removableFromPlaylistID {
            Button("从播放列表中移除", role: .destructive) {
                Task {
                    do {
                        try await NeteaseAPI.playlistTracks(op: "del", playlistID: pid, trackIDs: [track.id])
                        AppHaptics.selection()
                        onRemoved?()
                        ToastCenter.shared.show(String(localized: "已从播放列表中移除"))
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription)
                    }
                }
            }
        }
        #if os(macOS)
        if !account.isLiked(track.id), let onRecommendationReduced {
            Button(String(localized: "减少推荐"), role: .destructive) {
                guard !isReducingRecommendation else { return }
                let trackID = track.id
                reducingRecommendationIDs.insert(trackID)
                Task {
                    defer { reducingRecommendationIDs.remove(trackID) }
                    do {
                        let replacement = try await NeteaseAPI.dislikeRecommendedSong(id: track.id)
                        onRecommendationReduced(replacement)
                        ToastCenter.shared.show(String(localized: "已减少推荐"))
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription)
                    }
                }
            }
            .disabled(isReducingRecommendation)
        }
        #endif
        Divider()
        if track.album.id != 0 {
            Button("查看专辑") {
                AppHaptics.selection()
                openDestination(.album(track.album.id))
            }
        }
        ForEach(track.artists.filter { $0.id != 0 && !$0.name.isEmpty }.prefix(3)) { artist in
            Button("查看艺人：\(artist.name)") {
                AppHaptics.selection()
                openDestination(.artist(artist.id))
            }
        }
        if !track.isGoCoLocal, let url = track.musicShareURL {
            Divider()
            Button("拷贝链接") {
                AppHaptics.lightImpact()
                Platform.copyToPasteboard(string: url.absoluteString)
                ToastCenter.shared.show(String(localized: "已拷贝链接"))
            }
            ShareLink(item: url) {
                Text("分享")
            }
        }
    }
}

// MARK: - Playing indicator

/// The four bars beside the row that's playing.
///
/// Deliberately not a SwiftUI animation. Driving these from `TimelineView` —
/// as this did for a long time — makes SwiftUI re-evaluate and re-lay-out the
/// enclosing tree on every tick, and with the now-playing page presented as an
/// overlay that tree is the entire window. Profiling put the cost at roughly
/// 30% of a core, for four 14pt bars.
///
/// Scaling plain `CALayer`s instead is a compositing change: no `draw`, no
/// layout invalidation, nothing above it in the tree ever learns a frame
/// happened.
struct PlayingIndicator: View {
    var animating: Bool
    var color: Color = Theme.accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isTabPageVisible) private var isTabPageVisible
    @ObservedObject private var windowVisibility = MainWindowVisibility.shared
    @ObservedObject private var playback = TrackRowPlaybackState.shared

    private var shouldAnimate: Bool {
        animating
            && !reduceMotion
            && isTabPageVisible
            && windowVisibility.isVisible
            && !playback.snapshot.showNowPlaying
    }

    var body: some View {
        SpectrumBars(animating: shouldAnimate, color: color)
            .frame(width: SpectrumBarsView.width, height: SpectrumBarsView.maxHeight)
    }
}

#if os(macOS)
private struct SpectrumBars: NSViewRepresentable {
    var animating: Bool
    let color: Color
    func makeNSView(context: Context) -> SpectrumBarsView { SpectrumBarsView(color: color) }
    func updateNSView(_ view: SpectrumBarsView, context: Context) {
        view.updateColor(color)
        view.animating = animating
    }
    static func dismantleNSView(_ view: SpectrumBarsView, coordinator: ()) {
        view.animating = false
    }
}
#else
private struct SpectrumBars: UIViewRepresentable {
    var animating: Bool
    let color: Color
    func makeUIView(context: Context) -> SpectrumBarsView { SpectrumBarsView(color: color) }
    func updateUIView(_ view: SpectrumBarsView, context: Context) {
        view.updateColor(color)
        view.animating = animating
    }
    static func dismantleUIView(_ view: SpectrumBarsView, coordinator: ()) {
        view.animating = false
    }
}
#endif

final class SpectrumBarsView: PlatformView {
    static let minHeight: CGFloat = 3
    static let maxHeight: CGFloat = 14
    static let barWidth: CGFloat = 2.5
    static let spacing: CGFloat = 2
    static let width =
        CGFloat(AudioSpectrum.bandCount) * barWidth
        + CGFloat(AudioSpectrum.bandCount - 1) * spacing

    private var bars: [CALayer] = []
    private var barColor: Color
    private var timer: Timer?
    private var startedAt = CACurrentMediaTime()
    private var observers: Set<AnyCancellable> = []

    var animating = false {
        didSet {
            guard animating != oldValue else { return }
            updateTimerState()
        }
    }

    init(color: Color = Theme.accent) {
        self.barColor = color
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: Self.maxHeight))
        #if os(macOS)
        wantsLayer = true
        #endif
        buildBars()
        #if os(iOS)
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: SpectrumBarsView, _) in
                view.refreshBarColors()
            }
        }
        #endif
        // Stop immediately on backgrounding or full-player cover even if SwiftUI defers updates.
        MainWindowVisibility.shared.$isVisible.removeDuplicates().map { _ in }
            .merge(with: PlayerService.shared.$showNowPlaying.removeDuplicates().map { _ in })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.updateTimerState() } }
            .store(in: &observers)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { timer?.invalidate() }

    /// `NSView.layer` is optional; `UIView.layer` is not.
    private var hostLayer: CALayer? { layer }

    private func buildBars() {
        guard let host = hostLayer else { return }
        let color = resolvedBarCGColor
        for _ in 0..<AudioSpectrum.bandCount {
            let bar = CALayer()
            bar.backgroundColor = color
            bar.cornerRadius = 1
            // Centered anchor so a scale grows the bar symmetrically.
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: Self.maxHeight)
            host.addSublayer(bar)
            bars.append(bar)
        }
        apply(scaleForAll: Self.minHeight / Self.maxHeight)
    }

    private var resolvedBarCGColor: CGColor {
        #if os(iOS)
        return UIColor(barColor).resolvedColor(with: traitCollection).cgColor
        #else
        return PlatformColor(barColor).cgColor
        #endif
    }

    func updateColor(_ color: Color) {
        barColor = color
        refreshBarColors()
    }

    private func refreshBarColors() {
        let color = resolvedBarCGColor
        guard bars.first?.backgroundColor != color else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars { bar.backgroundColor = color }
        CATransaction.commit()
    }

    #if os(macOS)
    override func layout() {
        super.layout()
        positionBars()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTimerState()
    }
    #else
    override func layoutSubviews() {
        super.layoutSubviews()
        positionBars()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { refreshBarColors() }
        updateTimerState()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #unavailable(iOS 17.0),
           traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            refreshBarColors()
        }
    }
    #endif

    private func positionBars() {
        for (i, bar) in bars.enumerated() {
            bar.position = CGPoint(
                x: CGFloat(i) * (Self.barWidth + Self.spacing) + Self.barWidth / 2,
                y: bounds.midY)
        }
    }

    private var shouldRunTimer: Bool {
        animating && window != nil && MainWindowVisibility.shared.isVisible && !PlayerService.shared.showNowPlaying
    }

    private func updateTimerState() {
        shouldRunTimer ? start() : stop()
    }

    private func start() {
        guard timer == nil else { return }
        startedAt = CACurrentMediaTime()
        // Common mode so the bars keep moving while a list is being scrolled.
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        apply(scaleForAll: Self.minHeight / Self.maxHeight)
    }

    @MainActor
    private func tick() {
        let spectrum = AudioSpectrum.shared
        let live: Bool
        switch spectrum.tapState {
        case .tapped:
            // Samples may still be a few hundred milliseconds out while the
            // source buffers. Hold still through that rather than animating,
            // which reads as a glitch right as a song starts.
            live = spectrum.isLive
            guard live else {
                apply(scaleForAll: Self.minHeight / Self.maxHeight)
                return
            }
        case .untappable:
            live = false
        case .idle, .preparing:
            // Not yet known whether this source can be tapped.
            apply(scaleForAll: Self.minHeight / Self.maxHeight)
            return
        }

        let elapsed = CACurrentMediaTime() - startedAt
        let span = Self.maxHeight - Self.minHeight

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            // Real band levels when the tap is feeding us; otherwise the old
            // decorative sine, so untappable sources still look alive.
            let level = live
                ? CGFloat(spectrum.level(at: i))
                : CGFloat(abs(sin(elapsed * 2.4 + Double(i) * 0.9)))
            let height = Self.minHeight + span * level
            bar.transform = CATransform3DMakeScale(1, height / Self.maxHeight, 1)
        }
        CATransaction.commit()
    }

    private func apply(scaleForAll scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars {
            bar.transform = CATransform3DMakeScale(1, scale, 1)
        }
        CATransaction.commit()
    }
}

// MARK: - Track list

struct TrackListView: View {
    struct HorizontalLayout {
        let rows: Int
        let columnWidth: CGFloat
        let rowHeight: CGFloat
    }

    enum Layout {
        case stack
        #if os(macOS)
        /// One reusable native table cell, retaining the complete playback queue.
        case singleRow(Int)
        #endif
    }

    private let rowSpacing: CGFloat = 1

    let tracks: [Track]
    var displayLimit: Int?
    /// History can contain the same song more than once; retain each record's identity.
    var rowIDs: [String]? = nil
    var style: TrackRowStyle = .full
    var showsLikeButton = true
    var showsAlbumSubtitle = false
    var columns = 1
    /// Defaults to the shared iPad library style, including horizontal song shelves.
    var showsRowSeparators: Bool? = nil
    var source: PlaySource = .none
    /// The place this list belongs to, for the Dock menu's recents.
    var context: PlayContext?
    /// Queue started by tapping a row; defaults to the displayed tracks, so a
    /// filtered list can still play its whole collection.
    var playbackQueue: [Track]?
    var removableFromPlaylistID: Int?
    var onRemoved: ((Track) -> Void)?
    var onDeleteFromCloud: ((Track) -> Void)?
    var recommendationContext: RecommendationContext?
    var onRecommendationReduced: ((Track, Track) -> Void)?
    var trailingText: ((Track) -> String?)?
    var onLastTrackAppear: (() -> Void)?
    var selection: Binding<Set<Int>>?
    var layout: Layout = .stack
    var horizontalLayout: HorizontalLayout?

    // Playback state belongs to TrackRow; the list only starts playback.
    private let player = PlayerService.shared
    var libraryLayout = MusicLibraryTrackLayout()

    private var showsColumnSeparator: Bool {
        libraryLayout.usesPanel && style == .likedMusic && columns == 2 && tracks.count > 1
    }

    @ViewBuilder
    var body: some View {
        if let horizontalLayout {
            let limit = min(tracks.count, max(0, displayLimit ?? tracks.count))
            let ids = resolvedRowIDs(count: limit)
            LazyHGrid(rows: Array(repeating: GridItem(.fixed(horizontalLayout.rowHeight), spacing: rowSpacing),
                                 count: max(1, horizontalLayout.rows)), alignment: .top, spacing: Theme.Spacing.group) {
                ForEach((0..<limit).map { (index: $0, id: ids[$0]) }, id: \.id) { index, _ in
                    row(at: index)
                        .frame(width: horizontalLayout.columnWidth)
                }
            }
        } else {
            switch layout {
            case .stack:
                if columns > 1 {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: showsColumnSeparator ? MusicLibraryTrackLayout.dividedColumnSpacing : Theme.Spacing.component), count: columns),
                              alignment: .leading, spacing: rowSpacing) {
                        rows(in: tracks.indices)
                    }
                    .overlay {
                        if showsColumnSeparator {
                            // Keep the divider inside the scrolling song grid, away from the header.
                            Rectangle()
                                .fill(Color.primary.opacity(0.05))
                                .frame(width: 0.5)
                                .offset(x: MusicLibraryTrackLayout.columnSeparatorOpticalOffset)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                } else {
                    LazyVStack(spacing: rowSpacing) { rows(in: tracks.indices) }
                }
            #if os(macOS)
            case .singleRow(let index):
                // The native table already provides one reusable cell. A keyed
                // ForEach here would discard the entire row graph on every reuse.
                row(at: index)
            #endif
            }
        }
    }

    private func resolvedRowIDs(count: Int) -> [String] {
        var counts: [String: Int] = [:]
        var result: [String] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let base = (rowIDs != nil && rowIDs!.indices.contains(index))
                ? rowIDs![index]
                : String(tracks[index].id)
            let occurrence = counts[base, default: 0]
            counts[base] = occurrence + 1
            result.append(occurrence == 0 ? base : "\(base)#\(occurrence)")
        }
        return result
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func rows(in range: Range<Int>) -> some View {
        let ids = resolvedRowIDs(count: range.upperBound)
        return ForEach(range.map { (index: $0, id: ids[$0]) }, id: \.id) { index, _ in
            row(at: index)
        }
    }

    private func row(at index: Int) -> some View {
        let track = tracks[index]
        let recommendationHandler = onRecommendationReduced
        let row = TrackRow(
            track: track,
            index: style == .albumTrack ? (track.trackNo > 0 ? track.trackNo : index + 1) : index + 1,
            style: style,
            showsLikeButton: showsLikeButton,
            showsAlbumSubtitle: showsAlbumSubtitle,
            trailingText: trailingText?(track),
            removableFromPlaylistID: removableFromPlaylistID,
            onRemoved: { onRemoved?(track) },
            onRecommendationReduced: recommendationContext == nil || recommendationHandler == nil
                ? nil
                : { replacement in recommendationHandler?(track, replacement) },
            onDeleteFromCloud: onDeleteFromCloud
        ) {
            player.play(tracks: playbackQueue ?? tracks, source: source, startAt: track,
                        context: context)
        }
        return VStack(spacing: 0) {
            if let selection {
                let selected = selection.wrappedValue.contains(track.id)
                Button {
                    withAnimation(reduceMotion ? nil : AppAnimation.snappy) {
                        if selected { selection.wrappedValue.remove(track.id) }
                        else { selection.wrappedValue.insert(track.id) }
                    }
                    AppHaptics.selection()
                } label: {
                    HStack(spacing: 0) {
                        SelectionCheckmarkIcon(isSelected: selected, size: 20, unselectedColor: Color.secondary)
                            .frame(width: 32)
                        row.disabled(true).allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.rowPress)
                .accessibilityLabel(Text("\(track.name), \(track.artistNames)"))
                .accessibilityValue(selected ? Text("已选择") : Text("未选择"))
                .accessibilityIdentifier("select-download-\(track.id)")
            } else { row }
        }
        .onAppear {
            if index == tracks.count - 1 { onLastTrackAppear?() }
        }
        .overlay(alignment: .bottom) {
            if (showsRowSeparators ?? (libraryLayout.usesPanel && style == .likedMusic)),
               hasFollowingRow(at: index) {
                MusicLibrarySeparator(
                    leadingInset: separatorLeadingInset + (selection == nil ? 0 : 32),
                    trailingInset: Theme.Layout.trackRowHorizontalInset)
            }
        }
    }

    private var separatorLeadingInset: CGFloat {
        #if os(iOS)
        return Theme.Layout.trackRowHorizontalInset + Theme.Layout.trackArtworkSize * UIFontMetrics(forTextStyle: .body).scaledValue(for: 1) + Theme.Spacing.control
        #else
        return 10 + 48 + 12
        #endif
    }

    private func hasFollowingRow(at index: Int) -> Bool {
        if let horizontalLayout {
            // A horizontal grid fills each column from top to bottom.
            let rows = max(1, horizontalLayout.rows)
            return index % rows < rows - 1 && index + 1 < tracks.count
        }
        return index + max(1, columns) < tracks.count
    }

}

// MARK: - Add to playlist

#if os(macOS)
/// One window-level sheet for every song row. A `.sheet` on each row gives
/// dozens of on-screen rows their own presentation host.
@MainActor
final class AddToPlaylistPresenter: ObservableObject {
    static let shared = AddToPlaylistPresenter()
    @Published var track: Track?
}

struct AddToPlaylistPresentation: ViewModifier {
    @ObservedObject private var presenter = AddToPlaylistPresenter.shared

    func body(content: Content) -> some View {
        content.sheet(item: $presenter.track) { track in
            AddToPlaylistSheet(track: track)
        }
    }
}
#endif

#if os(iOS)
/// Single window-level sheet presenter for track-row actions on iOS 16+,
/// avoiding sibling `.sheet(item:)` modifiers inside `LazyVStack`/`LazyHGrid`.
@MainActor
final class TrackRowSheetPresenter: ObservableObject {
    enum Sheet: Identifiable {
        case addToPlaylist(Track)
        case watchPlaylist(Track)

        var id: String {
            switch self {
            case .addToPlaylist(let track): return "playlist-\(track.id)"
            case .watchPlaylist(let track): return "watch-\(track.id)"
            }
        }
    }

    static let shared = TrackRowSheetPresenter()
    @Published var sheet: Sheet?
}

struct TrackRowSheetPresentation: ViewModifier {
    @ObservedObject private var presenter = TrackRowSheetPresenter.shared

    func body(content: Content) -> some View {
        content.sheet(item: $presenter.sheet) { sheet in
            switch sheet {
            case .addToPlaylist(let track):
                AddToPlaylistSheet(track: track)
            case .watchPlaylist(let track):
                GoCoAddToPlaylistSheet(track: track)
            }
        }
    }
}
#endif

struct AddToPlaylistSheet: View {
    let track: Track
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        sheetContent
            #if os(iOS)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            #endif
    }

    @ViewBuilder
    private var sheetContent: some View {
        #if os(iOS)
        if #available(iOS 16.4, *) {
            content.presentationBackground(Theme.barMaterial)
        } else {
            content.background(Theme.barMaterial)
        }
        #else
        content.background(Theme.barMaterial)
        #endif
    }

    private var content: some View {
        AddToPlaylistContent(track: track) { dismiss() }
            #if os(iOS)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            #else
            .frame(width: 440, height: 540)
            #endif
    }
}
#endif
