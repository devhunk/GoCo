# GoCo M4 验证记录

日期：2026-12-13。分支 `watch/offline-music`，基线 `646994c`。

M4 的验收目标是「跟随更新与故障恢复」：平台歌单增删调序（前台／手动为主，后台 Best-Effort）、持久化任务队列、`outstandingFileTransfers` 去重取消、容量预检、冷启动全量 GC、传输进度条与歌单优先队列；手表冷启动可恢复 10–15 秒级断点进度，手机首页能解释每一首未就绪的原因。本机没有可用的 `.env.local`，没有已配对的 iPhone / Apple Watch，所以「传表」相关的真机部分仍阻塞，下面区分已在本机验证与手表端需要真机确认的部分。

## 本轮范围与偏差

- **平台歌单的增删调序只覆盖 GoCo 自建歌单**：GoCo 不登录平台账号，跟随平台歌单（订阅列表变化）没有数据来源。`GoCoPlaylistStore` 的编辑 API（添加／移除／拖拽重排）都会升版本并把变更排进「脏歌单」集合，前台随编辑立即下发，后台/冷启动由 `syncDirtyPlaylists` 补发（Best-Effort）。平台账号接入后可以在同一入口上叠数据源。
- **`isPinned: true` 仍是所有音频的传表默认**：M3 起的传表清单固定 `isPinned: true`，因此手表「清理未固定缓存」（`clearUnpinned()`）只会清掉手表本地下载而不会清掉 iPhone 传来的音频。M4 的「空间不足 → 清理手表」因此改为：先把断点曲目固定住，再清未固定项；断点曲目在清理后保持固定（`resumePins`），后续 15 秒一次的 checkpoint 写入会把新队列曲目一并固定。这是对计划的已知偏差：清理回收量在只有传表音频时接近零，需要在 M5 真机上观察是否还需要另开「释放传表音频」入口（记录在此，不在本轮实现）。
   - 实现细节：`WatchOfflineManager.runCleanupRequest` 读取 checkpoint（本 launch 恢复的，或磁盘上最近一次写入的）→ `pinResumeTracks`（只对新曲目 `setPinned(true)`）→ `clearUnpinned()`。重复清理不会清掉上一次保护的文件；checkpoint 之后新增的队列曲目会在 `saveCloudCheckpoint` 里继续加入固定集合。
- **断点恢复是「本地文件」而非「云」**：GoCo 关闭云同步，`WatchPlaybackCoordinator` 把 checkpoint 写到 `Application Support/<namespace>/WatchOffline/playback-checkpoint.json`（原子写、排除备份），冷启动优先读它；`CloudSyncEngine` 开启时仍走原来的云的路径。恢复前提是 checkpoint 的当前曲目仍在手表离线库中，否则不显示「继续播放」。
- **进度条是分段轮询，不是逐字节**：`WCSessionFileTransfer.progress` 的 KVO 在 iOS 17 起可用、iOS 16 上系统可能不回调，界面在无进度时显示「等待手表确认」而不是卡在 0%。

## 已在本机验证

| 项目 | 结果 |
| --- | --- |
| 单元测试（M4 新增套件） | `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter WatchTransferQueueAndSweepTests`：15 项全部通过 |
| 单元测试全集 | `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：1575 项、178 个 Suite 全部通过（380 秒），退出码 0 |
| 任务队列 | 同一 trackID 只留一个任务（后到者覆盖前者的优先级/版本，不重复传文件）；按优先级（后台 0 < 歌单 1 < 置顶歌单 2 < 用户点选 3）再按入队时间排序；快照 JSON 往返后任务、失败原因、排队时间都还在，重启不丢 |
| 失败重试 | 失败任务留在快照里可解释；重试按原优先级归队；`insufficientSpace` 只在手表回报新 inventory（空间变化）后自动重试，不在清理请求发出前空转 |
| 容量预检 | `WatchCapacityPrecheck` 预留 64 MB 守备区，并把已排队 + 在途字节按 trackID 去重后计入，不重复计算同一首；超限曲目单独列出而不是一律拒绝 |
| 清单文件通道 | 超过 48 KB 的清单走 `transferFile` + `WatchPlaylistFileEnvelope`；`WatchPlaylistFileEnvelope` 单元测试确认「整体传输后再解码」与「线上截断前缀」不同，长清单不丢尾部成员 |
| 冷启动 GC | `collectOrphans` 三段式：删掉没文件的记录；把清单成员 / checkpoint / 本次已导入的孤儿文件认领为记录（负 ID 文件名也能正确解析并保留符号）；其余无主文件、封面、歌词、staging 残留全部回收。新增 `sweepKeepsCheckpointOnly()` 覆盖「只有 checkpoint 认识的文件被认领而不是删掉」 |
| 去重取消 | `cancelStaleOutstandingTransfers` 取消「版本已确认」与「已被新版本取代」两类系统在途传输；`transferTrackBatch` 在队列变更后再查一次任务仍在队列 / 在途 / 已发出版本，避免把已取消或已被覆盖的曲目重发一次 |
| 歌单删除 | 手机端删歌单会同时 (a) 取消该歌单名下的排队音频（仍被其他歌单或已确认存储的曲目除外），(b) 发 `playlistDeletion`；手表端去掉成员标签并回报最新状态，音频留给 GC / 配额回收，不会在播放中被拽走 |
| 歌单版本对账 | 脏歌单只在版本真的变了才重发；`lastAppliedPlaylistVersions` 与手表 `playlistStatus` 对齐后清脏标记；已在途的同一版本不重复下发（`handedOffPlaylistVersions`） |
| 首页逐首解释 | `GoCoLibrary` 的「传输与未就绪原因」覆盖排队/在途/等待确认/失败/空间不足/未传/不在本机等全部状态，每条给出下一步操作（重试／清理手表／检查连接）；已就绪的折叠为计数。列入范围的只有已交给手表的曲目和已交出歌单的成员（含重启后从持久化的手表状态恢复），未交出的歌单不会把整张单列成「未传」 |
| 构建 | `GoCo` scheme + `GoCoDebug`：iOS 模拟器 BUILD SUCCEEDED；`ComusicWatch` + `GoCoDebug`：watchOS 模拟器 BUILD SUCCEEDED；`swift build --target ComusicMusicKit` 成功 |
| 模拟器安装 | 覆盖安装到已启动的 iPhone 18 Pro（`B48B9A7A-…`）与 Apple Watch Ultra 4（`38AFF9F3-…`）；未启动应用、未启动测试 Runner |

## 仍阻塞、需要真机确认

| 项目 | 状态与原因 |
| --- | --- |
| iPhone / iPad / Apple Watch 安装 | 本工作树没有 `.env.local`，读不到设备 UDID 与签名团队；未尝试安装，未改用其他证书。GoCo 的 `.dev2` 描述文件也需要开发者账号侧的设备注册 |
| `transferFile` 与真实进度 | Apple 明确说明模拟器不支持 `transferFile`；进度回调、`outstandingFileTransfers` 的取消时机、后台传输打断恢复都要在配对的 iPhone + Watch 上验证 |
| 冷启动 10–15 秒断点 | checkpoint 写入节奏（`<15 秒` 跳过）与冷启动恢复耗时要在真机测；杀进程后读取本地 checkpoint 是否发生在首帧之前也需要在 Watch 上确认 |
| 清理手表的实际回收量 | 见上方 `isPinned` 偏差：只有传表音频时，清理未固定项几乎不回收空间。真机观察后再决定是否加「释放已传音频」入口 |
| 平台歌单跟随 | 无平台账号，暂无数据源；接入后在真机上验证增删调序的后台 Best-Effort 路径 |

## 本阶段代码改动要点

- `Sources/ComusicMusicKit/Sync/WatchTransferQueue.swift`（新）：`WatchTrackReadinessReason` / `WatchTrackReadiness`（每条未就绪原因的文案、图标、下一步）、`WatchPendingTransfer`（持久化任务 + 优先级 + 版本 + 失败原因）、`WatchTransferTaskSnapshot`（原子快照）、`WatchCapacityPrecheck`（64 MB 守备区 + 去重后的在途字节）、`pendingBytes(tasks:inFlight:excluding:)`。
- `Sources/ComusicMusicKit/Sync/WatchPlaylistFileEnvelope.swift`（新）：大清单的文件信封（`playlistID` / `version` / `sentAt` 元数据 + 暂存 + 校验读回），与线上 JSON 信封共用 `WatchPlaylistManifest`。
- `WatchSharedContracts.swift`：信封新增 `offlineTransferState`、`offlineCleanupRequest`、`playlistDeletion`；`WatchOfflineReceipt.FailureKind`（`insufficientSpace` / `unreadable` / `other`）；`WatchOfflineCleanupRequest.Scope.unpinned`。
- `WatchOfflineStorage.swift`：`trackID(fromFileName:)` 保留负号（导入曲目的 `--123-uuid` 命名能被冷启动 GC 认回）；`collectOrphans` 认领清单/checkpoint 名下的无记录文件；`removePlaylistMembership(playlistID:)`（只去成员标签与歌单记录，保留音频）；`leasedFileNames` 供 GC 排除播放租约。
- `WatchOfflineManager.swift`：删除歌单时去成员标签并回报；`runCleanupRequest`（先固定断点曲目再清未固定项）；`pinResumeTracks`（只写新曲目，15 秒 tick 不重写整队）；`reportOfflineTransferState`（库存 + checkpoint 曲目）；`dropPlaylistFromIPhone`。
- `WatchCompanionClient.swift`：处理 `offlineCleanupRequest` / `playlistDeletion`；失败回执带 `failureKind`；接收大清单文件（暂存、读回、入库、回报库存）；上报 `offlineTransferState`。
- `WatchPlaybackCoordinator.swift`：本地 checkpoint 写入/读取（原子、排除备份）；冷启动 Mark-and-Sweep（清单成员 ∪ checkpoint ∪ 本次已导入）；`reportCheckpointTrackIDs` 同步给手机端 keep-set；`currentCheckpointTrackIDs` 在未恢复时回读磁盘，使早期 cleanup 也能保护断点。
- `WatchCompanionBridge.swift`：持久化任务队列与快照；`outstandingFileTransfers` 去重/取消；改版对账（`sentPlaylistVersions` / `pendingPlaylistVersions` / `handedOffPlaylistVersions` / `lastAppliedPlaylistVersions`）；`drainTransferQueue` 在等待新 inventory 时不空转重试；歌单编辑即发清单（`includeAudio: false`）与用户点选（priority 3）；`pushLocalTracksToWatch` 单曲重发覆盖旧取消标记。
- `GoCoPlaylistStore.swift`：`pinnedPlaylistIDs`（置顶优先，旧索引可读）；`setPinned` / `isPinned` / `pinnedPlaylistIDs`。
- `GoCoLibrary.swift`：首页「传输与未就绪原因」卡片（逐首解释 + 进度 + 下一步）、`refreshToken` 全量哈希避免碰撞；`noLocalFile` 不再显示无意义的「重试」按钮。
- `GoCoPlaylistViews.swift`：歌单详情内「优先传输」置顶开关、成员行的手表状态与操作（空间不足→清理手表，未连接→检查，失败→重试）、删除歌单时先取消排队音频。
- 文档：`docs/development/goco-m3-validation.md` 补上指向本记录的链接；`docs/development/README.md` 增补本记录索引。

## 复现命令

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter WatchTransferQueueAndSweepTests
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
xcodebuild -project ios/ComusicIOS.xcodeproj -scheme GoCo -configuration GoCoDebug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/goco-m4-sim \
  CODE_SIGNING_ALLOWED=NO build
xcodebuild -project ios/ComusicIOS.xcodeproj -scheme ComusicWatch -configuration GoCoDebug \
  -destination 'generic/platform=watchOS Simulator' -derivedDataPath /tmp/goco-m4-watch \
  CODE_SIGNING_ALLOWED=NO build
```
