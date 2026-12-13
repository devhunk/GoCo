# Comusic iOS / iPadOS

支持 iOS/iPadOS 16+；使用 Xcode 打开 `ComusicIOS.xcworkspace`，选择 `ComusicIOS` Scheme。

iPhone 和 iPad 共用 `Sources/iOS&iPadOS/ComusicIOSApp.swift` 作为 App 入口，同目录的 `Config/` 存放两端的构建设置、权限和 `Info.plist`。应用直接依赖根 Swift 包提供的 `ComusicCore`，主要功能位于 `Sources/Comusic`，移动端资源位于 `ios/ComusicIOS/Assets.xcassets`。跨平台产品身份由根目录的 `Config/AppIdentity.xcconfig` 定义。`project.yml` 定义 XcodeGen 工程，生成的工程也纳入版本管理。修改工程定义后运行 `make project`。

CarPlay 单元测试源码位于根目录的 `Tests/ComusicIOSCoreTests`，使用 `ComusicIOSCoreTests` Scheme。界面测试源码位于 `ComusicIOSUITests`，使用 `ComusicIOS` Scheme。两个模拟器测试入口分别是 `make ios-test` 和 `make ios-uitest`，可以通过 `IOS_DESTINATION` 指定目标。

正式版标识为 `com.iodevo.comusic`。现有真机开发版使用 `com.iodevo.comusic.dev2`，显示 Comusic Dev。构建时覆盖 `COMUSIC_BUNDLE_IDENTIFIER`，让 iPhone 和手表的配套标识一起更新。

```sh
xcodebuild -workspace ios/ComusicIOS.xcworkspace -scheme ComusicIOS -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath /tmp/comusic-device-build \
  -allowProvisioningUpdates DEVELOPMENT_TEAM="$COMUSIC_DEVELOPMENT_TEAM" \
  COMUSIC_BUNDLE_IDENTIFIER=com.iodevo.comusic.dev2 \
  COMUSIC_APP_NAME='Comusic Dev' build
```

命令在仓库根目录执行。签名团队需匹配有效证书和设备描述文件；安装说明与设备约定见 [AGENTS.md](../AGENTS.md)。iPad 必须显式选择 Network 连接，无线不可用时停止该设备部署并报告。安装后不启动 App、测试 Runner 或辅助功能检查；不卸载 Kumone。

CarPlay 默认关闭，仅拥有 Apple 授权后执行 `make configure-carplay`。不要为重命名开启新的权限。

仅在构建与签名验证成功后执行 iPad 无线安装：

```sh
python3 Scripts/deploy-ipad-network.py /tmp/comusic-device-build/Build/Products/Debug-iphoneos/ComusicIOS.app
```

该脚本依赖本机 pymobiledevice3，显式选择 Network，验证安装版本并关闭会话，不启用辅助功能检查。

## GoCo

GoCo 与本项目从同一份源码构建，靠 `GoCoDebug` / `GoCoRelease` 两个配置和 `GoCo` Scheme 区分。产品身份写在根目录 `Config/GoCoIdentity.xcconfig`：Bundle ID `com.iodevo.goco`（开发版派生 `.dev`）、App Group `group.com.iodevo.goco`、Keychain Access Group、Watch URL Scheme `gocowatch`、Widget `kind` 前缀、手表后台 URLSession 标识与图标。各 `Sources/*/Config/GoCo*.xcconfig` 先读取 Comusic 配置、再用 GoCo 身份覆盖派生值；不要在源码、Info.plist 或 entitlements 里直接写标识。

GoCo 首版只通过 WatchConnectivity 与手表同步，`COMUSIC_CLOUD_SYNC_ENABLED = NO` 会让 `CloudSyncEngine` 不创建 KVS / CloudKit，所有入口返回空结果；iOS 与手表都从空资料库开始。GoCo 的 entitlements 暂不含 iCloud、CloudKit、KVS 与 APNs，App Group 也需等 `com.iodevo.goco` 的 App ID 开通后才能带签名安装；在此之前用 `CODE_SIGNING_ALLOWED=NO` 验证工程与标识。

M2（本地歌端到端闭环）已落地：导入时流式计算 SHA-256 并以内容哈希生成负数曲目 ID，重复导入按哈希去重；`WatchCompanionBridge` 的本地曲目走直接复制（不再经过 `PlaybackSourceResolver`），清单携带 `sourceName` / `assetHash`；手表在 `didReceive file:` 回调内先同步移出 Inbox，入库后通过信封 v2 的 `offlineReceipt` 回报「已存/失败」，库存摘要 `offlineInventory` 在激活与每次入库后上报，手机据此显示「已在手表」并持久化到 `UserDefaults`。手表上的本地曲目只认离线租约，缺少文件时提示「先在 iPhone 传表」；本地封面是手机上的文件 URL，手表显示占位图而不发起失败请求。相关单测在 `Tests/ComusicCoreTests/GoCoLocalImportTests.swift`。

```sh
xcodebuild -workspace ios/ComusicIOS.xcworkspace -scheme GoCo -configuration GoCoDebug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/goco-build \
  CODE_SIGNING_ALLOWED=NO build
Scripts/verify-product-identity.sh /tmp/goco-build/Build/Products/GoCoDebug-iphonesimulator/ComusicIOS.app --expect goco
```

该脚本逐项打印构建产物的 Bundle ID、App Group、云同步开关、Watch URL Scheme、Widget kind 前缀、手表后台会话与内嵌手表/扩展标识，并检查它们不与 Comusic 相同。`make goco` / `make goco-debug` 打包 GoCo 的未签名 ipa。

真机部署仍需 GoCo 专用标识与描述文件：`com.iodevo.comusic.dev2` 及其配套标识属于 Comusic Dev，不能用来安装 GoCo。`com.iodevo.goco` 未开通能力前，真实设备上并装验收只能报告阻塞原因，不能把模拟器构建成功当作验收通过。

验证过的构建入口（2026-12-12）：`GoCo` scheme 的 `GoCoDebug` 模拟器、`GoCoDebug` 真机（`CODE_SIGNING_ALLOWED=NO`，嵌入手表 `com.iodevo.goco.watchkitapp` 与 `WKCompanionAppBundleIdentifier = com.iodevo.goco` 已核对）与 `GoCoRelease` 模拟器均通过；`ComusicWatch` scheme 的 `GoCoDebug` 在 watchOS 模拟器上通过。带签名构建 `ComusicWatch` 到真机需要先为 `com.iodevo.goco` 开通 App Group，否则描述文件校验会失败；这正是现在不能用 Comusic Dev 证书安装 GoCo 的原因。模拟器不提供 `transferFile`，传表与熄屏连播仍需配对真机人工验收。

## Apple Watch

`ComusicWatch` Scheme 支持 watchOS 10+。在 Xcode 中选择已配对的手表和有效的开发团队。配套手表的包名由 iPhone 包名加上 `.watchkitapp` 得出。

在 iPhone 版 Comusic 登录音乐平台，再在手表上打开 Comusic。在 iPhone 的「账号管理」点「同步到 Apple Watch」。同步成功后，手表可经 Wi‑Fi 或已开通的蜂窝网络搜索和播放。汽水自定义签名服务需要 HTTPS。账号失效时在 iPhone 更新对应平台的登录后重新同步。
