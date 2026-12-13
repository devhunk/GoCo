# GoCo M2 验证记录

日期：2026-12-12 初次记录，2026-12-13 修复后复核。分支 `watch/offline-music`，基线 `4d7ea44`。

M2 的验收目标是「一首本地歌端到端闭环」：不登录平台，iPhone 流式计算 SHA-256 导入本地歌，在手机播放、传表并收到入库回执。本机没有可用的 `.env.local` 与已配对的 iPhone / Apple Watch，以下逐项区分已在本机验证与仍阻塞的真机部分。

## 2026-12-13 复核修复的问题

复核发现并修复了会让「传表后手表静默丢歌」的根因与一批幂等缺陷：

- **旧的静默失败**：iPhone 端曲目 ID 取内容哈希的 56 位负数，`Int` 在 64 位手机上是 64 位，而手表 `arm64_32` 的 `Int` 只有 32 位，传输清单在手表上解码失败后回调直接返回、不回执。现在所有架构都取 31 位（`Track.identifier(forContentHash:)`），并有测试固定 ID 落在 `Int32` 内。
- **失败必须回执**：手表读不出清单或暂存失败时回一条 `.failed` 回执（来源标 `unknown`），入库抛错时也回执；iPhone 端把传输出错记入失败清单与重试入口，不再永远是「已交给系统」。
- **单调回执与库存**：回执带 `storedAt`，旧回执不能覆盖新状态；库存带时间戳，旧库存被忽略，库里已不存在的曲目（手表删除/清理）会从「已在手表」中撤回。
- **传输去重**：同一曲目已有传输在途时先入队，等 `fileTransfer` 结束后再发；重复点「传到手表」不会并发覆盖。
- **可重入的回执投递**：手表回执/库存先走 `sendMessage`，不可达时转入 `transferUserInfo`，而不是丢在内存里。
- **存储重叠**：手表入库时若该曲目正在播放，新版本写独立文件名，旧文件保留到租约释放再删；播放中删除仍然以用户的删除为准（记录与文件一起在租约结束时清理），不会留下孤儿文件。`WatchOfflineItem` 新增 `fileName`，旧记录解码时按原 `"<id>.<格式>"` 兼容。
- **选择器收窄**：GoCo 导入只列 MP3 / M4A / FLAC，和导入器实际支持的格式一致。
- **第二轮复核**（独立审计代理逐行核对）又修了：
  - 播放中连续重复入库时，中间版本会变成无人记录的孤儿；现在被替换的文件名统一登记，最后一份租约释放时一起删除。
  - 迟到的库存可能把更新的回执状态改回旧值；库存中的每首曲目都按 `updatedAt` 与回执时间比较，较新的回执不会被旧快照覆盖。
  - 没有 `assetHash` 的旧入库曲目会被库存漏掉、被误判为已删除；库存现在列出所有可播曲目，未知版本用空串表示，手机端按「存在但版本未知」处理且从不把它当作已知版本的确认。
  - 正在播放期间重新入库的曲目从库存里消失，导致刚回执的成功被立刻撤回；现在播放中的记录仍照常发布，仅用户明确删除的曲目在租约结束前隐藏。
  - 两个推送批次可能同时通过在途检查而重复发送；新增批次互斥门（等待上一批真正退出后再开始），本地库推送与歌单同步也各自持任务句柄，不再互相取消。
  - 失败回执明确清掉该曲目的确认（手表为新版本腾空间可能已删旧文件），并触发排队的重试批次；随后库存会再次核对真实状态。

## 已在本机验证

| 项目 | 结果 |
| --- | --- |
| 单元测试 | `swift test`：1545 项、175 个 Suite 全部通过；其中 `GoCoLocalImportTests` 13 项覆盖流式哈希与整文件一致、内容哈希身份、32 位手表 ID、重复导入去重、改字节指纹变化、资料库索引往返、来源名与 `assetHash` 经传输元数据往返、旧清单默认值、回执与库存信封编解码、手表入库保留来源与指纹（Inbox 文件被移走、`isExcludedFromBackup`）、播放中重复入库与租约、播放中删除的收尾、本地曲目官方解析返回 `LocalFileError` |
| GoCo 模拟器构建 | `GoCo` scheme + `GoCoDebug`：BUILD SUCCEEDED；`verify-product-identity.sh --expect goco` 输出 `com.iodevo.goco`、`group.com.iodevo.goco`、`iCloud.com.iodevo.goco`、`cloud-sync-enabled NO`、`gocowatch`、内嵌 `com.iodevo.goco.watchkitapp` / `com.iodevo.goco.widgets`，全部 `OK` |
| GoCo Release 模拟器构建 | `GoCoRelease`：复核后重建 BUILD SUCCEEDED，`verify-product-identity.sh --expect goco` 为 `OK`，标识与 Debug 一致 |
| GoCo 真机构建（未签名） | `-destination 'generic/platform=iOS'` + `CODE_SIGNING_ALLOWED=NO`：BUILD SUCCEEDED；内嵌手表 Info.plist 的 `WKCompanionAppBundleIdentifier` 为 `com.iodevo.goco` |
| 手表构建 | `ComusicWatch` scheme + `GoCoDebug` + watchOS 模拟器：BUILD SUCCEEDED（含本轮存储重叠改动） |
| Comusic 回归 | `ComusicIOS` scheme + `Debug` 模拟器：BUILD SUCCEEDED；`verify-product-identity.sh --expect comusic` 全部 `OK` |
| Mac 开发版 | `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer COMUSIC_DEV_SIGN_IDENTITY=<开发证书标识> bash Scripts/deploy-mac-dev.sh debug`（2026-12-12）：构建、签名、替换 `/Applications/Comusic Dev.app` 并校验通过。2026-12-13 复核时该证书已被吊销（`CSSMERR_TP_CERT_REVOKED`），脚本在信任校验处中断、沿用原安装；改用同团队当前有效的 Apple Development 证书重新构建与替换，结果见下方部署记录 |

模拟器安装（2026-12-13 复核）：开始时无已启动模拟器，按约定跳过；复核结束时 iPhone 18 Pro 与 iPad Pro 13-inch 已启动，按约定只向这两台 booted 设备用 `xcrun simctl install` 覆盖安装了 GoCo（`com.iodevo.goco`）与 Comusic 开发版（`com.iodevo.comusic.dev`），均安装成功；未启动应用、未启动测试 Runner。

2026-12-13 Mac 重新部署：原先使用的开发证书已被苹果吊销，`codesign --verify` 报 `CSSMERR_TP_CERT_REVOKED`，脚本按约定保留原安装并退出；改用同团队另一张有效证书（证书标识按本地钥匙串当前有效项选择）后构建成功并替换 `/Applications/Comusic Dev.app`，标识仍为 `com.iodevo.comusic.dev`，`codesign --verify --deep --strict` 通过，签名后的可执行文件与构建产物一致（签名会改变文件字节，直接 `cmp` 不同属预期），构建时间、签名与标识均逐项核对。替换前后应用均未运行，未自动启动。

## 仍阻塞、需要真机确认

| 项目 | 状态与原因 |
| --- | --- |
| GoCo 与 Comusic Dev 并装 | `com.iodevo.goco` 的 App ID / App Group 尚未在开发者账号开通，GoCo 描述文件无法生成；`com.iodevo.comusic.dev2` 属于 Comusic Dev，不能用来签名 GoCo。watchOS 真机带签名构建报 `Provisioning profile "iOS Team Provisioning Profile: *" doesn't support the group.com.iodevo.goco App Group` |
| 真机传表与入库回执 | 模拟器不支持 `transferFile`；需要已配对的 iPhone 与 Apple Watch，且 GoCo 能带签名安装 |
| 手机关机后的 `.longFormAudio` 蓝牙连播 | 需要真机与蓝牙耳机人工听音；代码路径为 `WatchLocalPlayer` 的 `.playback` + `.longFormAudio`，`AVQueuePlayer` 自动续播，但在本机无法复现熄屏与耳机路由 |
| iPhone / iPad 部署 | 本工作树没有 `.env.local`，无法读取设备 UDID 与签名团队；`devicectl` 显示 iPhone 为 `unavailable`，没有 iPad 记录。未尝试安装，未改用其他证书 |

## 本阶段代码改动要点

- `LocalAudioImporter` 分块流式计算 SHA-256，曲目 ID 由内容哈希派生（负数，所有架构取 31 位以兼容 `arm64_32`），同字节文件重复导入只保留一份；GoCo 导入只接受 MP3 / M4A / FLAC。
- `WatchCompanionBridge`：本地曲目直接复制文件传表（不经 `PlaybackSourceResolver`），清单携带 `sourceName = "local"` 与 `assetHash`；`isStoredOnWatch` 仅在手表回执或库存中的指纹与最新版本一致时为真；回执与库存持久化到 `UserDefaults`，按时间戳单调合并并撤回已删除曲目；在途传输去重、排队、失败回到重试清单。
- 手表 `didReceive file:` 在回调返回前同步 `moveItem` 移出 Inbox（失败才退回复制），随后异步入库；读不出清单或入库失败回 `.failed` 回执，入库后回报 `offlineReceipt` 并重发 `offlineInventory`；回执/库存在不可达时转 `transferUserInfo` 排队。
- `WatchOfflineStore` 持久化 `sourceName` / `assetHash` / `fileName`，本地曲目以 `watch:local` 作用域建离线音频身份，文件落在 `Application Support/WatchOffline` 并排除备份；每次入库写独立文件名，播放中重复入库保留旧文件到租约释放，播放中删除以删除为准并在租约结束时清掉记录与文件。
- 手表播放本地曲目只认离线租约；文件缺失时提示「这首歌还没有传到手表，请先在 iPhone 传表」；本地封面是手机上的文件 URL，手表显示占位图而不发起请求。
- 手机本地播放：离线队列（含导入曲目）可自动切到下一首导入曲目；资料库支持多选删除，索引损坏时隔离后从空库启动。
