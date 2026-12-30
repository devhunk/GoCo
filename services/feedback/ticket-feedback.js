import { deleteLogAttachment, storeLogAttachment } from "./log-attachment.js";

const MAX_BODY_BYTES = 128 * 1024;
const MAX_COMMENT_BODY_BYTES = 16 * 1024;
const MAX_DEVICE_MESSAGE_RESPONSE_BYTES = 32 * 1024;
const MAX_DEVICE_MESSAGE_RESPONSES = 50;
const MAX_DEVICE_MESSAGE_ANSWERS = 20;
const MAX_DEVICE_MESSAGE_SELECTED_OPTIONS = 30;
const MAX_DEVICE_MESSAGE_OTHER_TEXT_CHARS = 2000;
const DEVICE_MESSAGE_TTL_SECONDS = 90 * 24 * 60 * 60;
const DEVICE_MESSAGE_RESPONSE_TTL_SECONDS = 180 * 24 * 60 * 60;
const COMMENT_RATE_LIMIT_DEVICE_HOURLY = 20;
const COMMENT_RATE_LIMIT_IP_HOURLY = 60;
const COMMENT_RATE_LIMIT_ISSUE_HOURLY = 15;
const DEVICE_MESSAGE_RATE_LIMIT_DEVICE_HOURLY = 60;
const DEVICE_MESSAGE_RATE_LIMIT_IP_HOURLY = 120;
const CHALLENGE_TTL_SECONDS = 120;
const SIGNATURE_TOLERANCE_SECONDS = 600;
const REPLAY_TTL_SECONDS = 900;
const DEFAULT_POW_BITS = 12;
const MAX_TITLE_LENGTH = 120;
const MAX_DETAIL_LENGTH = 4000;
const MAX_LOG_LINES = 700;
const MAX_ISSUE_BODY_LENGTH = 60000;

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder("utf-8", { fatal: true });

const CATEGORY_MAP = Object.freeze({
  playback: Object.freeze({ title: "播放异常", label: "playback" }),
  syncOffline: Object.freeze({ title: "同步与离线", label: "sync-offline" }),
  searchLyrics: Object.freeze({ title: "搜索与歌词", label: "search-lyrics" }),
  accountPlugin: Object.freeze({ title: "账号与插件", label: "account-plugin" }),
  suggestion: Object.freeze({ title: "功能建议", label: "enhancement" }),
  other: Object.freeze({ title: "其他问题", label: "other" }),
});

function jsonResponse(payload, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "no-store",
      ...extraHeaders,
    },
  });
}

function isPlainObject(value) {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function getSecret(value) {
  return typeof value === "string" ? value.trim() : "";
}

function getRepo(env) {
  const value = typeof env?.GITHUB_REPO === "string" ? env.GITHUB_REPO.trim() : "";
  return value || "devhunk/GoCo";
}

function countChars(value) {
  return Array.from(value).length;
}

function truncateChars(value, limit) {
  const chars = Array.from(value);
  if (chars.length <= limit) return value;
  if (limit <= 1) return chars.slice(0, limit).join("");
  return `${chars.slice(0, limit - 1).join("")}…`;
}

function sanitizeText(value, maxChars = 4000) {
  if (typeof value !== "string") return "";
  return truncateChars(
    value
      .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "")
      .trim(),
    maxChars,
  );
}

function sanitizeControlChars(value) {
  return String(value).replace(/[\u0000-\u001F\u007F]/g, "");
}

function bytesToHex(bytes) {
  let output = "";
  for (const byte of new Uint8Array(bytes)) {
    output += byte.toString(16).padStart(2, "0");
  }
  return output;
}

function hexToBytes(hex) {
  const bytes = new Uint8Array(hex.length / 2);
  for (let i = 0; i < bytes.length; i += 1) {
    bytes[i] = Number.parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return bytes;
}

function bytesToBase64Url(bytes) {
  let binary = "";
  for (const byte of new Uint8Array(bytes)) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function base64UrlToBytes(value) {
  const padded = value.replace(/-/g, "+").replace(/_/g, "/")
    + "=".repeat((4 - (value.length % 4)) % 4);
  const binary = atob(padded);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

function randomHex(bytes = 16) {
  const buffer = new Uint8Array(bytes);
  crypto.getRandomValues(buffer);
  return bytesToHex(buffer);
}

async function sha256Hex(input) {
  const data = typeof input === "string" ? textEncoder.encode(input) : input;
  return bytesToHex(await crypto.subtle.digest("SHA-256", data));
}

async function hmacBytes(secret, input) {
  const key = await crypto.subtle.importKey(
    "raw",
    textEncoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const data = typeof input === "string" ? textEncoder.encode(input) : input;
  return new Uint8Array(await crypto.subtle.sign("HMAC", key, data));
}

async function hmacHex(secret, input) {
  return bytesToHex(await hmacBytes(secret, input));
}

function constantTimeEqualStrings(lhs, rhs) {
  if (lhs.length !== rhs.length) return false;
  let difference = 0;
  for (let i = 0; i < lhs.length; i += 1) {
    difference |= lhs.charCodeAt(i) ^ rhs.charCodeAt(i);
  }
  return difference === 0;
}

function hasLeadingZeroBits(bytes, bits) {
  let remaining = bits;
  for (const byte of bytes) {
    if (remaining <= 0) return true;
    if (remaining >= 8) {
      if (byte !== 0) return false;
      remaining -= 8;
    } else {
      const mask = 0xFF << (8 - remaining);
      return (byte & mask) === 0;
    }
  }
  return remaining <= 0;
}

async function readBodyWithLimit(request, maxBytes = MAX_BODY_BYTES) {
  const declared = request.headers.get("content-length");
  if (declared !== null && /^\d+$/.test(declared.trim())) {
    if (Number.parseInt(declared, 10) > maxBytes) {
      try {
        await request.body?.cancel();
      } catch {
        // best effort
      }
      return { ok: false };
    }
  }
  if (!request.body) return { ok: true, bytes: new Uint8Array(0) };
  const reader = request.body.getReader();
  const chunks = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (!value || value.byteLength === 0) continue;
      total += value.byteLength;
      if (total > maxBytes) {
        try {
          await reader.cancel();
        } catch {
          // best effort
        }
        return { ok: false };
      }
      chunks.push(value);
    }
  } finally {
    try {
      reader.releaseLock();
    } catch {
      // already released
    }
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return { ok: true, bytes };
}

function parseJSON(bytes) {
  try {
    return { ok: true, value: JSON.parse(textDecoder.decode(bytes)) };
  } catch {
    return { ok: false };
  }
}

function clientIP(headers) {
  return (headers.get("CF-Connecting-IP")
    || headers.get("EO-Connecting-IP")
    || headers.get("X-Forwarded-For")?.split(",")[0]
    || "unknown").trim();
}

function powBits(env) {
  const configured = Number.parseInt(String(env?.FEEDBACK_POW_BITS || ""), 10);
  if (Number.isFinite(configured)) return Math.min(20, Math.max(0, configured));
  return DEFAULT_POW_BITS;
}

async function createChallenge(request, env, nowSeconds) {
  const signingSecret = getSecret(env.FEEDBACK_CHALLENGE_SECRET);
  if (!signingSecret) {
    return jsonResponse({ error: "反馈服务尚未配置 challenge 密钥" }, 503);
  }
  const payload = {
    v: 1,
    id: randomHex(16),
    secret: randomHex(32),
    nonce: randomHex(16),
    bits: powBits(env),
    salt: randomHex(16),
    exp: nowSeconds + CHALLENGE_TTL_SECONDS,
    ip: await sha256Hex(clientIP(request.headers)),
  };
  const body = bytesToBase64Url(textEncoder.encode(JSON.stringify(payload)));
  const signature = bytesToBase64Url(await hmacBytes(signingSecret, body));
  const challengeID = `${body}.${signature}`;
  return jsonResponse({
    challenge_id: challengeID,
    client_secret: payload.secret,
    nonce: payload.nonce,
    pow_bits: payload.bits,
    pow_salt: payload.salt,
    expires_at: new Date(payload.exp * 1000).toISOString(),
  });
}

async function decodeChallenge(challengeID, env, request, nowSeconds) {
  const signingSecret = getSecret(env.FEEDBACK_CHALLENGE_SECRET);
  if (!signingSecret) return { ok: false, status: 503, error: "反馈服务尚未配置 challenge 密钥" };
  if (typeof challengeID !== "string" || !challengeID.includes(".")) {
    return { ok: false, status: 401, error: "缺少或无效的反馈 challenge" };
  }
  const separator = challengeID.lastIndexOf(".");
  const encoded = challengeID.slice(0, separator);
  const suppliedSignature = challengeID.slice(separator + 1);
  const expectedSignature = bytesToBase64Url(await hmacBytes(signingSecret, encoded));
  if (!constantTimeEqualStrings(suppliedSignature, expectedSignature)) {
    return { ok: false, status: 401, error: "反馈 challenge 校验失败" };
  }
  let payload;
  try {
    payload = JSON.parse(textDecoder.decode(base64UrlToBytes(encoded)));
  } catch {
    return { ok: false, status: 401, error: "反馈 challenge 已损坏" };
  }
  if (!isPlainObject(payload)
    || payload.v !== 1
    || typeof payload.secret !== "string"
    || typeof payload.nonce !== "string"
    || !Number.isFinite(payload.exp)) {
    return { ok: false, status: 401, error: "反馈 challenge 数据无效" };
  }
  if (Number(payload.exp) <= nowSeconds) {
    return { ok: false, status: 401, error: "反馈 challenge 已过期，请重试" };
  }
  const currentIP = await sha256Hex(clientIP(request.headers));
  if (payload.ip !== currentIP) {
    return { ok: false, status: 401, error: "反馈 challenge 与当前网络不匹配" };
  }
  return { ok: true, payload };
}

async function verifySignedRequest(request, rawBody, path, env, nowSeconds) {
  const challengeID = request.headers.get("X-GoCo-Challenge-Id") || "";
  const decoded = await decodeChallenge(challengeID, env, request, nowSeconds);
  if (!decoded.ok) return decoded;
  const challenge = decoded.payload;

  const timestamp = request.headers.get("X-GoCo-Timestamp") || "";
  if (!/^\d+$/.test(timestamp)
    || Math.abs(nowSeconds - Number(timestamp)) > SIGNATURE_TOLERANCE_SECONDS) {
    return { ok: false, status: 401, error: "请求时间戳无效或已过期" };
  }
  const suppliedSignature = (request.headers.get("X-GoCo-Signature") || "")
    .replace(/^sha256=/, "");
  if (!/^[0-9a-f]{64}$/.test(suppliedSignature)) {
    return { ok: false, status: 401, error: "缺少或无效的请求签名" };
  }
  const bodyHash = await sha256Hex(rawBody);
  const signingText = [
    request.method.toUpperCase(),
    path,
    timestamp,
    bodyHash,
    challenge.nonce,
  ].join("\n");
  const expectedSignature = await hmacHex(challenge.secret, signingText);
  if (!constantTimeEqualStrings(suppliedSignature, expectedSignature)) {
    return { ok: false, status: 401, error: "请求签名校验失败" };
  }

  const bits = Number(challenge.bits || 0);
  if (bits > 0) {
    const nonce = request.headers.get("X-GoCo-PoW-Nonce") || "";
    const suppliedHash = request.headers.get("X-GoCo-PoW-Hash") || "";
    const suppliedBits = Number.parseInt(request.headers.get("X-GoCo-PoW-Bits") || "", 10);
    if (!nonce || !/^[0-9a-f]{64}$/.test(suppliedHash) || suppliedBits !== bits) {
      return { ok: false, status: 401, error: "缺少或无效的工作量证明" };
    }
    const powText = [
      request.method.toUpperCase(),
      path,
      timestamp,
      bodyHash,
      challengeID,
      challenge.salt || "",
      nonce,
    ].join("\n");
    const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", textEncoder.encode(powText)));
    const actualHash = bytesToHex(digest);
    if (!constantTimeEqualStrings(suppliedHash, actualHash)
      || !hasLeadingZeroBits(digest, bits)) {
      return { ok: false, status: 401, error: "工作量证明校验失败" };
    }
  }

  if (env.RATE_LIMIT_KV) {
    const replayKey = `goco:feedback:replay:${await sha256Hex(`${challenge.id}:${timestamp}:${suppliedSignature}`)}`;
    if (await env.RATE_LIMIT_KV.get(replayKey)) {
      return { ok: false, status: 409, error: "请求已被使用，请勿重放" };
    }
    await env.RATE_LIMIT_KV.put(replayKey, "1", {
      expirationTtl: REPLAY_TTL_SECONDS,
    });
  }
  return { ok: true, challenge };
}

function parseDeviceAuth(headers) {
  const authorization = headers.get("Authorization") || "";
  const match = /^Bearer ([0-9a-f]{64})$/.exec(authorization.trim());
  const deviceID = (headers.get("X-GoCo-Device-ID") || "").trim();
  if (!match || !/^[0-9a-f]{64}$/.test(deviceID)) {
    return null;
  }
  return {
    token: match[1],
    deviceID,
  };
}

async function verifyDeviceAuth(headers) {
  const auth = parseDeviceAuth(headers);
  if (!auth) return null;
  const derivedID = await sha256Hex(hexToBytes(auth.token));
  if (!constantTimeEqualStrings(derivedID, auth.deviceID)) return null;
  return auth;
}

async function ticketToken(env, issueNumber, deviceID) {
  const secret = getSecret(env.FEEDBACK_TICKET_SECRET)
    || getSecret(env.FEEDBACK_CHALLENGE_SECRET);
  if (!secret) return "";
  return hmacHex(secret, `ticket:${issueNumber}:${deviceID}`);
}

async function verifyTicketCapability(env, issueNumber, deviceID, supplied) {
  if (typeof supplied !== "string" || !/^[0-9a-f]{64}$/.test(supplied)) {
    return false;
  }
  const expected = await ticketToken(env, issueNumber, deviceID);
  return Boolean(expected) && constantTimeEqualStrings(expected, supplied);
}

function neutralizeDirectives(value) {
  return value
    .replace(/(^|[^A-Za-z0-9._%+-])@([A-Za-z0-9](?:[A-Za-z0-9-]{0,38}))/g, "$1@\u200b$2")
    .replace(
      /\b(close[sd]?|fix(?:e[sd])?|resolve[sd]?)(\s+)((?:[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)?#\d+|GH-\d+)/gi,
      "$1\u200b$2$3",
    )
    .replace(/^(\s*)\/([a-z]+)/gim, "$1\u200b/$2");
}

function sanitizeIssueProse(value) {
  return neutralizeDirectives(
    value
      .replace(/\r\n?/g, "\n")
      .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/```+/g, "'''")
      .replace(/~~~+/g, "'''")
      .replace(/^(\s*)(#{1,6}\s)/gm, "$1\\$2"),
  );
}

function escapeTableCell(value) {
  if (value === null || value === undefined) return "-";
  const text = String(value)
    .replace(/\r?\n/g, " ")
    .replace(/[\u0000-\u001F\u007F]/g, "")
    .replace(/\\/g, "\\\\")
    .replace(/\|/g, "\\|")
    .replace(/`/g, "\\`")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .trim();
  return text || "-";
}

function validateIssuePayload(raw) {
  if (!isPlainObject(raw)) return { ok: false, error: "反馈数据格式无效" };
  const type = typeof raw.type === "string" ? raw.type.trim().toLowerCase() : "";
  if (type !== "bug" && type !== "suggestion") {
    return { ok: false, error: "反馈类型仅支持 bug 或 suggestion" };
  }
  const category = typeof raw.category === "string" && raw.category.trim()
    ? raw.category.trim()
    : type;
  if (!CATEGORY_MAP[category]) {
    return { ok: false, error: "反馈分类无效" };
  }
  const title = sanitizeText(raw.title, MAX_TITLE_LENGTH + 1);
  if (countChars(title) === 0 || countChars(title) > MAX_TITLE_LENGTH) {
    return { ok: false, error: "反馈标题长度必须在 1 到 120 字符之间" };
  }
  const detail = sanitizeText(raw.detail, MAX_DETAIL_LENGTH + 1);
  if (countChars(detail) === 0 || countChars(detail) > MAX_DETAIL_LENGTH) {
    return { ok: false, error: "反馈正文不能为空且不能超过 4000 字符" };
  }
  const optional = {};
  for (const key of ["reproduction_steps", "expected_behavior", "actual_behavior", "extra_context"]) {
    const value = raw[key];
    if (value !== undefined && value !== null && typeof value !== "string") {
      return { ok: false, error: "反馈补充字段格式无效" };
    }
    optional[key] = sanitizeText(value || "", MAX_DETAIL_LENGTH);
  }
  if (!isPlainObject(raw.environment)) {
    return { ok: false, error: "缺少环境信息" };
  }
  const env = {};
  for (const key of [
    "platform",
    "appVersion",
    "appBuild",
    "gitCommitHash",
    "distributionChannel",
    "osVersion",
    "deviceModel",
    "localeIdentifier",
    "timezoneIdentifier",
  ]) {
    env[key] = sanitizeText(raw.environment[key] || "", 160);
  }
  if (!env.platform) env.platform = "unknown";
  const submittedAt = sanitizeText(raw.submitted_at || "", 160);
  const logsTruncated = Array.isArray(raw.logs) && raw.logs.length > MAX_LOG_LINES;
  const logs = Array.isArray(raw.logs)
    ? raw.logs.slice(0, MAX_LOG_LINES).map((line) => sanitizeText(line, 2000)).filter(Boolean)
    : [];
  return {
    ok: true,
    value: {
      type,
      category,
      title,
      detail,
      optional,
      environment: env,
      submittedAt,
      logs,
      logsTruncated,
    },
  };
}

function validateComment(raw) {
  if (!isPlainObject(raw) || typeof raw.body !== "string") {
    return { ok: false, error: "评论内容格式无效" };
  }
  const body = sanitizeText(raw.body, MAX_DETAIL_LENGTH + 1);
  if (!body || countChars(body) > MAX_DETAIL_LENGTH) {
    return { ok: false, error: "评论内容不能为空且不能超过 4000 字符" };
  }
  return { ok: true, body: neutralizeDirectives(body) };
}

function categoryTitle(category) {
  return CATEGORY_MAP[category]?.title || "其他问题";
}

function platformTag(platform) {
  const normalized = String(platform || "").toLowerCase();
  if (normalized === "ios") return "iOS";
  if (normalized === "watchos") return "watchOS";
  if (normalized === "macos") return "macOS";
  return "Unknown";
}

function buildIssueTitle(feedback) {
  const summary = truncateChars(sanitizeControlChars(feedback.title).replace(/\s+/g, " "), 60);
  return `[${platformTag(feedback.environment.platform)}][${categoryTitle(feedback.category)}] ${summary}`;
}

function buildIssueLabels(feedback) {
  const platform = String(feedback.environment.platform || "unknown").toLowerCase();
  const safePlatform = ["ios", "watchos", "macos"].includes(platform) ? platform : "unknown";
  const typeLabel = feedback.type === "suggestion" ? "feature" : "bug";
  return [
    "source/app-feedback",
    `platform/${safePlatform}`,
    `type/${typeLabel}`,
    `status/triage`,
    CATEGORY_MAP[feedback.category]?.label || "other",
    "in-app-feedback",
  ];
}

function buildIssueBody(feedback, receivedAt, deviceID, logAttachment = null) {
  const headLines = [
    "## 反馈内容",
    "",
    sanitizeIssueProse(feedback.detail),
  ];
  const fields = [
    ["可复现步骤", feedback.optional.reproduction_steps],
    ["预期行为", feedback.optional.expected_behavior],
    ["实际行为", feedback.optional.actual_behavior],
    ["补充信息", feedback.optional.extra_context],
  ];
  for (const [label, value] of fields) {
    if (value) headLines.push("", `## ${label}`, "", sanitizeIssueProse(value));
  }
  const env = feedback.environment;
  const truncationMarker = "...（日志过长，已截断较早内容）...";
  headLines.push(
    "",
    "## 环境信息",
    "",
    "| 字段 | 值 |",
    "| --- | --- |",
    `| 平台 | ${escapeTableCell(platformTag(env.platform))} (\`${escapeTableCell(env.platform)}\`) |`,
    `| 反馈类型 | ${escapeTableCell(feedback.type)} |`,
    `| 分类 | ${escapeTableCell(categoryTitle(feedback.category))} (\`${escapeTableCell(feedback.category)}\`) |`,
    `| 应用版本 | ${escapeTableCell(env.appVersion)} |`,
    `| 构建号 | ${escapeTableCell(env.appBuild)} |`,
    `| Git 提交 | ${escapeTableCell(env.gitCommitHash)} |`,
    `| 分发渠道 | ${escapeTableCell(env.distributionChannel)} |`,
    `| 系统版本 | ${escapeTableCell(env.osVersion)} |`,
    `| 设备型号 | ${escapeTableCell(env.deviceModel)} |`,
    `| 语言 | ${escapeTableCell(env.localeIdentifier)} |`,
    `| 时区 | ${escapeTableCell(env.timezoneIdentifier)} |`,
    `| 客户端提交时间 | ${escapeTableCell(feedback.submittedAt || "-")} |`,
    `| 服务端接收时间 | ${escapeTableCell(receivedAt)} |`,
    `| 设备 ID | \`${escapeTableCell(deviceID.slice(0, 12))}…\` |`,
  );
  const tailLines = [
    "",
    `<!-- goco-feedback:device-id:${deviceID} -->`,
    `<!-- goco-feedback:category:${feedback.category} -->`,
  ];
  if (feedback.logs.length === 0) {
    return [...headLines, ...tailLines].join("\n");
  }
  if (logAttachment) {
    const attachmentLines = [
      "",
      "## 运行日志",
      "",
      `📎 [下载日志文件 \`${logAttachment.fileName}\`](${logAttachment.url})`,
      "",
      "点击链接即可下载 `.json` 日志文件。",
    ];
    return [...headLines, ...attachmentLines, ...tailLines].join("\n");
  }
  const safeLogs = feedback.logs.map((line) => line.replace(/```+/g, "'''").replace(/~~~+/g, "'''"));
  const logSections = (truncated) => ({
    head: [
      "",
      "<details>",
      `<summary>运行日志${truncated ? "（已截断）" : ""}</summary>`,
      "",
      "```text",
    ],
    tail: ["```", "", "</details>"],
  });
  const worstSections = logSections(true);
  const baseLength = [...headLines, ...worstSections.head, ...worstSections.tail, ...tailLines].join("\n").length;
  const budget = MAX_ISSUE_BODY_LENGTH - baseLength - truncationMarker.length - 2;
  const keptReversed = [];
  let used = 0;
  for (let index = safeLogs.length - 1; index >= 0; index -= 1) {
    const line = safeLogs[index];
    const cost = line.length + 1;
    if (used + cost > budget) break;
    keptReversed.push(line);
    used += cost;
  }
  let kept = keptReversed.reverse();
  if (kept.length < safeLogs.length) {
    kept = [truncationMarker, ...kept];
  }
  const { head, tail } = logSections(kept.includes(truncationMarker));
  return [...headLines, ...head, ...kept, ...tail, ...tailLines].join("\n");
}

async function githubFetch(env, path, init = {}) {
  const token = getSecret(env.GITHUB_TOKEN);
  if (!token) return null;
  return fetch(`https://api.github.com/repos/${getRepo(env)}${path}`, {
    ...init,
    headers: {
      Authorization: `Bearer ${token}`,
      Accept: "application/vnd.github+json",
      "X-GitHub-Api-Version": "2022-11-28",
      "Content-Type": "application/json",
      "User-Agent": "GoCo-Feedback-Worker/2.0",
      ...(init.headers || {}),
    },
  });
}

async function decrementCounterKey(kv, key, ttl) {
  if (!kv || !key) return;
  try {
    const current = Number.parseInt(String(await kv.get(key) || "0"), 10) || 0;
    const next = current - 1;
    if (next <= 0) {
      await kv.delete?.(key);
    } else {
      await kv.put(key, String(next), { expirationTtl: ttl });
    }
  } catch {
    // Best effort rollback.
  }
}

async function enforceFeedbackRateLimit(request, env, deviceID, dedupInput, nowSeconds) {
  const kv = env.RATE_LIMIT_KV;
  if (!kv) return { ok: true, rollback: async () => {} };
  const ipHash = await sha256Hex(clientIP(request.headers));
  const hourBucket = Math.floor(nowSeconds / 3600);
  const ipKey = `goco:feedback:rate:ip:${ipHash}:${hourBucket}`;
  const deviceKey = `goco:feedback:rate:device:${deviceID}:${hourBucket}`;
  const dedupKey = `goco:feedback:dedup:${await sha256Hex(`${deviceID}:${dedupInput}`)}`;
  if (await kv.get(dedupKey)) {
    return { ok: false, status: 429, error: "5 分钟内已提交过相同反馈，请勿重复提交" };
  }
  const ipCount = Number.parseInt(String(await kv.get(ipKey) || "0"), 10) || 0;
  const deviceCount = Number.parseInt(String(await kv.get(deviceKey) || "0"), 10) || 0;
  if (ipCount >= 20) {
    return { ok: false, status: 429, error: "当前网络提交过于频繁，请稍后再试" };
  }
  if (deviceCount >= 5) {
    return { ok: false, status: 429, error: "本设备提交过于频繁，请稍后再试" };
  }
  await Promise.all([
    kv.put(dedupKey, "1", { expirationTtl: 300 }),
    kv.put(ipKey, String(ipCount + 1), { expirationTtl: 3600 }),
    kv.put(deviceKey, String(deviceCount + 1), { expirationTtl: 3600 }),
  ]);
  const rollback = async () => {
    await Promise.all([
      Promise.resolve().then(() => kv.delete?.(dedupKey)).catch(() => {}),
      decrementCounterKey(kv, ipKey, 3600),
      decrementCounterKey(kv, deviceKey, 3600),
    ]);
  };
  return { ok: true, rollback };
}

async function enforceHourlyCounters(kv, entries, nowSeconds, errorMessage) {
  if (!kv) return { ok: true, rollback: async () => {} };
  const retryAfter = Math.max(1, 3600 - (nowSeconds % 3600));
  const counts = [];
  for (const entry of entries) {
    const count = Number.parseInt(String(await kv.get(entry.key) || "0"), 10) || 0;
    if (count >= entry.limit) {
      return { ok: false, status: 429, error: errorMessage, retryAfter };
    }
    counts.push(count);
  }
  await Promise.all(
    entries.map((entry, index) => kv.put(entry.key, String(counts[index] + 1), { expirationTtl: 3600 })),
  );
  const rollback = async () => {
    await Promise.all(entries.map((entry) => decrementCounterKey(kv, entry.key, 3600)));
  };
  return { ok: true, rollback };
}

async function enforceCommentRateLimit(request, env, deviceID, issueNumber, nowSeconds) {
  const kv = env.RATE_LIMIT_KV;
  if (!kv) return { ok: true, rollback: async () => {} };
  const ipHash = await sha256Hex(clientIP(request.headers));
  const hourBucket = Math.floor(nowSeconds / 3600);
  return enforceHourlyCounters(
    kv,
    [
      { key: `goco:feedback:comment-rate:device:${deviceID}:${hourBucket}`, limit: COMMENT_RATE_LIMIT_DEVICE_HOURLY },
      { key: `goco:feedback:comment-rate:ip:${ipHash}:${hourBucket}`, limit: COMMENT_RATE_LIMIT_IP_HOURLY },
      { key: `goco:feedback:comment-rate:issue:${issueNumber}:${hourBucket}`, limit: COMMENT_RATE_LIMIT_ISSUE_HOURLY },
    ],
    nowSeconds,
    "评论发送过于频繁，请稍后再试",
  );
}

async function enforceDeviceMessageRateLimit(request, env, deviceID, nowSeconds) {
  const kv = env.RATE_LIMIT_KV;
  if (!kv) return { ok: true };
  const ipHash = await sha256Hex(clientIP(request.headers));
  const hourBucket = Math.floor(nowSeconds / 3600);
  return enforceHourlyCounters(
    kv,
    [
      { key: `goco:dm:rate:device:${deviceID}:${hourBucket}`, limit: DEVICE_MESSAGE_RATE_LIMIT_DEVICE_HOURLY },
      { key: `goco:dm:rate:ip:${ipHash}:${hourBucket}`, limit: DEVICE_MESSAGE_RATE_LIMIT_IP_HOURLY },
    ],
    nowSeconds,
    "留言请求过于频繁，请稍后再试",
  );
}

function stripUserMarker(body, deviceID) {
  const marker = /\n*<!--\s*goco-feedback:user:([0-9a-f]{64})\s*-->\s*$/;
  const match = marker.exec(body || "");
  const isUser = Boolean(match && match[1] === deviceID);
  return {
    body: (body || "").replace(marker, "").trimEnd(),
    isUser,
  };
}

function commentFromGitHub(comment, deviceID, forceUser = false) {
  const stripped = stripUserMarker(comment?.body || "", deviceID);
  const isUser = forceUser || stripped.isUser;
  return {
    id: String(comment?.id ?? randomHex(8)),
    author: isUser ? "我" : (comment?.user?.login || "开发者"),
    body: stripped.body,
    created_at: comment?.created_at || new Date().toISOString(),
    is_developer: !isUser,
  };
}

function inferStatus(labels, closed) {
  if (closed) return "closed";
  const lowered = labels.map((label) => label.toLowerCase());
  if (lowered.includes("status/triage")) return "triage";
  if (lowered.includes("status/in-progress")) return "in_progress";
  if (lowered.includes("status/blocked")) return "blocked";
  if (lowered.includes("status/resolved")) return "resolved";
  return "in_progress";
}

async function handleSubmitIssue(request, env, rawBody, nowSeconds) {
  const signed = await verifySignedRequest(request, rawBody, "/v1/feedback/issues", env, nowSeconds);
  if (!signed.ok) return jsonResponse({ error: signed.error }, signed.status);
  const device = await verifyDeviceAuth(request.headers);
  if (!device) return jsonResponse({ error: "缺少或无效的设备凭据" }, 401);
  const parsed = parseJSON(rawBody);
  if (!parsed.ok) return jsonResponse({ error: "请求体不是有效的 JSON" }, 400);
  const validation = validateIssuePayload(parsed.value);
  if (!validation.ok) return jsonResponse({ error: validation.error }, 400);
  const feedback = validation.value;
  if (!getSecret(env.GITHUB_TOKEN)) {
    return jsonResponse({ error: "反馈服务尚未配置 GitHub Token" }, 503);
  }
  const limited = await enforceFeedbackRateLimit(
    request,
    env,
    device.deviceID,
    `${feedback.type}:${feedback.title}:${feedback.detail}`,
    nowSeconds,
  );
  if (!limited.ok) return jsonResponse({ error: limited.error }, limited.status);
  const receivedAt = new Date(nowSeconds * 1000).toISOString();
  let logAttachment = null;
  if (feedback.logs.length > 0) {
    logAttachment = await storeLogAttachment(
      env,
      {
        format: "goco-feedback-logs",
        version: 1,
        issueType: feedback.type,
        category: feedback.category,
        platform: feedback.environment.platform,
        osVersion: feedback.environment.osVersion,
        deviceModel: feedback.environment.deviceModel,
        appVersion: feedback.environment.appVersion,
        appBuild: feedback.environment.appBuild,
        submittedAt: feedback.submittedAt || null,
        receivedAt,
        truncated: feedback.logsTruncated,
        environment: feedback.environment,
        logs: feedback.logs,
      },
      new URL(request.url).origin,
    );
  }
  const cleanupLogAttachment = async () => {
    if (logAttachment) await deleteLogAttachment(env, logAttachment.id);
  };
  let response;
  try {
    response = await githubFetch(env, "/issues", {
      method: "POST",
      body: JSON.stringify({
        title: buildIssueTitle(feedback),
        body: buildIssueBody(feedback, receivedAt, device.deviceID, logAttachment),
        labels: buildIssueLabels(feedback),
      }),
    });
  } catch {
    await Promise.all([cleanupLogAttachment(), limited.rollback()]);
    return jsonResponse({ error: "反馈服务暂不可用（上游网络异常）" }, 502);
  }
  if (!response) {
    await Promise.all([cleanupLogAttachment(), limited.rollback()]);
    return jsonResponse({ error: "反馈服务暂不可用" }, 503);
  }
  if (!response.ok) {
    await Promise.all([cleanupLogAttachment(), limited.rollback()]);
    return jsonResponse({ error: `反馈提交失败（GitHub ${response.status}）` }, 502);
  }
  let issue;
  try {
    issue = await response.json();
  } catch {
    return jsonResponse({ error: "反馈服务返回了无效结果" }, 502);
  }
  const issueNumber = issue?.number;
  if (!Number.isInteger(issueNumber) || issueNumber <= 0) {
    return jsonResponse({ error: "反馈服务返回了无效工单编号" }, 502);
  }
  const token = await ticketToken(env, issueNumber, device.deviceID);
  if (!token) return jsonResponse({ error: "反馈服务尚未配置工单密钥" }, 503);
  return jsonResponse({
    ok: true,
    issue_number: issueNumber,
    ticket_token: token,
    public_url: issue.html_url || null,
    status: "triage",
    received_at: receivedAt,
  }, 201);
}

async function handleIssueStatus(request, env, issueNumber, url, nowSeconds) {
  const device = await verifyDeviceAuth(request.headers);
  if (!device) return jsonResponse({ error: "缺少或无效的设备凭据" }, 401);
  if (!await verifyTicketCapability(env, issueNumber, device.deviceID, url.searchParams.get("ticket_token"))) {
    return jsonResponse({ error: "工单凭据无效" }, 403);
  }
  if (!getSecret(env.GITHUB_TOKEN)) {
    return jsonResponse({ error: "反馈服务尚未配置 GitHub Token" }, 503);
  }
  let issueResponse;
  let commentsResponse;
  let timelineResponse;
  try {
    [issueResponse, commentsResponse, timelineResponse] = await Promise.all([
      githubFetch(env, `/issues/${issueNumber}`),
      githubFetch(env, `/issues/${issueNumber}/comments?per_page=100`).catch(() => null),
      githubFetch(env, `/issues/${issueNumber}/timeline?per_page=100`).catch(() => null),
    ]);
  } catch {
    return jsonResponse({ error: "读取工单失败（上游网络异常）" }, 502);
  }
  if (!issueResponse) return jsonResponse({ error: "反馈服务不可用" }, 503);
  if (issueResponse.status === 404) return jsonResponse({ error: "工单不存在" }, 404);
  if (!issueResponse.ok) return jsonResponse({ error: "读取工单失败" }, 502);
  let issue;
  try {
    issue = await issueResponse.json();
  } catch {
    return jsonResponse({ error: "工单数据无效" }, 502);
  }
  let comments = [];
  if (commentsResponse?.ok) {
    try {
      comments = await commentsResponse.json();
    } catch {
      comments = [];
    }
  }
  if (!Array.isArray(comments)) comments = [];
  const labels = Array.isArray(issue.labels)
    ? issue.labels.map((label) => typeof label === "string" ? label : label?.name).filter(Boolean)
    : [];
  const mappedComments = comments.map((comment) => commentFromGitHub(comment, device.deviceID));
  const timelineEvents = [];
  if (timelineResponse?.ok) {
    let timeline = [];
    try {
      timeline = await timelineResponse.json();
    } catch {
      timeline = [];
    }
    if (Array.isArray(timeline)) {
      const seen = new Set();
      for (const event of timeline) {
        const sha = event?.commit_id || event?.sha || "";
        if (!/^[0-9a-f]{7,40}$/i.test(sha) || seen.has(sha)) continue;
        seen.add(sha);
        let commit = null;
        let commitResponse = null;
        try {
          commitResponse = await githubFetch(env, `/commits/${sha}`);
        } catch {
          commitResponse = null;
        }
        if (commitResponse?.ok) {
          try {
            commit = await commitResponse.json();
          } catch {
            commit = null;
          }
        }
        if (!commit) {
          commit = {
            sha,
            html_url: null,
            message: event?.message || "关联提交",
            commit: { message: event?.message || "关联提交", verification: { verified: false } },
          };
        }
        const message = commit?.commit?.message || commit?.message || "";
        const headline = message.split("\n")[0] || sha.slice(0, 7);
        timelineEvents.push({
          id: String(commit?.sha || sha),
          type: "referenced_commit",
          actor: event?.actor?.login || "开发者",
          created_at: event?.created_at || commit?.commit?.author?.date || new Date().toISOString(),
          commit: {
            sha: String(commit?.sha || sha),
            short_sha: String(commit?.sha || sha).slice(0, 7),
            message_headline: headline,
            message,
            html_url: commit?.html_url || null,
            committed_at: commit?.commit?.author?.date || null,
            verified: Boolean(commit?.commit?.verification?.verified),
          },
        });
      }
    }
  }
  return jsonResponse({
    issue_number: issueNumber,
    title: issue.title || `工单 #${issueNumber}`,
    status: inferStatus(labels, issue.state === "closed"),
    updated_at: issue.updated_at || new Date().toISOString(),
    labels,
    public_url: issue.html_url || null,
    closed: issue.state === "closed",
    comments: mappedComments,
    timeline_events: timelineEvents,
  }, 200, { "cache-control": "private, no-store" });
}

async function handleComment(request, env, issueNumber, url, rawBody, nowSeconds) {
  const path = `/v1/feedback/issues/${issueNumber}/comments`;
  const signed = await verifySignedRequest(request, rawBody, path, env, nowSeconds);
  if (!signed.ok) return jsonResponse({ error: signed.error }, signed.status);
  const device = await verifyDeviceAuth(request.headers);
  if (!device) return jsonResponse({ error: "缺少或无效的设备凭据" }, 401);
  if (!await verifyTicketCapability(env, issueNumber, device.deviceID, url.searchParams.get("ticket_token"))) {
    return jsonResponse({ error: "工单凭据无效" }, 403);
  }
  if (rawBody.byteLength > MAX_COMMENT_BODY_BYTES) {
    return jsonResponse({ error: "评论内容过大" }, 413);
  }
  const parsed = parseJSON(rawBody);
  if (!parsed.ok) return jsonResponse({ error: "请求体不是有效的 JSON" }, 400);
  const validation = validateComment(parsed.value);
  if (!validation.ok) return jsonResponse({ error: validation.error }, 400);
  if (!getSecret(env.GITHUB_TOKEN)) {
    return jsonResponse({ error: "反馈服务尚未配置 GitHub Token" }, 503);
  }
  const limited = await enforceCommentRateLimit(request, env, device.deviceID, issueNumber, nowSeconds);
  if (!limited.ok) {
    return jsonResponse(
      { error: limited.error },
      limited.status,
      limited.retryAfter ? { "retry-after": String(limited.retryAfter) } : {},
    );
  }
  let response;
  try {
    response = await githubFetch(env, `/issues/${issueNumber}/comments`, {
      method: "POST",
      body: JSON.stringify({
        body: `${validation.body}\n\n<!-- goco-feedback:user:${device.deviceID} -->`,
      }),
    });
  } catch {
    await limited.rollback();
    return jsonResponse({ error: "评论发送失败（上游网络异常）" }, 502);
  }
  if (!response) {
    await limited.rollback();
    return jsonResponse({ error: "反馈服务不可用" }, 503);
  }
  if (!response.ok) {
    await limited.rollback();
    return jsonResponse({ error: `评论发送失败（GitHub ${response.status}）` }, 502);
  }
  let comment;
  try {
    comment = await response.json();
  } catch {
    return jsonResponse({ error: "评论响应无效" }, 502);
  }
  return jsonResponse({
    ok: true,
    comment: commentFromGitHub(comment, device.deviceID, true),
  });
}

function validateDeviceMessage(raw) {
  if (!isPlainObject(raw) || typeof raw.device_id !== "string" || !/^[0-9a-f]{64}$/.test(raw.device_id)) {
    return { ok: false, error: "device_id 无效" };
  }
  const key = sanitizeText(raw.key || randomHex(16), 80);
  const title = sanitizeText(raw.title, 160);
  const description = sanitizeText(raw.description || "", 2000);
  if (!key || !title) return { ok: false, error: "留言标题不能为空" };
  const questions = [];
  const rawQuestions = Array.isArray(raw.questions) ? raw.questions.slice(0, 20) : [];
  for (const item of rawQuestions) {
    if (!isPlainObject(item) || typeof item.id !== "string" || typeof item.question !== "string") {
      return { ok: false, error: "留言问题格式无效" };
    }
    const type = item.type === "multi_select" || item.type === "multiSelect"
      ? "multi_select"
      : item.type === "text"
        ? "text"
        : "single_select";
    const options = Array.isArray(item.options)
      ? item.options.slice(0, 30).map((option) => ({
        id: sanitizeText(option?.id, 80),
        label: sanitizeText(option?.label, 160),
        description: option?.description ? sanitizeText(option.description, 400) : undefined,
      })).filter((option) => option.id && option.label)
      : [];
    if ((type === "single_select" || type === "multi_select") && options.length === 0) {
      return { ok: false, error: "选择题至少需要一个选项" };
    }
    questions.push({
      id: sanitizeText(item.id, 80),
      question: sanitizeText(item.question, 500),
      type,
      required: Boolean(item.required),
      allow_other: Boolean(item.allow_other || item.allowOther),
      options,
    });
  }
  return {
    ok: true,
    message: {
      key,
      device_id: raw.device_id,
      title,
      description,
      questions,
      created_at: new Date().toISOString(),
    },
  };
}

async function kvGetJSON(kv, key, fallback) {
  const raw = await kv.get(key);
  if (!raw) return fallback;
  try {
    return JSON.parse(String(raw));
  } catch {
    return fallback;
  }
}

async function kvPutJSON(kv, key, value, ttl) {
  await kv.put(key, JSON.stringify(value), ttl ? { expirationTtl: ttl } : undefined);
}

function validateAndSanitizeAnswers(message, answers) {
  if (!Array.isArray(answers) || answers.length > MAX_DEVICE_MESSAGE_ANSWERS) {
    return { ok: false, error: "回答格式无效" };
  }
  const questions = Array.isArray(message.questions) ? message.questions : [];
  const questionByID = new Map(questions.map((question) => [question.id, question]));
  const sanitized = [];
  const byID = new Map();
  for (const answer of answers) {
    if (!isPlainObject(answer) || typeof answer.question_id !== "string") {
      return { ok: false, error: "回答格式无效" };
    }
    const questionID = sanitizeText(answer.question_id, 80);
    const question = questionByID.get(questionID);
    if (!question || byID.has(questionID)) {
      return { ok: false, error: "回答问题无效" };
    }
    const rawSelected = answer.selected_option_ids === undefined ? [] : answer.selected_option_ids;
    if (!Array.isArray(rawSelected) || rawSelected.length > MAX_DEVICE_MESSAGE_SELECTED_OPTIONS) {
      return { ok: false, error: "回答选项格式无效" };
    }
    const allowedOptions = new Set(
      Array.isArray(question.options) ? question.options.map((option) => option.id) : [],
    );
    const selected = [];
    const seenOptions = new Set();
    for (const optionID of rawSelected) {
      if (typeof optionID !== "string") {
        return { ok: false, error: "回答选项格式无效" };
      }
      const normalizedOption = sanitizeText(optionID, 80);
      if (!normalizedOption || (allowedOptions.size > 0 && !allowedOptions.has(normalizedOption))) {
        return { ok: false, error: "回答选项无效" };
      }
      if (!seenOptions.has(normalizedOption)) {
        seenOptions.add(normalizedOption);
        selected.push(normalizedOption);
      }
    }
    if (answer.other_text !== undefined && answer.other_text !== null && typeof answer.other_text !== "string") {
      return { ok: false, error: "补充说明格式无效" };
    }
    const otherText = typeof answer.other_text === "string"
      ? sanitizeText(answer.other_text, MAX_DEVICE_MESSAGE_OTHER_TEXT_CHARS + 1)
      : "";
    if (countChars(otherText) > MAX_DEVICE_MESSAGE_OTHER_TEXT_CHARS) {
      return { ok: false, error: "补充说明过长" };
    }
    const entry = {
      question_id: questionID,
      selected_option_ids: selected,
      other_text: otherText,
    };
    sanitized.push(entry);
    byID.set(questionID, entry);
  }
  for (const question of questions) {
    if (!question.required) continue;
    const answer = byID.get(question.id);
    if (!answer) return { ok: false, error: "请先回答必答问题" };
    if (answer.selected_option_ids.length === 0 && !answer.other_text) {
      return { ok: false, error: "请先回答必答问题" };
    }
  }
  return { ok: true, answers: sanitized };
}

async function handleDeviceMessages(request, env, url, rawBody, nowSeconds) {
  const kv = env.RATE_LIMIT_KV;
  if (!kv) return jsonResponse({ error: "私密留言服务尚未配置存储" }, 503);
  if (url.pathname === "/v1/device-messages" && request.method === "GET") {
    const device = await verifyDeviceAuth(request.headers);
    if (!device) return jsonResponse({ error: "缺少或无效的设备凭据" }, 401);
    const limited = await enforceDeviceMessageRateLimit(request, env, device.deviceID, nowSeconds);
    if (!limited.ok) {
      return jsonResponse(
        { error: limited.error },
        limited.status,
        limited.retryAfter ? { "retry-after": String(limited.retryAfter) } : {},
      );
    }
    const messages = await kvGetJSON(kv, `goco:dm:${device.deviceID}`, []);
    return jsonResponse(
      Array.isArray(messages) ? messages.map(({ device_id, ...message }) => message) : [],
      200,
      { "cache-control": "private, no-store" },
    );
  }
  const match = /^\/v1\/device-messages\/([A-Za-z0-9._-]{1,80})\/responses$/.exec(url.pathname);
  if (match && request.method === "POST") {
    const device = await verifyDeviceAuth(request.headers);
    if (!device) return jsonResponse({ error: "缺少或无效的设备凭据" }, 401);
    const limited = await enforceDeviceMessageRateLimit(request, env, device.deviceID, nowSeconds);
    if (!limited.ok) {
      return jsonResponse(
        { error: limited.error },
        limited.status,
        limited.retryAfter ? { "retry-after": String(limited.retryAfter) } : {},
      );
    }
    if (rawBody.byteLength > MAX_DEVICE_MESSAGE_RESPONSE_BYTES) {
      return jsonResponse({ error: "回答内容过大" }, 413);
    }
    const parsed = parseJSON(rawBody);
    if (!parsed.ok || !isPlainObject(parsed.value)) {
      return jsonResponse({ error: "回答格式无效" }, 400);
    }
    const key = match[1];
    const messageKey = `goco:dm:${device.deviceID}`;
    const messages = await kvGetJSON(kv, messageKey, []);
    const message = Array.isArray(messages) ? messages.find((item) => item.key === key) : null;
    const responseKey = `goco:dm-responses:${device.deviceID}`;
    const responses = await kvGetJSON(kv, responseKey, []);
    if (!message) {
      const already = Array.isArray(responses) && responses.some((item) => item.key === key);
      return already
        ? jsonResponse({ ok: true }, 200, { "cache-control": "private, no-store" })
        : jsonResponse({ error: "留言不存在或已关闭" }, 404);
    }
    const dismissed = parsed.value.dismissed === true;
    let sanitizedAnswers = [];
    if (!dismissed) {
      const validated = validateAndSanitizeAnswers(message, parsed.value.answers);
      if (!validated.ok) {
        return jsonResponse({ error: validated.error }, 400);
      }
      sanitizedAnswers = validated.answers;
    }
    const storedResponse = {
      key,
      device_id: device.deviceID,
      answers: sanitizedAnswers,
      dismissed,
      received_at: new Date(nowSeconds * 1000).toISOString(),
    };
    const nextResponses = [
      ...(Array.isArray(responses) ? responses : []),
      storedResponse,
    ].slice(-MAX_DEVICE_MESSAGE_RESPONSES);
    await kvPutJSON(kv, responseKey, nextResponses, DEVICE_MESSAGE_RESPONSE_TTL_SECONDS);
    await kvPutJSON(
      kv,
      messageKey,
      (Array.isArray(messages) ? messages : []).filter((item) => item.key !== key),
      DEVICE_MESSAGE_TTL_SECONDS,
    );
    return jsonResponse({ ok: true }, 200, { "cache-control": "private, no-store" });
  }
  return null;
}

async function requireAdmin(request, env) {
  const expected = getSecret(env.FEEDBACK_ADMIN_TOKEN);
  if (!expected) return { ok: false, status: 503, error: "管理接口尚未配置管理令牌" };
  const supplied = (request.headers.get("X-GoCo-Admin-Token") || "").trim();
  if (!expected || !constantTimeEqualStrings(supplied, expected)) {
    return { ok: false, status: 403, error: "管理令牌无效" };
  }
  return { ok: true };
}

async function handleAdminDeviceMessages(request, env, url, rawBody) {
  const admin = await requireAdmin(request, env);
  if (!admin.ok) return jsonResponse({ error: admin.error }, admin.status);
  const kv = env.RATE_LIMIT_KV;
  if (!kv) return jsonResponse({ error: "私密留言服务尚未配置存储" }, 503);

  if (url.pathname === "/v1/admin/device-messages" && request.method === "POST") {
    const parsed = parseJSON(rawBody);
    if (!parsed.ok) return jsonResponse({ error: "请求体不是有效的 JSON" }, 400);
    const validation = validateDeviceMessage(parsed.value);
    if (!validation.ok) return jsonResponse({ error: validation.error }, 400);
    const { message } = validation;
    const key = `goco:dm:${message.device_id}`;
    const messages = await kvGetJSON(kv, key, []);
    const list = Array.isArray(messages) ? messages : [];
    if (list.length >= 10) {
      return jsonResponse({ error: "该设备待处理留言已达上限" }, 409);
    }
    const next = [...list.filter((item) => item.key !== message.key), message];
    await kvPutJSON(kv, key, next, DEVICE_MESSAGE_TTL_SECONDS);
    const index = await kvGetJSON(kv, "goco:dm-index", []);
    const deviceIDs = new Set(Array.isArray(index) ? index : []);
    deviceIDs.add(message.device_id);
    await kvPutJSON(kv, "goco:dm-index", [...deviceIDs], DEVICE_MESSAGE_RESPONSE_TTL_SECONDS);
    return jsonResponse({ ok: true, message }, 201);
  }

  if (url.pathname === "/v1/admin/device-messages/responses" && request.method === "GET") {
    const deviceID = url.searchParams.get("device_id");
    if (deviceID && /^[0-9a-f]{64}$/.test(deviceID)) {
      const responses = await kvGetJSON(kv, `goco:dm-responses:${deviceID}`, []);
      return jsonResponse({ responses: Array.isArray(responses) ? responses : [] });
    }
    const index = await kvGetJSON(kv, "goco:dm-index", []);
    const responses = [];
    for (const id of Array.isArray(index) ? index : []) {
      const items = await kvGetJSON(kv, `goco:dm-responses:${id}`, []);
      if (Array.isArray(items)) responses.push(...items);
    }
    return jsonResponse({ responses });
  }

  if (url.pathname === "/v1/admin/device-messages" && request.method === "GET") {
    const deviceID = url.searchParams.get("device_id");
    if (!deviceID || !/^[0-9a-f]{64}$/.test(deviceID)) {
      return jsonResponse({ error: "缺少 device_id" }, 400);
    }
    const messages = await kvGetJSON(kv, `goco:dm:${deviceID}`, []);
    return jsonResponse({ messages: Array.isArray(messages) ? messages : [] });
  }
  return null;
}

export async function handleFeedbackTicketRequest(request, env = {}, nowMilliseconds = Date.now()) {
  const url = new URL(request.url);
  const path = url.pathname;
  const isKnownPath = path === "/v1/feedback/challenge"
    || path === "/v1/feedback/issues"
    || /^\/v1\/feedback\/issues\/\d+$/.test(path)
    || /^\/v1\/feedback\/issues\/\d+\/comments$/.test(path)
    || path === "/v1/device-messages"
    || /^\/v1\/device-messages\/[A-Za-z0-9._-]{1,80}\/responses$/.test(path)
    || path === "/v1/admin/device-messages"
    || path === "/v1/admin/device-messages/responses";
  if (!isKnownPath) return null;

  const nowSeconds = Math.floor(nowMilliseconds / 1000);

  if (path === "/v1/feedback/challenge") {
    if (request.method !== "POST") {
      return jsonResponse({ error: "不支持的请求方法" }, 405, { allow: "POST" });
    }
    return createChallenge(request, env, nowSeconds);
  }

  const bodyResult = await readBodyWithLimit(
    request,
    path.startsWith("/v1/admin/") ? MAX_BODY_BYTES : MAX_BODY_BYTES,
  );
  if (!bodyResult.ok) {
    return jsonResponse({ error: "请求内容过大" }, 413);
  }
  const rawBody = bodyResult.bytes;

  if (path === "/v1/feedback/issues") {
    if (request.method !== "POST") {
      return jsonResponse({ error: "不支持的请求方法" }, 405, { allow: "POST" });
    }
    return handleSubmitIssue(request, env, rawBody, nowSeconds);
  }

  const issueMatch = /^\/v1\/feedback\/issues\/(\d+)$/.exec(path);
  if (issueMatch) {
    if (request.method !== "GET") {
      return jsonResponse({ error: "不支持的请求方法" }, 405, { allow: "GET" });
    }
    return handleIssueStatus(request, env, Number(issueMatch[1]), url, nowSeconds);
  }

  const commentMatch = /^\/v1\/feedback\/issues\/(\d+)\/comments$/.exec(path);
  if (commentMatch) {
    if (request.method !== "POST") {
      return jsonResponse({ error: "不支持的请求方法" }, 405, { allow: "POST" });
    }
    return handleComment(request, env, Number(commentMatch[1]), url, rawBody, nowSeconds);
  }

  if (path === "/v1/device-messages" || /^\/v1\/device-messages\//.test(path)) {
    const response = await handleDeviceMessages(request, env, url, rawBody, nowSeconds);
    return response || jsonResponse({ error: "接口不存在" }, 404);
  }

  if (path.startsWith("/v1/admin/device-messages")) {
    const response = await handleAdminDeviceMessages(request, env, url, rawBody);
    return response || jsonResponse({ error: "接口不存在" }, 404);
  }

  return jsonResponse({ error: "接口不存在" }, 404);
}

export {
  buildIssueBody,
  buildIssueLabels,
  buildIssueTitle,
  escapeTableCell,
  hasLeadingZeroBits,
  validateIssuePayload,
};

