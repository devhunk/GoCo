# GoCo Xcode 工程

用 Xcode 打开 `GoCo.xcworkspace`。工程由 `project.yml` 生成，修改配置或新增 Watch 源文件后可运行 `make project`。

| Scheme | 用途 |
|---|---|
| GoCo | iPhone 应用与配套 Apple Watch 应用和组件 |
| GoCoWatch | Apple Watch 应用和组件 |
| GoCoCoreTests | iPhone 核心测试 |

从仓库根目录运行 `make ipa` 生成 `dist/GoCo-unsigned.ipa`。产物含 Apple Watch 应用，两端安装需要对应的签名。

## 现有 GoCo 的覆盖升级

保持 `com.iodevo.goco`、`com.iodevo.goco.watchkitapp`、`com.iodevo.goco.widgets` 和 `com.iodevo.goco.watchkitapp.widgets`，沿用同一开发团队、Keychain 后缀及 `group.com.iodevo.goco`。在 Xcode 指定开发团队或通过 `DEVELOPMENT_TEAM` 构建参数传入。安装前确认 App Group 也为 Watch 扩展授权。

默认配置使用 WatchConnectivity。签名资料为 GoCo 启用 CloudKit、KVS 和 Push 后，可传入 `GOCO_SIGNING_PROFILE=Cloud`。签名验证通过并由用户开启 iCloud 同步后使用 `iCloud.com.iodevo.goco`。

## 模拟器检查

```sh
xcodebuild -workspace ios/GoCo.xcworkspace -scheme GoCo \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcodebuild -workspace ios/GoCo.xcworkspace -scheme GoCoWatch \
  -destination 'generic/platform=watchOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

`make ios-test` 和 `make ios-uitest` 默认使用 iPhone 17 Pro 模拟器，也接受 `IOS_DESTINATION=...`。安装包标识检查由 `make verify-identity APP=<GoCo.app路径>` 执行。
