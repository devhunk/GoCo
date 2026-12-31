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
            ImageCache.decodeLocalFile(url, maxPixelSize: 384)
        }.value
    }
}
#endif
