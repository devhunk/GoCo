#if os(iOS)
import AppIntents
import Foundation
#if !GOCO_IOS_WIDGET_EXTENSION
import GoCoCore
#endif

/// Toggles play/pause in the iOS host app's audio process from Lock Screen, Dynamic Island,
/// or a watchOS 11+ Smart Stack mirrored Live Activity without launching foreground UI.
@available(iOS 17.0, *)
struct ToggleIOSPlaybackIntent: AudioPlaybackIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "播放或暂停"
    static var description = IntentDescription("在后台切换 GoCo 播放或暂停状态。")
    static var openAppWhenRun: Bool = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !GOCO_IOS_WIDGET_EXTENSION
        PlaybackLiveActivityController.shared.togglePlayPause()
        #endif
        return .result()
    }
}

/// Skips to the next track in the iOS host app's audio process.
@available(iOS 17.0, *)
struct NextIOSTrackIntent: AudioPlaybackIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "下一首"
    static var description = IntentDescription("切换到播放队列中的下一首歌曲。")
    static var openAppWhenRun: Bool = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !GOCO_IOS_WIDGET_EXTENSION
        PlaybackLiveActivityController.shared.nextTrack()
        #endif
        return .result()
    }
}

/// Returns to the previous track in the iOS host app's audio process.
@available(iOS 17.0, *)
struct PreviousIOSTrackIntent: AudioPlaybackIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "上一首"
    static var description = IntentDescription("切换到播放队列中的上一首歌曲。")
    static var openAppWhenRun: Bool = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !GOCO_IOS_WIDGET_EXTENSION
        PlaybackLiveActivityController.shared.previousTrack()
        #endif
        return .result()
    }
}

/// Toggles favorite status for the currently playing track from a Live Activity button.
@available(iOS 17.0, *)
struct ToggleIOSFavoriteIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "喜爱当前歌曲"
    static var description = IntentDescription("将当前播放歌曲设为喜爱或取消喜爱。")
    static var openAppWhenRun: Bool = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !GOCO_IOS_WIDGET_EXTENSION
        await PlaybackLiveActivityController.shared.toggleFavorite()
        #endif
        return .result()
    }
}
#endif
