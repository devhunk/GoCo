#if os(iOS)
import GoCoMusicKit
import SwiftUI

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
            Rectangle().fill(.quaternary.opacity(0.5))
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.quaternary)
        }
    }

    static func loadLocal(_ url: URL) async -> UIImage? {
        await Task.detached(priority: .utility) {
            UIImage(contentsOfFile: url.path)
        }.value
    }
}

struct GoCoTrackCard: View {
    let song: GoCoPickerTrack
    let isSelected: Bool
    let toggle: () -> Void
    let play: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            Button(action: toggle) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { GoCoCover(url: song.artworkURL) }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.cover, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.Radius.cover, style: .continuous)
                            .strokeBorder(isSelected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary.opacity(0.08)),
                                          lineWidth: isSelected ? 2.5 : 0.5)
                    }
                    .overlay(alignment: .topTrailing) { selectionMark }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.interactiveCard)
            .accessibilityLabel("\(song.track.name)，\(song.track.artistNames)")
            .accessibilityHint(isSelected ? "从待传歌曲移除" : "添加到待传歌曲")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            HStack(alignment: .center, spacing: Theme.Spacing.tight) {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text(song.track.name)
                        .font(Theme.Typography.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(song.track.artistNames.isEmpty
                         ? song.sourceName
                         : "\(song.track.artistNames) · \(song.sourceName)")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)

                Button(action: play) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Theme.accent, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("播放\(song.track.name)")
            }
        }
    }

    private var selectionMark: some View {
        Group {
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Theme.accent, in: Circle())
            } else {
                Circle()
                    .strokeBorder(.white.opacity(0.9), lineWidth: 2)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(.black.opacity(0.1)))
            }
        }
        .padding(Theme.Spacing.small)
        .accessibilityHidden(true)
    }
}

struct GoCoTrackRow: View {
    let song: GoCoPickerTrack
    let isSelected: Bool
    let toggle: () -> Void
    let play: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.control) {
            Button(action: toggle) {
                HStack(spacing: Theme.Spacing.control) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(isSelected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)

                    GoCoCover(url: song.artworkURL)
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
                                .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                        }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.track.name)
                            .font(Theme.Typography.trackTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(song.track.artistNames.isEmpty
                             ? song.sourceName
                             : "\(song.track.artistNames) · \(song.sourceName)")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(song.track.name)，\(song.track.artistNames)")
            .accessibilityHint(isSelected ? "从待传歌曲移除" : "添加到待传歌曲")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Button(action: play) {
                Image(systemName: "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 32, height: 32)
                    .background(Theme.accent.opacity(0.12), in: Circle())
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("播放\(song.track.name)")
        }
        .padding(.horizontal, Theme.Spacing.control)
        .padding(.vertical, Theme.Spacing.small)
        .background(isSelected ? Theme.accent.opacity(0.06) : Color.clear)
    }
}

struct GoCoRecentTrackCard: View {
    let song: GoCoPickerTrack
    let isSelected: Bool
    let toggle: () -> Void
    let play: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.tight + 2) {
            ZStack(alignment: .bottomTrailing) {
                Button(action: toggle) {
                    GoCoCover(url: song.artworkURL)
                        .frame(width: 120, height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous)
                                .strokeBorder(isSelected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary.opacity(0.08)),
                                              lineWidth: isSelected ? 2 : 0.5)
                        }
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(isSelected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.white.opacity(0.9)))
                                .background(Circle().fill(isSelected ? .white : .black.opacity(0.25)).padding(2))
                                .padding(6)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.interactiveCard)
                .accessibilityLabel("\(song.track.name)，\(song.track.artistNames)")
                .accessibilityHint(isSelected ? "从待传歌曲移除" : "添加到待传歌曲")
                .accessibilityAddTraits(isSelected ? .isSelected : [])

                Button(action: play) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Theme.accent, in: Circle())
                        .padding(6)
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("播放\(song.track.name)")
            }

            Text(song.track.name)
                .font(Theme.Typography.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)

            Text(song.track.artistNames.isEmpty ? song.sourceName : song.track.artistNames)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 120, alignment: .leading)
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
        .font(Theme.Typography.caption.weight(.semibold))
        .buttonStyle(.pressable)
        .foregroundStyle(Theme.accent)
        .disabled(loading)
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
                .foregroundStyle(active ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(title)
    }
}
#endif
