# GoCo

GoCo 是 iPhone 和 Apple Watch 的音乐应用。在 iPhone 搜索、选歌、编单和传表，在 Apple Watch 独立播放。支持网易云音乐、QQ 音乐、酷狗音乐、汽水音乐、波点音乐及本地文件，平台能力随账号和音源而异。

- iPhone 支持完整播放、自动连播和批量传表。
- Apple Watch 支持在线搜索和下载、离线歌单、歌词、队列、表冠控制和跨端接力。
- 设置 › 插件支持安装与更新 Coda 格式 1 插件，为 GoCo 增加新平台、登录、搜索、播放、歌词和音源能力；内置五个平台保持可用。
- 插件音源支持 QMC 解密。可在插件页单独开启 iCloud 同步，在其他设备确认权限后使用。

最低支持 iOS 16 和 watchOS 10。GoCo 由 Coda 派生，使用其开源代码和 AGPL v3.0 许可。声明与第三方许可详见 [LICENSE](LICENSE) 和 [ThirdPartyNotices](ThirdPartyNotices)。

## 构建

打开 `ios/GoCo.xcworkspace` 并选 `GoCo` 或 `GoCoWatch`。使用原 GoCo 的开发团队和相应的描述文件可覆盖升级。详见 [工程说明](ios/README.md) 与 [验收计划](PLAN.md)。

插件格式、宿主 API 和打包工具见 [PluginSDK](PluginSDK/README.md)。
