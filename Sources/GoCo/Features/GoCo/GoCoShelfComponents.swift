#if os(iOS)
import GoCoMusicKit
import SwiftUI

enum GoCoShelfStyle {
    static let background = Color(red: 0.065, green: 0.066, blue: 0.071)
    static let surface = Color(red: 0.12, green: 0.12, blue: 0.13)
    static let ink = Color(red: 0.96, green: 0.94, blue: 0.90)
    static let muted = Color(red: 0.67, green: 0.65, blue: 0.63)
    static let accent = Color(red: 0.90, green: 0.99, blue: 0.55)
}

struct GoCoCover: View {
    let url: URL?
    var symbol = "music.note"
    @State private var localImage: UIImage?
    @State private var loadedURL: URL?

    var body: some View {
        GeometryReader { _ in
            if let url, url.isFileURL {
                ZStack {
                    placeholder
                    if loadedURL == url, let localImage {
                        Image(uiImage: localImage)
                            .resizable()
                            .scaledToFill()
                    }
                }
                .task(id: url) {
                    let image = await Self.loadLocal(url)
                    guard !Task.isCancelled else { return }
                    localImage = image
                    loadedURL = url
                }
            } else {
                CachedAsyncImage(url: url, animated: false) { placeholder }
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            GoCoShelfStyle.surface
            Circle()
                .strokeBorder(GoCoShelfStyle.muted.opacity(0.12), lineWidth: 1)
                .padding(.all, 4)
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(GoCoShelfStyle.muted)
        }
    }

    static func loadLocal(_ url: URL) async -> UIImage? {
        await Task.detached(priority: .utility) {
            UIImage(contentsOfFile: url.path)
        }.value
    }
}

struct GoCoArtworkWash: View {
    let url: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tint = ArtworkColors.fallback.secondary

    var body: some View {
        LinearGradient(colors: [tint, GoCoShelfStyle.background, GoCoShelfStyle.background],
                       startPoint: .topLeading, endPoint: .bottom)
            .task(id: url) {
                let image: UIImage?
                if let url {
                    if url.isFileURL {
                        image = await GoCoCover.loadLocal(url)
                    } else {
                        image = await ImageCache.shared.image(for: url)
                    }
                } else {
                    image = nil
                }
                guard !Task.isCancelled else { return }
                let color = image.flatMap { image in
                    url.map { ArtworkPalette.extract(from: image, cacheKey: $0.absoluteString).secondary }
                } ?? ArtworkColors.fallback.secondary
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { tint = color }
            }
    }
}

struct GoCoTrackCard: View {
    let song: GoCoPickerTrack
    let isSelected: Bool
    let toggle: () -> Void
    let play: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button(action: toggle) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { GoCoCover(url: song.artworkURL) }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(isSelected ? GoCoShelfStyle.accent : .clear, lineWidth: 2)
                    }
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: isSelected ? "checkmark" : "circle")
                            .font(.system(size: isSelected ? 13 : 15, weight: .bold))
                            .foregroundStyle(isSelected ? GoCoShelfStyle.background : GoCoShelfStyle.ink)
                            .frame(width: 32, height: 32)
                            .background(isSelected ? GoCoShelfStyle.accent : .black.opacity(0.68), in: Circle())
                            .padding(8)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(song.track.name)，\(song.track.artistNames)")
            .accessibilityHint(isSelected ? "从待传歌曲移除" : "添加到待传歌曲")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            HStack(alignment: .center, spacing: 4) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.track.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(GoCoShelfStyle.ink)
                        .lineLimit(2)
                    Text(song.track.artistNames.isEmpty
                         ? song.sourceName
                         : "\(song.track.artistNames) · \(song.sourceName)")
                        .font(.caption)
                        .foregroundStyle(GoCoShelfStyle.muted)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)

                Button(action: play) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(GoCoShelfStyle.ink)
                        .frame(width: 44, height: 44)
                        .background(GoCoShelfStyle.surface, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放\(song.track.name)")
            }
        }
    }
}

struct GoCoLoadMoreButton: View {
    let load: () async -> Void
    @State private var loading = false

    var body: some View {
        Button {
            loading = true
            Task {
                await load()
                loading = false
            }
        } label: {
            if loading {
                ProgressView().frame(minHeight: 44)
            } else {
                Text("加载更多").frame(minHeight: 44)
            }
        }
        .font(.footnote.weight(.semibold))
        .buttonStyle(.plain)
        .foregroundStyle(GoCoShelfStyle.accent)
        .disabled(loading)
    }
}

@MainActor
struct GoCoCompactPlayer: View {
    let openNowPlaying: () -> Void
    @ObservedObject private var player = PlayerService.shared
    @State private var resolvedLocalArtworkURL: URL?

    private func artworkURL(for track: Track) -> URL? {
        if track.isGoCoLocal {
            return resolvedLocalArtworkURL
        }
        return track.album.picUrl.flatMap(URL.init(string:))
    }

    var body: some View {
        if let track = player.currentTrack {
            HStack(spacing: 1) {
                Button(action: openNowPlaying) {
                    HStack(spacing: 9) {
                        GoCoCover(url: artworkURL(for: track))
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .task(id: track.id) {
                                if track.isGoCoLocal,
                                   let record = await LocalTrackLibrary.shared.record(for: track.id) {
                                    resolvedLocalArtworkURL = record.artworkURL(in: LocalTrackLibrary.shared.directory)
                                } else {
                                    resolvedLocalArtworkURL = nil
                                }
                            }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(player.isTrial ? "音源仅提供试听" : track.artistNames)
                                .font(.caption)
                                .foregroundStyle(GoCoShelfStyle.muted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("正在播放\(track.name)，打开播放页")

                if player.isBuffering {
                    ProgressView().frame(width: 44, height: 44)
                        .accessibilityLabel("正在缓冲")
                } else {
                    GoCoPlayerButton(symbol: player.isPlaying ? "pause.fill" : "play.fill",
                                     title: player.isPlaying ? "暂停" : "播放") {
                        player.togglePlayPause()
                    }
                }

                GoCoPlayerButton(symbol: "forward.end.fill", title: "下一首") { player.next() }
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .padding(.vertical, 3)
            .foregroundStyle(GoCoShelfStyle.ink)
            .background(GoCoShelfStyle.surface, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct GoCoPlayerButton: View {
    let symbol: String
    let title: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 44)
                .foregroundStyle(active ? GoCoShelfStyle.accent : GoCoShelfStyle.ink)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
#endif
