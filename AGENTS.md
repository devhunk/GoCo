# GoCo 项目约定

- 这个仓库位于 `/Volumes/Dev/GoCoNext`。应用显示名为 GoCo，沿用 `com.iodevo.goco`、配套手表和小组件标识以及已发布的 GoCo 存储命名空间。
- 工程支持 iPhone（iOS 16 起）和 Apple Watch（watchOS 10 起）。修改公共工程配置后在 `ios` 下运行 `xcodegen generate` 并检查生成差异。
- 使用 `ios/GoCo.xcworkspace` 中的 `GoCo`、`GoCoWatch` 和 `GoCoCoreTests`。默认以正式 Bundle ID 构建，签名团队和设备值保存在本地，参见 `.env.example`。
- 从旧版升级先验证歌单、音频文件引用、传输队列和表端数据库。只有手表入库回执或库存对账能把曲目标为已在手表。
- 默认使用 WatchConnectivity。确认签名描述文件包含 GoCo 的 iCloud、App Group 和 Keychain 能力后，可通过 `GOCO_SIGNING_PROFILE=Cloud` 构建，再由用户开启 iCloud 同步。
- 真机安装必须覆盖升级并保留应用资料。默认只向有对应 GoCo 签名和本地签名配置的已连接 iPhone 安装。真机自动化须明确授权。覆盖安装后不自动启动应用或 Runner。
- 对已启动的模拟器构建对应平台后覆盖安装，部署期间无需自动启动其他模拟器。Apple Watch 的背景传输、蓝牙听音和熄屏连播用配对真机手动验收。
- 验收记录区分模拟器构建、签名、升级、真实传表和实际听音。
