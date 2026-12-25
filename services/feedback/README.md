# GoCo 反馈服务（Cloudflare Worker）

将 GoCo 客户端（iOS / watchOS / macOS）提交的用户反馈安全转发为私有 GitHub 仓库的 Issue，客户端不持有任何 GitHub Token。

## 架构

```text
GoCo App (iOS / watchOS / macOS)
  └─ POST https://feedback.goco.iodevo.com/v1/feedback
       └─ Cloudflare Worker (goco-feedback)
            ├─ 请求体流式限长（64 KiB）
            ├─ 可选 HMAC-SHA256 签名校验（±600s）
            ├─ 字段与分类白名单校验
            ├─ Cloudflare KV 限流与 5 分钟去重（可选绑定）
            └─ POST https://api.github.com/repos/devhunk/GoCo-feedback/issues
```

## 接口规范

### `GET /health`（或 `GET /`）

返回服务状态与配置情况：

```json
{
  "ok": true,
  "service": "goco-feedback",
  "repo": "devhunk/GoCo-feedback",
  "configured": true,
  "signingRequired": false
}
```

### `POST /v1/feedback`

请求体 JSON 字段：

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `category` | 是 | `playback` / `syncOffline` / `searchLyrics` / `accountPlugin` / `suggestion` / `other` |
| `categoryTitle` | 否 | 客户端展示名（服务端按分类映射表覆写） |
| `message` | 是 | 反馈正文，去首尾空白后 1–2000 字符 |
| `contact` | 否 | 联系方式，去首尾空白后 <= 120 字符 |
| `clientID` | 否 | 匿名 UUID，用于按客户端小时限流 |
| `diagnostics` | 是 | 包含 `platform`（`watchos` / `ios` / `macos`）、`deviceModel`、`osVersion`、`appVersion`、`appBuild`、`gitCommit`、`verboseLoggingEnabled`、`extra` |
| `runLogExcerpt` | 否 | 脱敏运行日志尾部摘录，<= 36000 字符 |
| `runLogTruncated` | 否 | 日志是否已截断 |
| `submittedAt` | 否 | 客户端 ISO-8601 时间戳 |

可选签名请求头（当 Worker 配置了 `FEEDBACK_SIGNING_SECRET` 时必填）：

- `X-GoCo-Timestamp`: Unix 秒级时间戳字符串（允许偏差 ±600s）
- `X-GoCo-Signature`: `sha256=<64位小写hex>`，对 `"{timestamp}." + rawBodyBytes` 计算 HMAC-SHA256

响应状态码：

| 状态码 | 说明 |
| --- | --- |
| `201` | `{ "ok": true, "issueNumber": 123, "receivedAt": "..." }` |
| `400` | JSON 无效或字段校验失败 |
| `401` | 签名缺失、过期或校验失败 |
| `413` | 请求体超过 64 KiB |
| `429` | 触发限流或 5 分钟重复提交（带 `Retry-After` 响应头） |
| `502` | GitHub API 返回异常 |
| `503` | 未配置 `GITHUB_TOKEN` 或无法连接 GitHub API |

## 部署准备

### 1. 创建私有仓库

在 GitHub 上创建 **Private** 仓库：`devhunk/GoCo-feedback`。

建议提前创建或按需使用以下标签（GitHub API 也会自动创建缺失标签）：
`watchos`、`ios`、`macos`、`playback`、`sync-offline`、`search-lyrics`、`account-plugin`、`enhancement`、`other`、`in-app-feedback`。

### 2. 创建最小权限 Fine-grained PAT

进入 GitHub **Settings → Developer settings → Personal access tokens → Fine-grained tokens → Generate new token**：

- **Repository access**: 选择 **Only select repositories**，仅勾选 `devhunk/GoCo-feedback`
- **Repository permissions**:
  - `Issues`: **Read and write**
  - 其他权限保持 **No access**（无需 `Contents` 等权限）
- 按团队习惯设置有效期并及时轮换。

### 3. 创建 KV 命名空间（限流与去重）

```bash
cd services/feedback
npx wrangler kv namespace create RATE_LIMIT_KV
```

将输出的 `id` 填入 `wrangler.jsonc` 中的 `kv_namespaces[0].id`（替换 `REPLACE_WITH_KV_ID`）。

### 4. 配置 Secrets

通过 Wrangler CLI 配置：

```bash
cd services/feedback
npx wrangler secret put GITHUB_TOKEN
# 可选：启用请求签名校验时配置（须与客户端构建配置一致）
npx wrangler secret put FEEDBACK_SIGNING_SECRET
```

或在 **Cloudflare Dashboard → Workers & Pages → goco-feedback → Settings → Variables and Secrets** 中添加：

- `GITHUB_TOKEN`（Secret，必填）
- `FEEDBACK_SIGNING_SECRET`（Secret，可选）

### 5. 本地测试

```bash
node --test services/feedback/worker.test.mjs
```

### 6. 发布

```bash
cd services/feedback
npx wrangler deploy
```

部署后验证：

```bash
curl -sS https://feedback.goco.iodevo.com/health
```
