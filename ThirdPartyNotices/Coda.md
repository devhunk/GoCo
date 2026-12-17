# Wow-CaiCai/Coda

- 仓库：<https://github.com/Wow-CaiCai/Coda>
- 参考版本：`1e8deb6`（0.1.7）
- 许可证：AGPL-3.0-or-later，许可证全文见仓库根目录的 [LICENSE](../LICENSE) 与 [COPYING](../COPYING)。

GoCo 基于 Coda 派生，并保留其插件格式 1 兼容性。插件清单、`.codaplugin` 包读取、JavaScriptCore 运行时、宿主 API、插件存储与密钥隔离、插件设置界面及 SDK 文档参考或改编自 Coda 0.1.7。

QMC 解密器改编自 [QMCDecryptor.swift](https://github.com/Wow-CaiCai/Coda/blob/1e8deb6/Sources/Coda/Core/Decryption/QMCDecryptor.swift)。同步内容参考 [SyncedPlugin.swift](https://github.com/Wow-CaiCai/Coda/blob/1e8deb6/Sources/Coda/Core/Sync/SyncedPlugin.swift)，在 GoCo 中改为使用私有 CloudKit 数据库。

GoCo 的适配包括：

- 保留 GoCo 的五个内置平台，插件不能占用 `netease`、`qq`、`kugou`、`qishui`、`bodian`。
- 将插件平台接入 GoCo 的 `MusicProvider`、`PlatformMusicAPI`、账号管理和播放/歌词链路。
- 使用 `com.iodevo.goco` 的路径、Keychain 命名空间、日志和界面，不改变插件格式字段 `"coda": 1` 与 `coda.*` API。
