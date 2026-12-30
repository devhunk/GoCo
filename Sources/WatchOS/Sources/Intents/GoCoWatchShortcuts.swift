#if !GOCO_WATCH_WIDGET_EXTENSION
import AppIntents
import Foundation

/// Exposes GoCo Watch actions to Siri, the Shortcuts app, and the Apple Watch Ultra Action Button.
///
/// Only compiled into the main `GoCoWatch` app target (Apple requires a single `AppShortcutsProvider`
/// per app bundle, not duplicated in the widget extension).
struct GoCoWatchShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor = .pink

    @AppShortcutsBuilder
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayDailyMixIntent(),
            phrases: [
                "在 \(.applicationName) 播放每日推荐",
                "用 \(.applicationName) 听每日推荐",
                "打开 \(.applicationName) 每日推荐",
                "Play Daily Mix on \(.applicationName)",
                "Play daily recommendations with \(.applicationName)",
            ],
            shortTitle: "每日推荐",
            systemImageName: "sparkles"
        )

        AppShortcut(
            intent: PlayPersonalFMIntent(),
            phrases: [
                "在 \(.applicationName) 播放私人漫游",
                "用 \(.applicationName) 听私人漫游",
                "打开 \(.applicationName) 私人电台",
                "Play Personal FM on \(.applicationName)",
                "Start Personal FM with \(.applicationName)",
            ],
            shortTitle: "私人漫游",
            systemImageName: "dot.radiowaves.left.and.right"
        )

        AppShortcut(
            intent: PlayOfflineFavoritesIntent(),
            phrases: [
                "在 \(.applicationName) 播放离线音乐",
                "用 \(.applicationName) 听已下载音乐",
                "在 \(.applicationName) 播放已下载音乐",
                "Play offline music on \(.applicationName)",
                "Play offline favorites with \(.applicationName)",
            ],
            shortTitle: "已下载",
            systemImageName: "arrow.down.circle.fill"
        )

        AppShortcut(
            intent: ToggleWatchPlaybackIntent(),
            phrases: [
                "在 \(.applicationName) 播放或暂停",
                "切换 \(.applicationName) 播放状态",
                "Play or pause \(.applicationName)",
                "Toggle playback in \(.applicationName)",
            ],
            shortTitle: "播放或暂停",
            systemImageName: "playpause.fill"
        )

        AppShortcut(
            intent: NextTrackIntent(),
            phrases: [
                "在 \(.applicationName) 播放下一首",
                "用 \(.applicationName) 切下一首歌",
                "Next track on \(.applicationName)",
                "Skip song in \(.applicationName)",
            ],
            shortTitle: "下一首",
            systemImageName: "forward.fill"
        )

        AppShortcut(
            intent: PreviousTrackIntent(),
            phrases: [
                "在 \(.applicationName) 播放上一首",
                "Previous track on \(.applicationName)",
            ],
            shortTitle: "上一首",
            systemImageName: "backward.fill"
        )

        AppShortcut(
            intent: ToggleFavoriteIntent(),
            phrases: [
                "在 \(.applicationName) 喜爱当前歌曲",
                "在 \(.applicationName) 将这首歌设为喜爱",
                "Favorite current song on \(.applicationName)",
                "Like this song in \(.applicationName)",
            ],
            shortTitle: "喜爱当前歌曲",
            systemImageName: "heart.fill"
        )
    }
}
#endif
