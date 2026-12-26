#if os(iOS)
import SwiftUI

/// Hosts `PlaybackSourcePicker` (音源优选) at the window root so menus that
/// cannot hold a sheet presentation can still open it.
@MainActor
final class MeteredDownloadCenter: ObservableObject {
    static let shared = MeteredDownloadCenter()

    /// 音源优选 for the song that is playing.
    @Published var playbackSourceRequest: DownloadSourceRequest?

    private init() {}
}

struct MeteredDownloadAlert: ViewModifier {
    @ObservedObject var center = MeteredDownloadCenter.shared
    var enabled = true

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { enabled ? center.playbackSourceRequest : nil }, set: {
                if enabled, $0 == nil { center.playbackSourceRequest = nil }
            })) { request in
                PlaybackSourcePicker(track: request.track)
                    .environmentObject(PlayerService.shared)
            }
    }
}
#endif
