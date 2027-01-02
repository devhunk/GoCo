# GoCo 反馈服务（Cloudflare Worker）

为 GoCo 的 iPhone 与 Apple Watch 应用提供工单式反馈系统：提交问题后生成 GitHub Issue，客户端可在应用内追踪状态、查看开发者回复与关联提交，并接收开发者私密留言。客户端不持有 GitHub Token。

## 架构

```text
GoCo App (iOS / watchOS)
  ├─ GET  /v1/updates/latest            应用最新版本检测（KV 缓存 + 商店链接）
  ├─ POST /v1/feedback/challenge        一次性 challenge（120 秒）
  ├─ POST /v1/feedback/issues           PoW + HMAC + 设备凭据 → GitHub Issue
  ├─ GET  /v1/feedback/issues/:n        工单状态、评论、关联提交
  ├─ POST /v1/feedback/issues/:n/comments  用户追加评论
  ├─ GET  /v1/device-messages           开发者私密留言
  ├─ POST /v1/device-messages/:key/responses  提交私密回答
  ├─ POST /v1/push/registrations       注册 APNs 设备 token
  ├─ DELETE /v1/push/registrations     删除平台注册
  ├─ POST /v1/telemetry/events         匿名遥测批量上报（HMAC + D1 永久存储）
  ├─ GET  /admin/telemetry             内置遥测管理看板（单页 HTML，无外部 CDN）
  └─ /v1/admin/telemetry/*             遥测管理登录与聚合查询 API
                 │
                 ▼
        Cloudflare Worker (goco-feedback)
          ├─ 按接口流式限长、字段白名单、Markdown 防注入
          ├─ challenge 签名 + 一次性使用 + 时间戳校验
          ├─ HMAC-SHA256 请求签名 + SHA-256 PoW
          ├─ 设备凭据（随机 32 字节）与工单 capability token
          ├─ KV 限流、去重、重放保护、私密留言与 APNs 注册存储
          ├─ GitHub Issues / Comments / Timeline API
          └─ GitHub Webhook → APNs（开发者回复 / 已解决 / 关闭）
```

GitHub 标签决定工单状态：`status/triage`、`status/in-progress`、`status/blocked`、`status/resolved`；关闭 Issue 会显示为“已关闭”。`source/`、`internal/`、`security/`、`meta/` 前缀标签不会回传给客户端。客户端评论会在正文末尾带隐藏的设备标记，Worker 返回时移除并标记为用户评论，避免把代理账号误判成开发者回复。

## 运行日志附件

提交反馈时若带有日志，Worker 会把日志（含环境信息和截断标记）以 JSON 写入 `RATE_LIMIT_KV`（键前缀 `goco:feedback:log:`，保留 180 天），GitHub Issue 正文只放下载链接。访问 `GET https://feedback.goco.iodevo.com/logs/<id>.json` 会直接下载 `feedback-logs-<id>.json`（`Content-Disposition: attachment`）。链接公开可读，与公开 Issue 中的日志可见性一致。KV 写入失败时自动回退为在 Issue 正文内嵌折叠日志。

## 客户端协议

### 1. `POST /v1/feedback/challenge`

请求体为空或 `{}`。响应：

```json
{
  "challenge_id": "<signed-token>",
  "client_secret": "<64-hex>",
  "nonce": "<hex>",
  "pow_bits": 12,
  "pow_salt": "<hex>",
  "expires_at": "2026-12-28T00:00:00.000Z"
}
```

challenge 绑定来源 IP，120 秒过期；`FEEDBACK_POW_BITS` 可覆盖 PoW 难度（默认 12）。

### 2. `POST /v1/feedback/issues`

设备凭据：

- `Authorization: Bearer <64位应用安装凭据>`
- `X-GoCo-Device-ID: SHA256(安装凭据)`

签名请求头：

- `X-GoCo-Challenge-Id`
- `X-GoCo-Timestamp`（Unix 秒）
- `X-GoCo-Signature`（64 位小写 hex）
- `X-GoCo-PoW-Nonce`、`X-GoCo-PoW-Hash`、`X-GoCo-PoW-Bits`（当 `pow_bits > 0`）

签名串：

```text
METHOD
PATH
TIMESTAMP
SHA256(BODY)
challenge.nonce
```

PoW 串：

```text
METHOD
PATH
TIMESTAMP
SHA256(BODY)
CHALLENGE_ID
POW_SALT
POW_NONCE
```

请求体：

```json
{
  "device_id": "<64-hex>",
  "type": "bug",
  "category": "playback",
  "title": "切歌后没有声音",
  "detail": "从歌单切歌后没有声音",
  "reproduction_steps": "可选",
  "expected_behavior": "可选",
  "actual_behavior": "可选",
  "extra_context": "可选",
  "environment": {
    "platform": "ios",
    "appVersion": "1.0.1",
    "appBuild": "2",
    "gitCommitHash": "abc1234",
    "distributionChannel": "testflight",
    "osVersion": "iOS 26.0",
    "deviceModel": "iPhone17,1",
    "localeIdentifier": "zh_CN",
    "timezoneIdentifier": "Asia/Shanghai"
  },
  "logs": ["脱敏后的诊断日志"]
}
```

`type` 为 `bug` 或 `suggestion`；`category` 支持 `playback`、`syncOffline`、`searchLyrics`、`accountPlugin`、`suggestion`、`other`。成功返回：

```json
{
  "ok": true,
  "issue_number": 123,
  "ticket_token": "<64-hex capability token>",
  "public_url": "https://github.com/devhunk/GoCo/issues/123",
  "status": "triage"
}
```

### 3. `GET /v1/feedback/issues/{issueNumber}?ticket_token=...`

需要设备凭据与提交时返回的 `ticket_token`。响应包含：

- 标题、状态、标签、更新时间、链接、是否关闭
- `comments`: 用户和开发者评论
- `timeline_events`: 关联 Commit（GitHub Issue timeline 的 referenced/committed 事件）

### 4. `POST /v1/feedback/issues/{issueNumber}/comments?ticket_token=...`

使用与提交相同的 challenge、HMAC、PoW 和设备凭据；请求体为 `{"body":"..."}`。评论写入同一 GitHub Issue。

### 5. 开发者私密留言

设备端：

- `GET /v1/device-messages`
- `POST /v1/device-messages/{key}/responses`
- 请求头与工单接口相同；回答支持单选、多选、文本、必答和补充输入；发送成功后留言自动关闭。

管理端（需要 `FEEDBACK_ADMIN_TOKEN`）：

- `POST /v1/admin/device-messages`：创建留言
- `GET /v1/admin/device-messages?device_id=...`：查看待处理留言
- `GET /v1/admin/device-messages/responses?device_id=...`：查看私密回答

管理请求头为 `X-GoCo-Admin-Token: <token>`。示例：

```bash
curl -X POST https://feedback.goco.iodevo.com/v1/admin/device-messages \
  -H 'X-GoCo-Admin-Token: <token>' \
  -H 'Content-Type: application/json' \
  -d '{
    "device_id": "<device-id>",
    "key": "follow-up-1",
    "title": "能补充一下设备吗",
    "description": "仅用于定位问题",
    "questions": [{
      "id": "device",
      "question": "设备型号",
      "type": "single_select",
      "required": true,
      "allow_other": true,
      "options": [{"id": "iphone", "label": "iPhone"}]
    }]
  }'
```

### 6. 推送注册

设备端使用与工单接口相同的设备凭据请求头：

- `Authorization: Bearer <64位应用安装凭据>`
- `X-GoCo-Device-ID: SHA256(安装凭据)`

`POST /v1/push/registrations` 请求体：

```json
{
  "platform": "ios",
  "token": "<64-128 位十六进制 APNs device token>",
  "environment": "production"
}
```

- `platform` 支持 `ios`、`watchos`；`environment` 支持 `production`、`sandbox`。
- 注册按 `deviceID + platform` 存入 `RATE_LIMIT_KV`，同平台再次注册会覆盖旧值。
- `DELETE /v1/push/registrations?platform=ios` 删除对应平台注册。
- 未配置 KV 返回 `503`；日志和响应不会返回 device token。

### 7. GitHub Webhook 与 APNs 推送

`POST /v1/github/webhook` 由 GitHub 调用，使用 `X-Hub-Signature-256` 和 `GITHUB_WEBHOOK_SECRET` 校验原始请求体。只接受 `GITHUB_REPO` 对应仓库、带 `source/app-feedback` 标签或正文含 `goco-feedback:device-id` 标记的工单：

- `issue_comment` / `created`：开发者回复。仅接受 `author_association` 为 `OWNER`、`MEMBER`、`COLLABORATOR` 的评论，并跳过带 `goco-feedback:user:` 标记的评论。
- `issues` / `labeled` 且标签为 `status/resolved`：已解决；若 Issue 已关闭则跳过，避免与关闭通知重复。
- `issues` / `closed`：关闭通知。

Worker 根据 Issue 正文中的设备 ID 查找该设备的 `ios`、`watchos` 注册，通过 APNs token-based auth（ES256 JWT）发送：

- `route=feedback`、`issue_number`、`aps.alert`、`aps.sound`、`aps.thread-id`
- 标题和正文区分开发者回复、已解决、关闭；正文截断
- JWT 缓存约 50 分钟；APNs `5xx`、`429` 和网络错误有限重试
- 发送前按事件、设备、平台和 token hash 去重，成功后写入 7 天 sent key
- APNs `410` 时删除对应平台注册
- 缺少 `GITHUB_WEBHOOK_SECRET`、APNs 配置或 KV 时返回可观察的 `503`；注册接口在缺少 APNs 配置时仍可保存

### 8. `GET /v1/updates/latest`（也支持 `HEAD`）

代理 `https://api.github.com/repos/${GITHUB_REPO}/releases/latest` 并通过 `RATE_LIMIT_KV` 缓存（键 `goco:updates:latest:${repo}`）。`APP_STORE_URL` 与 `TESTFLIGHT_URL` 每次响应实时校验（仅允许 HTTPS 且限定 Apple 官方域名，不固化进缓存）。

响应示例：

```json
{
  "ok": true,
  "has_release": true,
  "repository": "devhunk/GoCo",
  "version": "1.0.2",
  "tag_name": "v1.0.2",
  "title": "GoCo v1.0.2",
  "notes": "更新说明",
  "published_at": "2026-12-29T10:00:00Z",
  "app_store_url": "https://apps.apple.com/...",
  "testflight_url": "https://testflight.apple.com/join/...",
  "checked_at": "2026-12-29T10:05:00.000Z"
}
```

- 仅接受 `GET` / `HEAD`，其余方法（含 `OPTIONS`）返回 `405`，不返回 CORS 头。
- GitHub 返回 `404`（暂无正式发布）时返回 `200` 且 `has_release: false`（缓存 60 秒）。
- 上游异常且 KV 有历史数据时回退 `STALE` 缓存（`x-goco-cache: STALE`）；无缓存返回 `502` / `503`。
- 若配置了 `GITHUB_TOKEN` 但上游返回 `401` / `403`，自动无认证降级重试一次。

### 9. 遥测上报与管理看板（D1）

- `POST /v1/telemetry/events`：仅接受 `POST`（其余方法返回 `405`，不输出 CORS 头）。
  - 请求体流式限长 `128 KB`，单批最多 `50` 条事件，`schema_version: 1`，无 PoW。
  - 必选 HMAC-SHA256 校验：`X-GoCo-Timestamp`（Unix 秒，±600 秒）与 `X-GoCo-Signature: sha256=<64-hex>`（签名原文 `"{timestamp}.{rawBody}"`）。
  - 签名密钥优先读取 `TELEMETRY_SIGNING_SECRET`，未配置时回退 `FEEDBACK_SIGNING_SECRET`；二者都缺失时 fail-closed 返回 `503`（除非显式设置 `ALLOW_UNSIGNED_TELEMETRY=true`）。
  - 严格校验 12 类事件及属性白名单（`app_launch`、`session_end`、`playback_start`、`playback_complete`、`playback_error`、`watch_transfer_result`、`sync_result`、`plugin_action`、`search_executed`、`lyrics_loaded`、`update_prompt`、`feedback_funnel`），拒绝任何未知字段、类型错误、超长字符串（>128 字符）及敏感字段（`title`、`artist`、`album`、`query`、`keyword`、`song_name`、`track_name`、`playlist_name`、`user_id`、`uid`、`cookie`、`token`、`password`、`download_url`）。
  - 限流：单 `install_id` 每小时 60 次、单 IP 每小时 240 次 / 每日 1000 次，优先经 `RATE_LIMITER` DO `/telemetry-check`（复用 `counters` 表并使用 `tl:` 前缀，不影响反馈配额），无 DO 时回退 `RATE_LIMIT_KV`。
  - 写入 D1（`TELEMETRY_DB`）永久保留：按 `event_id` 幂等去重（`INSERT OR IGNORE`），仅基于新接收事件累加 `telemetry_installs` 与 `telemetry_daily_active`，同时保存原始来源 IP 与 Cloudflare `request.cf` 地理/ASN 信息，返回 `202 { ok: true, accepted, deduplicated }`。
- 管理端与看板认证：
  - 看板登录密码优先读取 `TELEMETRY_DASHBOARD_PASSWORD`（与反馈管理令牌隔离），未配置时依次回退 `TELEMETRY_ADMIN_TOKEN` 与 `FEEDBACK_ADMIN_TOKEN`（三者均缺失返回 `503`）。
  - API 请求头 `X-GoCo-Admin-Token` 支持 `TELEMETRY_ADMIN_TOKEN`（或回退 `FEEDBACK_ADMIN_TOKEN`）以及 `TELEMETRY_DASHBOARD_PASSWORD`。
  - 登录接口签发签名 Cookie `goco_telemetry_session`（`HttpOnly; SameSite=Strict; Path=/; Max-Age=43200`，HTTPS 下附带 `Secure`）；当绑定 `RATE_LIMIT_KV` 时，同一 IP 连续失败 10 次将锁定 15 分钟（`429` + `Retry-After: 900`），登录成功后自动清零。
  - `POST /v1/admin/telemetry/login`：提交 `{ "password": "..." }`（兼容 `{ "token": "..." }`）登录并下发签名会话 Cookie。
  - `POST /v1/admin/telemetry/logout`：清除会话 Cookie。
  - `GET /v1/admin/telemetry/overview`：DAU/WAU/MAU、累计安装、事件量、上一周期环比（`deltas`）、日趋势（含 `error_events`、`playback_starts`、`playback_errors`）、D1/D7/D30 队列留存、生态画像（手表配对/安装、iCloud 同步、已连音乐平台、插件数分桶、音频输出路由）、中国地域速览（`geo_summary`）、可选版本列表（`available_versions`）与环境分布（参数：`days=1..365` 默认 `30`、`platform=all|ios|watchos`、`channel=prod|all|appstore|testflight|unknown|debug` 默认 `prod` 并排除 `debug`、`version` 默认 `all`）。
  - `GET /v1/admin/telemetry/releases`：各版本累计安装、区间活跃、播放报错率、传表成功率、同步失败数、每日版本渗透趋势与留存队列热力表数据（`days<=30` 按日，`>30` 按周）。
  - `GET /v1/admin/telemetry/geo`：中国 34 省级行政区（含港澳台）用户分布、省内城市与运营商下钻、以及海外国家/地区排行（参数：`mode=installs|active`、`province`）。
  - `GET /v1/admin/telemetry/features`：播放、手表传输、同步、插件、搜索、歌词、更新提示与反馈漏斗聚合指标。
  - `GET /v1/admin/telemetry/events`：原始事件分页查询（支持 `days`、`version`、`event_name`、`platform`、`channel`、`ip`、`install_id`、`limit<=200`、`offset`）。
  - `GET /v1/admin/telemetry/installs`：安装设备档案列表（支持 `q` 搜索、`sort=last_seen_at|event_count|first_seen_at`、`version`、分页）。
  - `GET /v1/admin/telemetry/install`：单台设备档案、近期活跃日与最新事件时间线（参数：`install_id`、`limit<=200`）。
  - `GET /v1/admin/telemetry/ips`：IP 与地理/ASN/运营商聚合表（含独立安装数、事件数、错误数、最近上报时间）。
- `GET /admin/telemetry`：模块化零构建单页管理看板（源码位于 `services/feedback/dashboard/`，零外部 CDN/字体/脚本，每请求随机 nonce CSP、`X-Frame-Options: DENY`、`X-Content-Type-Options: nosniff`、`Cache-Control: no-store`、`X-Robots-Tag: noindex, nofollow`）。采用 Apple / macOS 卡片风与左侧紧凑侧边栏，支持浅色 / 深色 / 跟随系统切换与 URL 状态同步，包含「实时概览」「版本与留存」「功能稳定性」「用户与生态（内置标准中国 34 省 + 南海诸岛离线 SVG 热力图与下钻）」「排查中心（原始事件 / 设备档案 / IP 聚合）」五个视图及右侧滑出检查器抽屉。

## 部署

### 1. 反馈仓库和标签

反馈仓库为 `devhunk/GoCo`（Public）。Worker 会自动创建缺失标签；建议预先准备：

`source/app-feedback`、`platform/ios`、`platform/watchos`、`type/bug`、`type/feature`、`status/triage`、`status/in-progress`、`status/blocked`、`status/resolved`、`playback`、`sync-offline`、`search-lyrics`、`account-plugin`、`enhancement`、`other`、`in-app-feedback`。

### 2. GitHub Token

创建 Fine-grained PAT，仅授权 `devhunk/GoCo`：

- `Issues`: Read and write
- 如需要读取 Issue timeline 和 Commit：`Issues` 与仓库元数据读取权限

### 3. KV 与 Secrets

Worker 绑定 `RATE_LIMIT_KV`，同时存储限流、重放保护、challenge、私密留言和 APNs 推送注册数据：

```bash
cd services/feedback
npx wrangler secret put GITHUB_TOKEN
# GitHub Webhook 的签名 secret
npx wrangler secret put GITHUB_WEBHOOK_SECRET
# 旧提交接口仍使用客户端内置的 FEEDBACK_SIGNING_SECRET；可保留兼容旧版本
npx wrangler secret put FEEDBACK_SIGNING_SECRET
# 服务端专用：签发 challenge，不能复用客户端内置密钥
npx wrangler secret put FEEDBACK_CHALLENGE_SECRET
# 服务端专用：签发工单 capability token；未配置时回退到 FEEDBACK_CHALLENGE_SECRET
npx wrangler secret put FEEDBACK_TICKET_SECRET
# 仅管理私密留言接口需要
npx wrangler secret put FEEDBACK_ADMIN_TOKEN
# APNs token-based auth（.p8）：Key ID、Team ID、原始 PEM 或 base64 PEM
npx wrangler secret put APNS_KEY_ID
npx wrangler secret put APNS_TEAM_ID
npx wrangler secret put APNS_PRIVATE_KEY
```

旧接口使用 `FEEDBACK_SIGNING_SECRET`，客户端构建时注入同名的 `GOCO_FEEDBACK_SIGNING_SECRET`；新的 challenge/工单接口不复用这个客户端密钥。`FEEDBACK_CHALLENGE_SECRET` 和 `FEEDBACK_TICKET_SECRET` 必须只保存在 Worker Secret 中。生产环境应设置 `FEEDBACK_POW_BITS`（建议 12–16）并限制 KV 访问权限。

`FEEDBACK_TICKET_SECRET` 用于生成可验证的工单 capability token；轮换它会让旧客户端保存的工单凭据失效，轮换前需要保留旧密钥或提供迁移。

### 4. GitHub Webhook 配置

在 `devhunk/GoCo` 仓库 Settings → Webhooks 添加 Webhook：

- Payload URL：`https://feedback.goco.iodevo.com/v1/github/webhook`
- Content type：`application/json`
- Secret：与 Worker 的 `GITHUB_WEBHOOK_SECRET` 一致
- 事件：`Issues`、`Issue comments`
- 确认 `repository.full_name` 与 Worker 的 `GITHUB_REPO` 一致

Webhook 签名缺失或错误时返回 `401`；Worker 未配置 `GITHUB_WEBHOOK_SECRET` 时返回 `503`。

### 5. APNs 配置

- `APNS_KEY_ID`：Apple Developer APNs Auth Key 的 Key ID
- `APNS_TEAM_ID`：Apple Developer Team ID
- `APNS_PRIVATE_KEY`：`.p8` 原始 PEM，或对 PEM 文本做 base64 后的字符串
- `APNS_IOS_TOPIC`：默认 `com.iodevo.goco`
- `APNS_WATCHOS_TOPIC`：默认 `com.iodevo.goco.watchkitapp`

`APNS_IOS_TOPIC`、`APNS_WATCHOS_TOPIC` 可作为 Worker 变量或 Secret 设置；不设置时使用默认 Bundle ID。设备注册的 `environment` 决定请求 `api.push.apple.com`（production）或 `api.sandbox.push.apple.com`（sandbox）。

### 6. 应用更新检测环境变量

- `APP_STORE_URL`：可选，HTTPS 且 host 仅限 `apps.apple.com` 或 `itunes.apple.com`。
- `TESTFLIGHT_URL`：可选，HTTPS 且 host 仅限 `testflight.apple.com`。
- `UPDATE_CACHE_TTL_SECONDS`：可选，默认 `300`，范围 `60`–`3600`。

两个 URL 均留空（例如仅内部 TestFlight、无公开外测链接）即可直接部署；客户端会自动提醒前往 TestFlight 更新（iOS 端提供 `itms-beta://` 快捷打开 TestFlight）。

可在 `wrangler.jsonc` 的 `vars` 中配置（注意保持严格 JSON，不要写注释），或在 Cloudflare 控制台 / `wrangler` 环境变量中覆盖。

### 7. 遥测 D1 数据库与 Secrets

```bash
cd services/feedback
# 首次创建 D1 数据库后，将返回的 database_id 填入 wrangler.jsonc
npx wrangler d1 create goco-telemetry
# 本地 / 远端执行表结构迁移（migrations/0001_telemetry.sql）
npx wrangler d1 migrations apply goco-telemetry --local
npx wrangler d1 migrations apply goco-telemetry --remote

# 可选：独立遥测签名密钥（未配置时回退 FEEDBACK_SIGNING_SECRET）
npx wrangler secret put TELEMETRY_SIGNING_SECRET
# 推荐：独立遥测看板登录密码（与反馈管理令牌隔离）
npx wrangler secret put TELEMETRY_DASHBOARD_PASSWORD
# 可选：独立遥测管理令牌（未配置时回退 FEEDBACK_ADMIN_TOKEN）
npx wrangler secret put TELEMETRY_ADMIN_TOKEN
```

### 7.1 赞助权益云控与激活码（D1 + Ed25519）

新增迁移 `migrations/0002_sponsor.sql`，配置 `SPONSOR_ED25519_PRIVATE_KEY`（32 字节原始 seed 的 64-hex/base64/base64url，或 PKCS#8 PEM）用于签发无状态 `lease_token` 与 `config_token`（格式 `<payload_b64url>.<sig_b64url>`，对 `UTF8(payload_b64url)` 签名）。

- 客户端接口（除 `/config` 外需携带 `X-GoCo-Sponsor-Device-ID: <64-hex>`）：
  - `GET /v1/sponsor/config`
  - `POST /v1/sponsor/redeem`（激活码 `GOCO-XXXX-XXXX-XXXX`，DB 仅存 SHA-256 与末四位；15 分钟内失败 10 次触发 429 锁定 15 分钟）
  - `POST /v1/sponsor/refresh`
  - `POST /v1/sponsor/trial/start` 与 `POST /v1/sponsor/trial/legacy-grace`（单设备互斥）
  - `GET /v1/sponsor/devices`、`DELETE /v1/sponsor/devices/:device_id`
- 管理接口（复用 `authenticateAdmin`）：`/v1/admin/sponsor/{overview,config,codes/generate,codes,codes/:id/revoke,subscribers,subscribers/:id/extend,subscribers/:id/devices/unbind,subscribers/:id/revoke}`；更新云控配置时同步写入 `RATE_LIMIT_KV` 键 `goco:sponsor:config`。
- 管理看板 `/admin/telemetry` 内置「赞助管理」页签（云控中心 / 发码工作台 / 激活码库 / 订阅与设备）。

```bash
cd services/feedback
npx wrangler d1 migrations apply goco-telemetry --remote
npx wrangler secret put SPONSOR_ED25519_PRIVATE_KEY
```

### 8. 本地测试与发布

```bash
node --test services/feedback/*.test.mjs

cd services/feedback
npx wrangler deploy
curl -sS https://feedback.goco.iodevo.com/health
```

客户端构建会从 `Config/LocalSecrets.xcconfig` 或 CI Secret 读取反馈签名密钥。不要把真实密钥写入仓库、截图或反馈正文。

## 客户端行为

- 安装级凭据保存在 `Application Support/<namespace>/FeedbackDevice/credential`，排除备份，权限 `0600`；损坏时不会覆盖旧凭据。
- 工单缓存保存在 `Application Support/<namespace>/Feedback/tickets.json`，记录工单 token、状态、评论基线、关联提交 ID 和提交时的结构化字段。
- iPhone 与 Apple Watch 通过 WatchConnectivity 同步最近工单和安装凭据；手表启动时拉取，提交反馈、评论或刷新工单后回传，iPhone 本机工单变化也会推送到手表。
- 启动和手动刷新未关闭工单；状态变化、开发者回复、关联 Commit 仍会在拉取后触发本地通知（需用户授权）。注册 APNs 后，开发者回复、已解决和关闭事件由反馈 Worker 通过远端推送发出，已由远程覆盖的事件不再重复生成本地通知；处理中状态和关联 Commit 继续使用本地通知。
- 客户端在提交前对正文、补充字段、日志做基础脱敏；日志只发送尾部摘录，默认不收集附件或截图。
- 开发者私密留言只保存在反馈服务，不进入 GitHub、聊天记录或公开工单。
