# GoCo 插件源 Worker

`/index.json` 与 `/mirror/index.json` 自动读取上游 `coda-plugins-bot.2849846457.workers.dev/index.json`，保留插件的 `id`、版本、作者和 `sha256`，把源名称改成 `GoCo插件源`，并将插件包下载 `url` 改写为同源白名单代理路径 `/pkg/:id/:version.codaplugin`（解决国内直连 `raw.githubusercontent.com` 超时或被阻断的问题）。

- 自动同步并代理下载的源：`https://plugins.iodevo.com/index.json`
- 同一份镜像的兼容路径：`https://plugins.iodevo.com/mirror/index.json`
- 原始上游地址排错路径：`https://plugins.iodevo.com/raw/index.json`
- 独立维护的自有源：`https://plugins.iodevo.com/custom/index.json`
- 白名单插件包代理：`https://plugins.iodevo.com/pkg/:id/:version.codaplugin`（`Cache-Control: public, max-age=604800, immutable`）
- Cloudflare 专用回源域名：`https://plugins-origin.iodevo.com`（供 EdgeOne 方案 A 回源使用）

代理仅允许下载上游索引或 `PERSONAL_INDEX` 中已登记的 HTTPS `.codaplugin` 包，不开放任意 URL 代理。

## 赞助 Lease 鉴权（云控开关）

Worker 绑定 `SPONSOR_CONFIG_KV`（id `566ec189144a432095eca3fb89eb0827`），以 30 秒内存缓存读取 `goco:sponsor:config`（读取失败或键缺失时回退环境变量 `REQUIRE_SPONSOR_TOKEN`）。

当 `plugin_feed_require_token === true && gate_enabled === true && gate_plugins_enabled === true` 时：

- `/index.json`、`/mirror/index.json`、`/custom/index.json`、`/raw/index.json`、`/pkg/*` 要求携带 `Authorization: Bearer <lease_token>`
- 使用 `SPONSOR_ED25519_PUBLIC_KEY`（可选 `SPONSOR_ED25519_PUBLIC_KEY_PREV` 轮换）进行无状态 Ed25519 验签
- 缺失或签名无效返回 `401`，过期返回 `403`，未配置公钥 fail-closed 返回 `503`
- 强制鉴权时所有响应（含插件包）一律返回 `Cache-Control: private, no-store` 与 `Vary: Authorization`
- `/` 与 `/health` 保持开放

本地测试：

```bash
node --test services/plugin-feed/worker.test.mjs
```
