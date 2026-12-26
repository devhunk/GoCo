# GoCo 插件 SDK

GoCo 兼容 Coda 插件格式 1：保留 `"coda": 1`、`coda.*` 宿主 API、`.codaplugin` 扩展名和 `coda.sig.json`。GoCo 仍内置网易云、QQ 音乐、酷狗、汽水与波点，因此插件不能占用这五个 source id；其他平台和纯音源插件按本说明开发和安装。

在「设置 › 插件」中导入打包文件。开发手册和类型定义沿用上游接口，GoCo 已接入的能力和限制见[插件系统说明](../docs/architecture/plugin-system.md)。

| 文件 | 内容 |
| --- | --- |
| [`GUIDE.md`](GUIDE.md) | **平台插件开发说明书**：从第一个插件到发布，含能力参考、登录、播放、调试与已知限制 |
| [`coda.d.ts`](coda.d.ts) | 宿主 API（`coda.*`）、能力接口与数据形状的类型定义 |
| [`sample/`](sample) | 示例插件：默认搜索美区 iTunes 目录、播放 30 秒试听，并提供一个排行榜 |
| [`../Scripts/coda-plugin.swift`](../Scripts/coda-plugin.swift) | 计算内容摘要、生成作者密钥、签名、打包 `.codaplugin` |

## 插件结构

```
my-plugin/
  plugin.json        # 清单：id、版本、权限、可访问的网站、提供的平台与能力
  index.js           # 入口，导出 activate(coda)
  locales/zh-Hans.json  # 可选，coda.i18n.text 的字符串表
  coda.sig.json      # 可选，作者签名
```

入口在 `activate(coda)` 中、第一个 `await` 之前调用 `coda.sources.register`，为 `plugin.json` 里声明的每个平台注册能力。能力 id、成员名与数据形状沿用 folia-major 的 Folium 2 音源模组，可以对照移植。

```js
module.exports.activate = function (coda) {
  coda.sources.register({
    id: 'my-music',
    capabilities: {
      'search@1': {
        async searchSongs(keyword, limit, offset) {
          const res = await coda.net.fetch('https://api.example.com/search', { query: { q: keyword } });
          const json = await res.json();
          return { items: json.songs.map((s) => ({ id: s.id, title: s.name, artists: s.singers, data: { mid: s.mid } })) };
        },
      },
      'playback.audio@1': {
        async getAudioSource(song, quality) {
          return { url: '…', quality };
        },
      },
    },
  });
};
```

## 运行环境

- JavaScriptCore，没有 Node：没有 `require`、`process`、`fs`、Node 的 `crypto`。用打包工具（如 esbuild）把依赖打成单个文件。
- 每个插件一个独立上下文，串行执行。一次调用默认 20 秒超时，`activate` 限 5 秒。
- iOS 的 JavaScriptCore 没有 JIT。哈希、加解密、压缩一律调用 `coda.crypto` / `coda.codec`，由宿主原生执行。
- `coda.net.fetch` 只能访问 `plugin.json` 的 `hosts` 列出的网站，Cookie 存在插件自己的 Cookie 罐里。
- 歌曲的平台私有字段放在 `data` 里，GoCo 原样保存并在之后的调用中交还。
- 加密音频在 `getAudioSource` 返回 `encryption: { scheme, key }`，由 GoCo 的统一解密入口在播放时解密；当前支持汽水 `qishui`，QRC、KRC 歌词用 `coda.decrypt.lyrics`。
- 失败时抛 `coda.sources.error(code, message)`，常用 `code`：`auth-required`、`membership-required`、`not-found`、`no-stream`、`network`。

## 调试

DEBUG 构建可以直接加载本机目录中的插件，不用打包：

在 Xcode 的 DEBUG scheme 环境变量中设置 `GOCO_PLUGIN_DEV_DIR=~/coda-plugins` 后运行，或在宿主测试中通过 `PluginRuntime` 直接加载插件目录。

目录本身或其一级子目录含 `plugin.json` 即会加载，加载后视为已确认并启用。插件的日志显示在「设置 → 插件 → 插件详情」，警告与错误同时写入运行日志的「插件」分类。

## 打包与签名

```bash
swift Scripts/coda-plugin.swift keygen ~/.coda-plugin.key
```

```bash
swift Scripts/coda-plugin.swift sign PluginSDK/sample ~/.coda-plugin.key
```

```bash
swift Scripts/coda-plugin.swift pack PluginSDK/sample
```

签名可选。签过名的插件在用户首次安装时记下作者公钥，之后的更新必须由同一把密钥签名。签名只说明内容出自同一作者，不代表插件安全。

## 插件源

插件源是一个 https 地址上的 JSON，用户在「设置 → 插件 → 插件源」中添加：

```json
{
  "name": "我的插件源",
  "plugins": [
    { "id": "my-music", "name": "我的音乐", "version": "1.0.0", "description": "…",
      "url": "https://example.com/my-music-1.0.0.codaplugin", "sha256": "<package sha256>" }
  ]
}
```

`sha256` 是 `.codaplugin` 文件本身的 SHA-256（`pack` 输出的 package sha256），安装时校验。插件也可以在 `plugin.json` 的 `updateURL` 提供 `{ "version", "url", "sha256" }` 自行检查更新。
