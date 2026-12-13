import ComusicMusicKit
import SwiftUI

struct PlaybackLifecycle: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            // The folder-based iCloud Drive sync belongs to Comusic; GoCo's
            // first version keeps accounts and files local until its own
            // repository format is designed.
            .task {
                guard !ComusicIdentity.isGoCo else { return }
                await SyncService.shared.start()
            }
            #if os(macOS)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { PlayerService.shared.refreshPlaybackPresentation() }
                PlayerService.shared.checkpointPlayback()
                Task { await SyncService.shared.setForeground(phase == .active) }
            }
            #else
            .onChange(of: scenePhase) { phase in
                if phase == .active { PlayerService.shared.refreshPlaybackPresentation() }
                PlayerService.shared.checkpointPlayback()
                Task { await SyncService.shared.setForeground(phase == .active) }
            }
            #endif
    }
}
