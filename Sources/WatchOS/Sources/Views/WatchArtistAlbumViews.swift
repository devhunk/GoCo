import GoCoMusicKit
import SwiftUI

// MARK: - Artists Directory ("艺人")

struct WatchArtistsDirectoryView: View {
    @EnvironmentObject private var catalog: WatchMusicCatalogService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var artists: [WatchLibraryArtist] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var refreshNonce = 0

    var body: some View {
        List {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
                    .accessibilityLabel("正在载入艺人")
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
                Button("重试") { refreshNonce += 1 }
            } else if artists.isEmpty {
                Text("还没有关注的艺人")
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            } else {
                ForEach(artists) { artist in
                    NavigationLink(value: WatchLibraryDestination.artist(id: artist.id, name: artist.name)) {
                        WatchArtistSummaryRow(artist: artist)
                    }
                }
            }
        }
        .watchLibraryBackground()
        .navigationTitle("艺人")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .task(id: refreshNonce) {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                isLoading = true
                errorMessage = nil
            }
            defer {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    isLoading = false
                }
            }

            let loaded = await catalog.fetchFollowedArtists()
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                artists = loaded
            }
            if loaded.isEmpty, catalog.signedInProviders.isEmpty {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    errorMessage = WatchCatalogError.signInRequired.localizedDescription
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isLoading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: artists)
    }
}

private struct WatchArtistSummaryRow: View {
    let artist: WatchLibraryArtist

    var body: some View {
        HStack(spacing: 9) {
            WatchArtworkView(urlString: artist.coverURL, size: 38, cornerRadiusRatio: 0.5)

            VStack(alignment: .leading, spacing: 2) {
                Text(artist.name)
                    .font(.headline)
                    .lineLimit(1)
                    .foregroundStyle(WatchTheme.primaryText)
                Text(artist.provider.name)
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(artist.name)，\(artist.provider.name)")
        .accessibilityHint("轻点查看艺人详情")
    }
}

// MARK: - Albums Directory ("专辑")

struct WatchAlbumsDirectoryView: View {
    @EnvironmentObject private var catalog: WatchMusicCatalogService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var albums: [WatchLibraryAlbum] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var refreshNonce = 0

    var body: some View {
        List {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
                    .accessibilityLabel("正在载入专辑")
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
                Button("重试") { refreshNonce += 1 }
            } else if albums.isEmpty {
                Text("还没有收藏的专辑")
                    .font(.footnote)
                    .foregroundStyle(WatchTheme.secondaryText)
                    .transition(.opacity)
            } else {
                ForEach(albums) { album in
                    NavigationLink(value: WatchLibraryDestination.album(id: album.id, name: album.name)) {
                        WatchAlbumArtworkRow(
                            name: album.name,
                            subtitle: album.artistName.isEmpty ? album.provider.name : album.artistName,
                            coverURL: album.coverURL
                        )
                    }
                }
            }
        }
        .watchLibraryBackground()
        .navigationTitle("专辑")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .task(id: refreshNonce) {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                isLoading = true
                errorMessage = nil
            }
            defer {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    isLoading = false
                }
            }

            let loaded = await catalog.fetchCollectedAlbums()
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                albums = loaded
            }
            if loaded.isEmpty, catalog.signedInProviders.isEmpty {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    errorMessage = WatchCatalogError.signInRequired.localizedDescription
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isLoading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: albums)
    }
}

private struct WatchAlbumArtworkRow: View {
    let name: String
    let subtitle: String
    let coverURL: String?

    var body: some View {
        HStack(spacing: 9) {
            WatchArtworkView(urlString: coverURL, size: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.headline)
                    .lineLimit(1)
                    .foregroundStyle(WatchTheme.primaryText)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.secondaryText)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(subtitle.isEmpty ? name : "\(name)，\(subtitle)")
        .accessibilityHint("轻点查看专辑详情")
    }
}

// MARK: - Shared Header Buttons

private struct WatchDetailPlayButtons: View {
    let tracks: [Track]
    let play: (Int, Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button {
                play(0, false)
            } label: {
                Label("播放", systemImage: "play.fill")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .accessibilityLabel("播放全部 \(tracks.count) 首歌曲")

            Button {
                play(Int.random(in: 0..<tracks.count), true)
            } label: {
                Label("随机", systemImage: "shuffle")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .accessibilityLabel("随机播放 \(tracks.count) 首歌曲")
        }
    }
}

// MARK: - Artist Detail

struct WatchArtistDetailView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var catalog: WatchMusicCatalogService
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var router: WatchNavigationRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let artistID: Int
    let artistName: String

    @State private var artist: ArtistSummary?
    @State private var tracks: [Track] = []
    @State private var albums: [AlbumSummary] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var refreshNonce = 0
    @State private var hapticTrigger = 0

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    WatchArtworkView(urlString: artist?.picUrl, size: 68, cornerRadiusRatio: 0.5)

                    Text(artist?.name ?? artistName)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .foregroundStyle(WatchTheme.primaryText)

                    if !tracks.isEmpty {
                        WatchDetailPlayButtons(tracks: tracks) { index, shuffled in
                            play(startingAt: index, shuffled: shuffled)
                        }
                        .padding(.top, 2)
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: tracks.isEmpty)
            }

            Section("歌曲") {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("正在载入歌曲")
                } else if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.secondaryText)
                    Button("重试") { refreshNonce += 1 }
                } else if tracks.isEmpty {
                    Text("没有可播放的歌曲")
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.secondaryText)
                } else {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        trackRow(track, at: index)
                    }
                }
            }

            if !albums.isEmpty {
                Section("专辑") {
                    ForEach(albums) { album in
                        NavigationLink(value: WatchLibraryDestination.album(id: album.id, name: album.name)) {
                        WatchAlbumArtworkRow(
                            name: album.name,
                            subtitle: album.artistName,
                            coverURL: album.picUrl
                        )
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .watchLibraryBackground()
        .navigationTitle(artistName)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isLoading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: tracks.isEmpty)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: albums.isEmpty)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
        .task(id: "\(artistID)|\(refreshNonce)") {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                isLoading = true
                errorMessage = nil
            }
            defer {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    isLoading = false
                }
            }
            do {
                let response = try await catalog.fetchArtistDetail(id: artistID)
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    artist = response.artist
                    tracks = response.hotSongs
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    errorMessage = error.localizedDescription
                }
            }
            // The artist album list is optional: a platform without it still
            // shows the songs above.
            if let loaded = try? await catalog.fetchArtistAlbums(id: artistID) {
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    albums = loaded
                }
            }
        }
    }

    private func play(startingAt index: Int, shuffled: Bool) {
        guard !tracks.isEmpty else { return }
        hapticTrigger += 1
        coordinator.setShuffle(shuffled)
        coordinator.play(tracks, startingAt: index, source: .artist(artistID))
        router.openNowPlaying(subPage: .controls)
    }

    @ViewBuilder
    private func trackRow(_ track: Track, at index: Int) -> some View {
        Button {
            play(startingAt: index, shuffled: false)
        } label: {
            WatchTrackRowView(
                track: track,
                isCurrent: coordinator.currentTrack?.id == track.id,
                showsProvider: true,
                isOffline: offlineManager.isOffline(track),
                downloadProgress: offlineManager.activeDownloads[track.id]
            )
        }
        .watchTrackOfflineActions(
            track: track,
            isOffline: offlineManager.isOffline(track),
            onDownload: { Task { await WatchOfflineDownloadCoordinator.shared.downloadTrack(track) } },
            onRemove: { Task { await offlineManager.removeTrack(trackID: track.id) } }
        )
    }
}

// MARK: - Album Detail

struct WatchAlbumDetailView: View {
    @EnvironmentObject private var coordinator: WatchPlaybackCoordinator
    @EnvironmentObject private var catalog: WatchMusicCatalogService
    @EnvironmentObject private var offlineManager: WatchOfflineManager
    @EnvironmentObject private var router: WatchNavigationRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let albumID: Int
    let albumName: String

    @State private var album: AlbumDetail?
    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var refreshNonce = 0
    @State private var hapticTrigger = 0

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    WatchArtworkView(urlString: album?.picUrl, size: 68)

                    VStack(spacing: 2) {
                        Text(album?.name ?? albumName)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .foregroundStyle(WatchTheme.primaryText)

                        if let artistName = album?.artist?.name, !artistName.isEmpty {
                            Text(artistName)
                                .font(.caption2)
                                .foregroundStyle(WatchTheme.secondaryText)
                                .lineLimit(1)
                        }
                    }

                    if !tracks.isEmpty {
                        WatchDetailPlayButtons(tracks: tracks) { index, shuffled in
                            play(startingAt: index, shuffled: shuffled)
                        }
                        .padding(.top, 2)
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: tracks.isEmpty)
            }

            Section("歌曲") {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("正在载入歌曲")
                } else if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.secondaryText)
                    Button("重试") { refreshNonce += 1 }
                } else if tracks.isEmpty {
                    Text("专辑里没有歌曲")
                        .font(.footnote)
                        .foregroundStyle(WatchTheme.secondaryText)
                } else {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        trackRow(track, at: index)
                    }
                }
            }
        }
        .watchLibraryBackground()
        .navigationTitle(albumName)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isLoading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: tracks.isEmpty)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                WatchNowPlayingToolbarButton()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
        .task(id: "\(albumID)|\(refreshNonce)") {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                isLoading = true
                errorMessage = nil
            }
            defer {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    isLoading = false
                }
            }
            do {
                let response = try await catalog.fetchAlbumDetail(id: albumID)
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    album = response.album
                    tracks = response.songs
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func play(startingAt index: Int, shuffled: Bool) {
        guard !tracks.isEmpty else { return }
        hapticTrigger += 1
        coordinator.setShuffle(shuffled)
        coordinator.play(tracks, startingAt: index, source: .album(albumID))
        router.openNowPlaying(subPage: .controls)
    }

    @ViewBuilder
    private func trackRow(_ track: Track, at index: Int) -> some View {
        Button {
            play(startingAt: index, shuffled: false)
        } label: {
            WatchTrackRowView(
                track: track,
                isCurrent: coordinator.currentTrack?.id == track.id,
                showsProvider: true,
                isOffline: offlineManager.isOffline(track),
                downloadProgress: offlineManager.activeDownloads[track.id]
            )
        }
        .watchTrackOfflineActions(
            track: track,
            isOffline: offlineManager.isOffline(track),
            onDownload: { Task { await WatchOfflineDownloadCoordinator.shared.downloadTrack(track) } },
            onRemove: { Task { await offlineManager.removeTrack(trackID: track.id) } }
        )
    }
}
