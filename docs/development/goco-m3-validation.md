# GoCo M3 验证记录

日期：2026-12-13。分支 `watch/offline-music`，基线 `f0ea78f`。

M3 的验收目标是「混合歌单与传表管线」：资料库、基础播放器、自建歌单、手表歌单详情，以及「AAC 默认转码 + 300×300 封面压缩」管线；平台歌与本地歌可混排，清单与音频可乱序到达，`assetHash` 对账生效，重复引用只占一份手表空间。本机没有可用的 `.env.local` 与已配对的 iPhone / Apple Watch，以下区分已在本机验证与仍阻塞的真机部分。

## 本轮范围与偏差

- **平台歌单成员本轮未接入**：GoCo 不登录平台账号，自建歌单成员全部来自本地导入文件；`GoCoPlaylistMember.provider` 与 `WatchPlaylistMember.provider` 字段已保留，平台歌单成员（负 id 之外的正 id 歌单）留给后续里程碑。因此清单协议的 `kind = .platform` 分支与混排模型已就位，但尚无平台账号来源填充它。
- **大歌单清单仍走 `transferUserInfo` / `applicationContext`**：单个信封上限 60 KB，`WatchPlaylistManifest` 按实际编码长度二分截断（文本越长，携带成员越少），`isTruncated` 标记；清单按 `transferFile` 整体传输（PLAN §5 提到的超大清单文件通道）留到 M4（M4 已补齐，见 [M4 验证记录](goco-m4-validation.md)）。
- **手表封面显示**：只覆盖离线曲目（随音频传输的 300×300 JPEG）；平台曲目继续用 CDN URL。

## 已在本机验证

| 项目 | 结果 |
| --- | --- |
| 单元测试 | `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：新增 `GoCoPlaylistAndManifestTests` 10 项与 `WatchTransferPreprocessorTests` 5 项全部通过；既有 `WatchSyncAndOfflineTests` 9 项回归通过 |
| 歌单模型 | 负 id 稳定递增、成员去重、版本仅在真实变化时递增（无变化移动/重复添加不升版）、改名/删除/重排均升版；索引重载保留，损坏索引隔离为 `playlists-unreadable-<stamp>.json` 后从空库启动 |
| 清单协议 | 480 成员上限下按编码长度自动收缩，`WatchWireEnvelope.maxPayloadBytes` 内可编解码往返；`placement`/`position` 保序；播放状态与封面 sidecar 元数据往返 |
| 手表入库顺序 | 清单先到：三位成员全部为占位、状态回报缺列表；中间一首音频后到即变可播，顺序保持；旧版本音频不满足清单里的新指纹；音频先到：清单落地后自动补上歌单标签并计为可播；旧版本清单不覆盖新版本，重放幂等 |
| 封面 sidecar | 随音频入库的封面存于 `artwork/` 并可从存储读出；后到封面按音频版本落位；版本不符的封面被忽略且不替换现有封面；换版本重传音频保留已有封面；损坏封面不阻断音频 |
| 转码管线 | 256 kbps 输出可播放 AAC、时长与源一致（约 3 秒）；128 kbps 体积小于 256 kbps；原件直传返回源文件且清理不删除源；1200×400 封面压成 300×300 JPEG 方图；损坏封面不影响音频；版本串 `a256-`/`a128-`/`p-` 前缀区分编码 |
| 模拟器构建与安装 | `GoCo` + `GoCoDebug` iOS 模拟器构建成功，安装到已启动的 iPhone 18 Pro 与 iPad Pro 13-inch（`com.iodevo.goco`）；`ComusicWatch` + `GoCoDebug` watchOS 模拟器构建成功并安装到 Apple Watch Ultra 4（`com.iodevo.goco.watchkitapp`）；另以 `ComusicIOS` + `Debug` 构建并安装 `com.iodevo.comusic.dev`。均未启动应用、未启动测试 Runner |
| 手表应用构建（真机架构） | `ComusicWatch` scheme + `Debug` + `generic/platform=watchOS`：BUILD SUCCEEDED |
| 单元测试全集 | `swift test`：1560 项、177 个 Suite；首轮 `PlaybackEngineSmoke` 在并行跑全部套件时超时失败，单独重跑该套件全部通过，判为与本次改动无关的负载超时 |

## 仍阻塞、需要真机确认

| 项目 | 状态与原因 |
| --- | --- |
| GoCo 真机与传表 | `com.iodevo.goco` 的 App ID / App Group 尚未在开发者账号开通，GoCo 描述文件无法生成；`transferFile` 也不在模拟器支持范围。需开通后才能在 iPhone + Apple Watch 上验证清单/音频乱序到达、回执与封面 sidecar |
| iPhone / iPad 部署 | 本工作树没有 `.env.local`，无法读取设备 UDID 与签名团队；未尝试安装，未改用其他证书 |
| AAC 转码真机耗时 | 转码在 iPhone 上执行（Apple Watch 平台没有导出 API）；长曲目的转码耗时与内存需在真机上测量，本机只验证了 3 秒样本 |
| 转码后的本地播放 | GoCo 手机上播放转码产物、锁屏/后台继续传输需真机确认 |

## 本阶段代码改动要点

- `Sources/ComusicMusicKit/Playlists/GoCoPlaylistStore.swift`（新）：`GoCoPlaylistMember` / `GoCoPlaylist` 模型与 JSON 快照存储；负 id 递增、成员去重、版本单调、原子写入、排除备份、损坏索引隔离。
- `Sources/ComusicMusicKit/Sync/WatchPlaylistContracts.swift`（新）：`WatchPlaylistMember` / `WatchPlaylistManifest` / `WatchPlaylistKind` / `WatchPlaylistStatus`；清单按编码长度自适应截断，`position` 保序。
- `Sources/ComusicMusicKit/Sync/WatchArtworkSidecar.swift`（新）：封面 sidecar 元数据（`watch_offline_artwork`），带音频版本以便版本对账。
- `WatchSharedContracts.swift`：信封新增 `playlistManifest` / `playlistStatus`；传输清单新增 `artworkName`；`WatchNetworkQualityPolicy` 新增 `transferEncoding`（AAC 256 / AAC 128 / 原件直传，缺省 AAC 256）。
- `WatchOfflineStorage.swift`：`watch_playlists` 表与版本化 `applyPlaylistManifest`（旧版本不覆盖、重放幂等、落地时给已存音频补歌单标签）；按成员指纹计算 `playlistReadiness` 并生成 `WatchPlaylistStatus`；`artwork/` 目录与 `saveArtwork`（版本不符忽略、换版本保留现有封面）。
- `WatchCompanionClient.swift`：接收 `playlistManifest` 后异步入库并让管理器回报状态；接收 `file` 时先识别封面 sidecar；`playlistStatus` 由手表上报，手机端忽略。
- `WatchOfflineManager.swift`：发布 `playlists`；清单落地、入库、删除、配额淘汰后回报歌单状态；封面 sidecar 落盘与查询。
- `WatchCompanionBridge.swift`：`playlistStatuses` / `sentPlaylistVersions`；`sendPlaylistManifest` 合并写入 `applicationContext`（不覆盖账号上下文），可达时 `sendMessage`、否则 `transferUserInfo`；`pushPlaylistToWatch` 发送清单并只传本地成员；`prepareTransfer` 接 `WatchTransferPreprocessor`，转码后删除原始下载，封面作为独立 `transferFile` 发送。
- `WatchTransferPreprocessor.swift`（新，iOS/macOS）：`AVAudioFile` + `AVAudioConverter` + AAC `AVAudioFile(forWriting:)`（256/128 kbps，44.1 kHz 回退）；ImageIO 缩略图 + 居中方形裁剪 + JPEG 0.7；1 小时后的临时产物清理。
- 手表界面：`WatchGoCoPlaylistViews.swift`（新）歌单目录与详情，按发送顺序显示全部成员，未传成员保留位置并标「未传」，播放只从已存成员开始；`WatchLibraryDestination.goCoPlaylist(s)`；资料库入口「手表歌单」。
- 手表播放：`playOfflinePlaylist(playlistID:startingAt:)` 按清单顺序取可播成员；`WatchPlaybackCoordinator` 优先读取 `WatchOfflineManager.artworkFileURL` 的 300×300 封面（离线时也能显示），再回退 CDN。
- iPhone 界面：`GoCoPlaylistViews.swift`（新）歌单列表（「已在手表 N/M」来自手表回报，而非手机猜测）、新建/重命名/删除、详情内添加/拖拽/移除成员、「传到手表」；主页资料库卡片新增「歌单」入口。
- `WatchSyncSettingsView.swift`：新增「传表音频格式」选择（AAC 256 kbps 默认 / AAC 128 kbps / 原件直传）。
