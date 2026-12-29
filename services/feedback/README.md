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
  └─ DELETE /v1/push/registrations     删除平台注册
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

### 7. 本地测试与发布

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
