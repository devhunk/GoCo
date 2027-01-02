#if os(iOS)
import SwiftUI

extension AggregateMode {
    /// 「我喜欢」 leads, then the lists the user made, then the saved ones.
    func orderedPlaylists(of provider: MusicProvider, likedID: Int?) -> [PlaylistSummary] {
        let all = playlists(of: provider)
        let isLiked = { (playlist: PlaylistSummary) in playlist.isLikedSongsList || playlist.id == likedID }
        let rest = all.filter { !isLiked($0) }
        return all.filter(isLiked) + rest.filter { isCreated($0, on: provider) } + rest.filter { !isCreated($0, on: provider) }
    }
}

/// Every playlist of one platform, as a grid.
struct PlatformPlaylistsView: View {
    let provider: MusicProvider
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var mode = AggregateMode.shared

    var body: some View {
        let playlists = mode.orderedPlaylists(of: provider, likedID: account.likedSongsPlaylist?.id)
        let isLoading = playlists.isEmpty && mode.loadingProviders.contains(provider)
        ScenePreservingScrollView {
            VStack(spacing: Theme.Spacing.section) {
                Group {
                    if isLoading {
                        MusicLibraryCardLoadingView(circularCover: false)
                    } else if let error = mode.libraries[provider]?.error, playlists.isEmpty {
                        ErrorStateView(message: error) { Task { await mode.refresh(force: true) } }
                    } else if playlists.isEmpty {
                        EmptyStateView(icon: "music.note.list", title: "无播放列表")
                            .frame(maxWidth: .infinity, minHeight: 300)
                    } else {
                        CardGrid {
                            ForEach(playlists) { playlist in
                                NavigationLink(value: Destination.playlist(playlist.id)) {
                                    PlaylistCoverCard(playlist: playlist,
                                                      subtitle: String(localized: "\(playlist.trackCount) 首歌曲"))
                                }
                                .buttonStyle(.interactiveCard)
                            }
                        }
                        .padding(.horizontal, Theme.Layout.contentInset)
                    }
                }
                .loadingCrossfade(isLoading)
                PlayerClearanceSpacer()
            }
            .padding(.top, Theme.Spacing.component)
        }
        .navigationTitle(provider.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// Every signed-in platform's playlists, one horizontally scrolling row per platform.
struct AggregateLibrarySections: View {
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var mode = AggregateMode.shared
    @ObservedObject private var collections = AggregateCollections.shared
    @Environment(\.openDestination) private var openDestination
    var sectionSpacing: CGFloat = Theme.Spacing.control
    /// The enclosing List already insets its section contents.
    var insetsHeaders = true
    @State private var creatingFor: MusicProvider?
    @State private var newPlaylistName = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            ForEach(mode.providers) { provider in platformSection(provider) }
            if !collections.albums.isEmpty {
                albumSection
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.standard, value: !collections.albums.isEmpty)
    }

    /// The latest saves; the header opens the whole wall.
    private var albumSection: some View {
        VStack(alignment: .leading, spacing: sectionSpacing) {
            SectionHeader(title: "收藏的专辑", subtitle: "\(collections.albums.count)") { openDestination(.collections) }
                .padding(.horizontal, insetsHeaders ? Theme.Layout.contentInset : 0)
            HomeCoverShelf(items: Array(collections.albums.prefix(24)), cardWidth: Theme.Layout.cardSize, rows: 1) { album in
                Button { openDestination(.album(album.shown.id)) } label: {
                    AlbumWallCard(album: album.shown, providers: album.providers)
                }
                .buttonStyle(.interactiveCard)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func platformSection(_ provider: MusicProvider) -> some View {
        let items = mode.orderedPlaylists(of: provider, likedID: account.likedSongsPlaylist?.id)
        let error = mode.libraries[provider]?.error
        return VStack(alignment: .leading, spacing: sectionSpacing) {
            PlatformSectionHeader(provider: provider, count: items.count,
                                  onCreate: provider.supports(.playlistCreation) ? {
                                      AppHaptics.lightImpact()
                                      creatingFor = provider
                                  } : nil) {
                openDestination(.platformPlaylists(provider))
            }
            .padding(.horizontal, insetsHeaders ? Theme.Layout.contentInset : 0)
            Group {
                if items.isEmpty {
                    Group {
                        if mode.loadingProviders.contains(provider) {
                            ProgressView()
                        } else if let error {
                            HStack(spacing: Theme.Spacing.small) {
                                Text(error).lineLimit(2)
                                Button("重试") { Task { await mode.refresh(force: true) } }
                            }
                        } else {
                            Text("无播放列表")
                        }
                    }
                    .font(Theme.Typography.secondary)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .transition(.opacity)
                } else {
                    Group {
                        HomeCoverShelf(items: items, cardWidth: Theme.Layout.cardSize, rows: 1) { playlist in
                            Button { openDestination(.playlist(playlist.id)) } label: {
                                PlaylistCoverCard(playlist: playlist,
                                                  subtitle: String(localized: "\(playlist.trackCount) 首歌曲"))
                            }
                            .buttonStyle(.interactiveCard)
                        }
                        if let error {
                            HStack(spacing: Theme.Spacing.small) {
                                Text(error).lineLimit(2).foregroundStyle(.secondary)
                                Button("重试") { Task { await mode.refresh(force: true) } }
                            }
                            .font(Theme.Typography.secondary)
                            .padding(.horizontal, insetsHeaders ? Theme.Layout.contentInset : 0)
                            .transition(.opacity)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : AppAnimation.standard, value: items.isEmpty)
            .animation(reduceMotion ? nil : AppAnimation.standard, value: error != nil)
            .animation(reduceMotion ? nil : AppAnimation.standard, value: mode.loadingProviders.contains(provider))
        }
        .accessibilityElement(children: .contain)
        .alert("新建播放列表", isPresented: Binding(get: { creatingFor == provider },
                                             set: { if !$0, creatingFor == provider { creatingFor = nil } })) {
            TextField("播放列表名称", text: $newPlaylistName)
            Button("创建") { createPlaylist(on: provider) }
            Button("取消", role: .cancel) { newPlaylistName = "" }
        } message: {
            Text(provider.name)
        }
    }

    private func createPlaylist(on provider: MusicProvider) {
        let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        newPlaylistName = ""
        guard !name.isEmpty else { return }
        Task {
            do {
                let createdID = try await MusicProviderContext.scope(provider) {
                    try await NeteaseAPI.createPlaylist(name: name, isPrivate: false)
                }
                if createdID != nil { AppHaptics.notification(.success) }
                ToastCenter.shared.show(String(localized: "已创建播放列表"))
                // The current platform's lists live on the account; the others on the aggregate.
                if provider == account.provider {
                    await account.refreshLibrary(force: true)
                } else {
                    await mode.refresh(force: true)
                }
            } catch is CancellationError {
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }
}

/// A platform's name opening its playlists, nudging its chevron on hover like `SectionHeader`.
private struct PlatformSectionHeader: View {
    let provider: MusicProvider
    let count: Int
    /// Nil where the platform cannot create playlists.
    var onCreate: (() -> Void)?
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.small) {
            Button(action: action) {
                HStack(alignment: .center, spacing: Theme.Spacing.small) {
                    PlatformMark(provider: provider, size: 20)
                    HStack(spacing: Theme.Spacing.tight) {
                        Text(provider.name)
                            .font(Theme.Typography.sectionTitle.weight(.semibold))
                            .foregroundStyle(.primary)
                        DisclosureChevron()
                            .offset(x: isHovering ? 2 : 0)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.headerPress)
            .scrollAwareHover { hovering in
                withAnimation(AppAnimation.quick) { isHovering = hovering }
            }
            .accessibilityLabel(provider.name)
            .accessibilityValue(String(localized: "\(count) 个播放列表"))
            Text("\(count)")
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Spacer()
            if let onCreate {
                Button(action: onCreate) {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .foregroundStyle(.secondary)
                .help("新建播放列表")
                .accessibilityLabel("新建播放列表")
            }
        }
        .aboveHorizontalScroller()
    }
}
#endif
