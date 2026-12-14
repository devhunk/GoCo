# GoCo 工程目录

| 内容 | 路径 |
|---|---|
| iPhone 和 Apple Watch 工作区 | `ios/GoCo.xcworkspace` |
| XcodeGen 工程定义 | `ios/project.yml` |
| iPhone 应用入口 | `Sources/iOS&iPadOS/GoCoIOSApp.swift` |
| iPhone 页面、播放器、传表桥接 | `Sources/GoCo`（`GoCoCore`） |
| 平台接口、歌词、本地数据和同步协议 | `Sources/GoCoMusicKit` |
| 手表应用和小组件 | `Sources/WatchOS`、`Sources/WatchOSWidgets` |
| iPhone 实时活动 | `Sources/iOSWidgets` |
| 主机单测的 Objective-C 异常捕获辅助 | `Sources/GoCoObjC` |
| 主机、iPhone 单测和 UI 测试 | `Tests/GoCoCoreTests`、`Tests/GoCoIOSCoreTests`、`ios/GoCoUITests` |

应用标识与签名配置见 `Config/AppIdentity.xcconfig` 和 [iOS 开发说明](../../ios/README.md)。

旧版 GoCo 已写入的离线配置、传输任务、库存状态和云同步键继续沿用原值。账号剪贴板格式、自定义音源备份格式及酷狗设备标识种子也沿用原值，以兼容历史数据。正式版与开发版的存储分别使用 `com.iodevo.goco` 与 `com.iodevo.goco.dev`。
