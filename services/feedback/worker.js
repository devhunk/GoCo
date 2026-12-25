const MAX_BODY_BYTES = 64 * 1024;
const MAX_MESSAGE_LENGTH = 2000;
const MAX_CONTACT_LENGTH = 120;
const MAX_LOG_EXCERPT_LENGTH = 36000;
const MAX_ISSUE_BODY_LENGTH = 60000;
const MAX_TITLE_SUMMARY_LENGTH = 60;
const SIGNATURE_TOLERANCE_SECONDS = 600;

const RATE_LIMIT_IP_HOURLY = 5;
const RATE_LIMIT_IP_DAILY = 15;
const RATE_LIMIT_CLIENT_HOURLY = 5;
const HOUR_SECONDS = 3600;
const DAY_SECONDS = 86400;
const DEDUP_TTL_SECONDS = 300;

const DEFAULT_GITHUB_REPO = "devhunk/GoCo-feedback";

const CORS_ALLOW_METHODS = "POST, GET, OPTIONS";
const CORS_ALLOW_HEADERS =
  "Content-Type, Accept, X-GoCo-Platform, X-GoCo-Bundle, X-GoCo-Timestamp, X-GoCo-Signature";

export const CATEGORY_MAP = Object.freeze({
  playback: Object.freeze({ title: "播放异常", label: "playback" }),
  syncOffline: Object.freeze({ title: "同步与离线", label: "sync-offline" }),
  searchLyrics: Object.freeze({ title: "搜索与歌词", label: "search-lyrics" }),
  accountPlugin: Object.freeze({ title: "账号与插件", label: "account-plugin" }),
  suggestion: Object.freeze({ title: "功能建议", label: "enhancement" }),
  other: Object.freeze({ title: "其他问题", label: "other" }),
});

export const PLATFORM_MAP = Object.freeze({
  watchos: "watchOS",
  ios: "iOS",
  macos: "macOS",
});

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder("utf-8", { fatal: true });

function jsonResponse(payload, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "no-store",
      "access-control-allow-origin": "*",
      ...extraHeaders,
    },
  });
}

function preflightResponse() {
  return new Response(null, {
    status: 204,
    headers: {
      "access-control-allow-origin": "*",
      "access-control-allow-methods": CORS_ALLOW_METHODS,
      "access-control-allow-headers": CORS_ALLOW_HEADERS,
      "access-control-max-age": "86400",
    },
  });
}

function getRepo(env) {
  const value = typeof env?.GITHUB_REPO === "string" ? env.GITHUB_REPO.trim() : "";
  return value || DEFAULT_GITHUB_REPO;
}

function getSecret(value) {
  if (typeof value !== "string") return "";
  return value.trim();
}

function isPlainObject(value) {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function countChars(str) {
  return Array.from(str).length;
}

function truncateChars(str, maxChars) {
  const chars = Array.from(str);
  if (chars.length <= maxChars) return str;
  if (maxChars <= 1) return chars.slice(0, maxChars).join("");
  return `${chars.slice(0, maxChars - 1).join("")}…`;
}

function escapeTableCell(value) {
  if (value === null || value === undefined) return "-";
  const text = String(value).replace(/\r?\n/g, " ").replace(/\|/g, "\\|").trim();
  return text || "-";
}

function sanitizeLogFence(logText) {
  return String(logText).replace(/```+/g, "'''");
}

function hexToBytes(hex) {
  const bytes = new Uint8Array(hex.length / 2);
  for (let i = 0; i < bytes.length; i += 1) {
    bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return bytes;
}

function bytesToHex(buffer) {
  const bytes = new Uint8Array(buffer);
  let out = "";
  for (let i = 0; i < bytes.length; i += 1) {
    out += bytes[i].toString(16).padStart(2, "0");
  }
  return out;
}

export async function sha256Hex(input, truncateLength = 64) {
  const data = typeof input === "string" ? textEncoder.encode(input) : input;
  const digest = await crypto.subtle.digest("SHA-256", data);
  const hex = bytesToHex(digest);
  return truncateLength < 64 ? hex.slice(0, truncateLength) : hex;
}

export async function readBodyWithLimit(request, maxBytes = MAX_BODY_BYTES) {
  const contentLengthHeader = request.headers.get("content-length");
  if (contentLengthHeader !== null && /^\d+$/.test(contentLengthHeader.trim())) {
    const declared = Number.parseInt(contentLengthHeader.trim(), 10);
    if (declared > maxBytes) {
      if (request.body) {
        try {
          await request.body.cancel();
        } catch {
          // ignore cancel errors
        }
      }
      return { ok: false, reason: "too_large" };
    }
  }

  if (!request.body) {
    return { ok: true, bytes: new Uint8Array(0) };
  }

  const reader = request.body.getReader();
  const chunks = [];
  let totalBytes = 0;

  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (!value || value.byteLength === 0) continue;

      totalBytes += value.byteLength;
      if (totalBytes > maxBytes) {
        try {
          await reader.cancel();
        } catch {
          // ignore cancel errors
        }
        return { ok: false, reason: "too_large" };
      }
      chunks.push(value);
    }
  } finally {
    try {
      reader.releaseLock();
    } catch {
      // ignore if already released/cancelled
    }
  }

  const merged = new Uint8Array(totalBytes);
  let offset = 0;
  for (const chunk of chunks) {
    merged.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return { ok: true, bytes: merged };
}

export async function verifyRequestSignature(headers, rawBodyBytes, secret, nowSeconds) {
  const timestampHeader = (headers.get("X-GoCo-Timestamp") || "").trim();
  const signatureHeader = (headers.get("X-GoCo-Signature") || "").trim();

  if (!/^\d+$/.test(timestampHeader)) {
    return { ok: false, error: "缺少或无效的时间戳签名头" };
  }

  const timestamp = Number.parseInt(timestampHeader, 10);
  if (!Number.isSafeInteger(timestamp) || Math.abs(nowSeconds - timestamp) > SIGNATURE_TOLERANCE_SECONDS) {
    return { ok: false, error: "请求签名已过期，请检查设备时间后重试" };
  }

  const sigMatch = /^sha256=([0-9a-f]{64})$/.exec(signatureHeader);
  if (!sigMatch) {
    return { ok: false, error: "缺少或无效的请求签名" };
  }

  const prefixBytes = textEncoder.encode(`${timestampHeader}.`);
  const payload = new Uint8Array(prefixBytes.length + rawBodyBytes.length);
  payload.set(prefixBytes, 0);
  payload.set(rawBodyBytes, prefixBytes.length);

  const key = await crypto.subtle.importKey(
    "raw",
    textEncoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["verify"],
  );

  const valid = await crypto.subtle.verify(
    "HMAC",
    key,
    hexToBytes(sigMatch[1]),
    payload,
  );

  if (!valid) {
    return { ok: false, error: "请求签名校验失败" };
  }
  return { ok: true };
}

export function extractClientIP(headers) {
  const cfIP = (headers.get("CF-Connecting-IP") || "").trim();
  if (cfIP) return cfIP;

  const eoIP = (headers.get("EO-Connecting-IP") || "").trim();
  if (eoIP) return eoIP;

  const xff = headers.get("X-Forwarded-For") || "";
  const first = xff.split(",")[0]?.trim() || "";
  if (first) return first;

  return "unknown";
}

export function validateFeedbackPayload(raw) {
  if (!isPlainObject(raw)) {
    return { ok: false, error: "请求内容必须是 JSON 对象" };
  }

  const category = typeof raw.category === "string" ? raw.category.trim() : "";
  const categoryInfo = CATEGORY_MAP[category];
  if (!categoryInfo) {
    return { ok: false, error: "不支持的反馈分类" };
  }

  if (typeof raw.message !== "string") {
    return { ok: false, error: "请填写反馈内容" };
  }
  const message = raw.message.trim();
  const messageLength = countChars(message);
  if (messageLength === 0) {
    return { ok: false, error: "请填写反馈内容" };
  }
  if (messageLength > MAX_MESSAGE_LENGTH) {
    return { ok: false, error: `反馈内容不能超过 ${MAX_MESSAGE_LENGTH} 个字符` };
  }

  let contact = null;
  if (raw.contact !== undefined && raw.contact !== null) {
    if (typeof raw.contact !== "string") {
      return { ok: false, error: "联系方式格式无效" };
    }
    const trimmedContact = raw.contact.trim();
    if (trimmedContact.length > 0) {
      if (countChars(trimmedContact) > MAX_CONTACT_LENGTH) {
        return { ok: false, error: `联系方式不能超过 ${MAX_CONTACT_LENGTH} 个字符` };
      }
      contact = trimmedContact;
    }
  }

  let runLogExcerpt = null;
  if (raw.runLogExcerpt !== undefined && raw.runLogExcerpt !== null) {
    if (typeof raw.runLogExcerpt !== "string") {
      return { ok: false, error: "运行日志格式无效" };
    }
    if (countChars(raw.runLogExcerpt) > MAX_LOG_EXCERPT_LENGTH) {
      return { ok: false, error: `运行日志摘录不能超过 ${MAX_LOG_EXCERPT_LENGTH} 个字符` };
    }
    if (raw.runLogExcerpt.length > 0) {
      runLogExcerpt = raw.runLogExcerpt;
    }
  }

  const runLogTruncated = raw.runLogTruncated === true;

  let clientID = "";
  if (raw.clientID !== undefined && raw.clientID !== null) {
    if (typeof raw.clientID !== "string") {
      return { ok: false, error: "客户端标识格式无效" };
    }
    clientID = raw.clientID.trim();
  }

  if (!isPlainObject(raw.diagnostics)) {
    return { ok: false, error: "缺少诊断信息" };
  }

  const platform = typeof raw.diagnostics.platform === "string"
    ? raw.diagnostics.platform.trim()
    : "";
  const platformTag = PLATFORM_MAP[platform];
  if (!platformTag) {
    return { ok: false, error: "不支持的设备平台" };
  }

  const extra = {};
  if (isPlainObject(raw.diagnostics.extra)) {
    for (const [key, value] of Object.entries(raw.diagnostics.extra)) {
      if (Object.keys(extra).length >= 30) break;
      if (typeof value === "string" || typeof value === "number" || typeof value === "boolean") {
        extra[String(key).slice(0, 64)] = String(value).slice(0, 240);
      }
    }
  }

  const submittedAt = typeof raw.submittedAt === "string" ? raw.submittedAt.trim() : "";

  return {
    ok: true,
    value: {
      category,
      categoryTitle: categoryInfo.title,
      categoryLabel: categoryInfo.label,
      message,
      contact,
      clientID,
      runLogExcerpt,
      runLogTruncated,
      submittedAt,
      diagnostics: {
        platform,
        platformTag,
        deviceModel: typeof raw.diagnostics.deviceModel === "string" ? raw.diagnostics.deviceModel : "unknown",
        osVersion: typeof raw.diagnostics.osVersion === "string" ? raw.diagnostics.osVersion : "unknown",
        appVersion: typeof raw.diagnostics.appVersion === "string" ? raw.diagnostics.appVersion : "unknown",
        appBuild: typeof raw.diagnostics.appBuild === "string" ? raw.diagnostics.appBuild : "unknown",
        gitCommit: typeof raw.diagnostics.gitCommit === "string" && raw.diagnostics.gitCommit.trim()
          ? raw.diagnostics.gitCommit.trim()
          : null,
        verboseLoggingEnabled: raw.diagnostics.verboseLoggingEnabled === true,
        extra,
      },
    },
  };
}

function parseCounter(raw) {
  if (raw === null || raw === undefined) return 0;
  const parsed = Number.parseInt(String(raw), 10);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
}

export async function checkRateLimit(kv, context) {
  if (!kv) return { ok: true };

  const { ipHash, cidHash, dedupHash, nowSeconds } = context;
  const hourBucket = Math.floor(nowSeconds / HOUR_SECONDS);
  const dayBucket = Math.floor(nowSeconds / DAY_SECONDS);

  const ipHourKey = `rl:ip:h:${ipHash}:${hourBucket}`;
  const ipDayKey = `rl:ip:d:${ipHash}:${dayBucket}`;
  const cidHourKey = cidHash ? `rl:cid:h:${cidHash}:${hourBucket}` : null;
  const dedupKey = `dedup:${dedupHash}`;

  const [dedupVal, ipHourVal, ipDayVal, cidHourVal] = await Promise.all([
    kv.get(dedupKey),
    kv.get(ipHourKey),
    kv.get(ipDayKey),
    cidHourKey ? kv.get(cidHourKey) : Promise.resolve(null),
  ]);

  if (dedupVal !== null) {
    const expiry = Number.parseInt(String(dedupVal), 10);
    const retryAfter = Number.isFinite(expiry) && expiry > nowSeconds
      ? expiry - nowSeconds
      : DEDUP_TTL_SECONDS;
    return {
      ok: false,
      retryAfter,
      error: "5 分钟内已提交过相同反馈，请勿重复提交",
    };
  }

  const ipHourCount = parseCounter(ipHourVal);
  const ipDayCount = parseCounter(ipDayVal);
  const cidHourCount = parseCounter(cidHourVal);

  if (ipHourCount >= RATE_LIMIT_IP_HOURLY) {
    return {
      ok: false,
      retryAfter: Math.max(1, HOUR_SECONDS - (nowSeconds % HOUR_SECONDS)),
      error: "提交过于频繁，请稍后再试",
    };
  }

  if (ipDayCount >= RATE_LIMIT_IP_DAILY) {
    return {
      ok: false,
      retryAfter: Math.max(1, DAY_SECONDS - (nowSeconds % DAY_SECONDS)),
      error: "今日反馈次数已达上限，请明天再试",
    };
  }

  if (cidHourKey && cidHourCount >= RATE_LIMIT_CLIENT_HOURLY) {
    return {
      ok: false,
      retryAfter: Math.max(1, HOUR_SECONDS - (nowSeconds % HOUR_SECONDS)),
      error: "提交过于频繁，请稍后再试",
    };
  }

  return {
    ok: true,
    record: {
      ipHourKey,
      ipHourNext: ipHourCount + 1,
      ipDayKey,
      ipDayNext: ipDayCount + 1,
      cidHourKey,
      cidHourNext: cidHourCount + 1,
      dedupKey,
      dedupExpiry: nowSeconds + DEDUP_TTL_SECONDS,
    },
  };
}

export async function recordRateLimit(kv, record) {
  if (!kv || !record) return;
  const writes = [
    kv.put(record.ipHourKey, String(record.ipHourNext), { expirationTtl: HOUR_SECONDS }),
    kv.put(record.ipDayKey, String(record.ipDayNext), { expirationTtl: DAY_SECONDS }),
    kv.put(record.dedupKey, String(record.dedupExpiry), { expirationTtl: DEDUP_TTL_SECONDS }),
  ];
  if (record.cidHourKey) {
    writes.push(
      kv.put(record.cidHourKey, String(record.cidHourNext), { expirationTtl: HOUR_SECONDS }),
    );
  }
  await Promise.all(writes);
}

export function buildIssueTitle(feedback) {
  const firstLine = feedback.message
    .split(/\r?\n/)
    .map((line) => line.trim())
    .find((line) => line.length > 0) || "";
  const normalized = firstLine.replace(/\s+/g, " ");
  const summary = truncateChars(normalized, MAX_TITLE_SUMMARY_LENGTH);
  return `[${feedback.diagnostics.platformTag}][${feedback.categoryTitle}] ${summary}`;
}

export function buildIssueLabels(feedback) {
  return [feedback.diagnostics.platform, feedback.categoryLabel, "in-app-feedback"];
}

export function buildIssueBody(feedback, receivedAt) {
  const diag = feedback.diagnostics;
  const lines = [
    "## 反馈内容",
    "",
    feedback.message,
  ];

  if (feedback.contact) {
    lines.push("", "## 联系方式", "", escapeTableCell(feedback.contact));
  }

  lines.push(
    "",
    "## 设备与版本信息",
    "",
    "| 项目 | 值 |",
    "| --- | --- |",
    `| 平台 | ${escapeTableCell(diag.platformTag)} (\`${escapeTableCell(diag.platform)}\`) |`,
    `| 分类 | ${escapeTableCell(feedback.categoryTitle)} (\`${escapeTableCell(feedback.categoryLabel)}\`) |`,
    `| 设备型号 | ${escapeTableCell(diag.deviceModel)} |`,
    `| 系统版本 | ${escapeTableCell(diag.osVersion)} |`,
    `| 应用版本 | ${escapeTableCell(diag.appVersion)} |`,
    `| 构建号 | ${escapeTableCell(diag.appBuild)} |`,
    `| Git Commit | ${escapeTableCell(diag.gitCommit || "unknown")} |`,
    `| 详细日志 | ${diag.verboseLoggingEnabled ? "开启" : "关闭"} |`,
    `| 客户端提交时间 | ${escapeTableCell(feedback.submittedAt || "-")} |`,
    `| 服务端接收时间 | ${escapeTableCell(receivedAt)} |`,
  );

  const extraEntries = Object.entries(diag.extra || {});
  for (const [key, value] of extraEntries) {
    lines.push(`| ${escapeTableCell(key)} | ${escapeTableCell(value)} |`);
  }

  const baseBody = lines.join("\n");

  if (!feedback.runLogExcerpt) {
    return truncateChars(baseBody, MAX_ISSUE_BODY_LENGTH);
  }

  const sanitizedLog = sanitizeLogFence(feedback.runLogExcerpt);
  const summaryNote = feedback.runLogTruncated ? "（已截断）" : "";
  const logHeader = `\n\n<details>\n<summary>运行日志（脱敏，尾部摘录）${summaryNote}</summary>\n\n\`\`\`text\n`;
  const logFooter = "\n```\n\n</details>";

  const remainingForLog = MAX_ISSUE_BODY_LENGTH - baseBody.length - logHeader.length - logFooter.length;
  if (remainingForLog <= 0) {
    return truncateChars(baseBody, MAX_ISSUE_BODY_LENGTH);
  }

  let logContent = sanitizedLog;
  if (logContent.length > remainingForLog) {
    const marker = "...(已截断)...\n";
    const keep = Math.max(0, remainingForLog - marker.length);
    logContent = keep > 0 ? `${marker}${logContent.slice(logContent.length - keep)}` : logContent.slice(logContent.length - remainingForLog);
  }

  return `${baseBody}${logHeader}${logContent}${logFooter}`;
}

function logEvent(fields) {
  console.log(JSON.stringify(fields));
}

export default {
  async fetch(request, env = {}, ctx = undefined) {
    const startedAt = Date.now();
    const url = new URL(request.url);
    const repo = getRepo(env);

    if (request.method === "OPTIONS") {
      return preflightResponse();
    }

    if (url.pathname === "/" || url.pathname === "/health") {
      if (request.method !== "GET" && request.method !== "HEAD") {
        return jsonResponse(
          { ok: false, error: "不支持的请求方法" },
          405,
          { allow: "GET, HEAD, OPTIONS" },
        );
      }
      const response = jsonResponse({
        ok: true,
        service: "goco-feedback",
        repo,
        configured: Boolean(getSecret(env.GITHUB_TOKEN)),
        signingRequired: Boolean(getSecret(env.FEEDBACK_SIGNING_SECRET)),
      });
      return request.method === "HEAD" ? new Response(null, response) : response;
    }

    if (url.pathname !== "/v1/feedback") {
      return jsonResponse({ ok: false, error: "接口不存在" }, 404);
    }

    if (request.method !== "POST") {
      return jsonResponse(
        { ok: false, error: "不支持的请求方法" },
        405,
        { allow: "POST, OPTIONS" },
      );
    }

    const nowMs = Date.now();
    const nowSeconds = Math.floor(nowMs / 1000);
    const receivedAt = new Date(nowMs).toISOString();

    const bodyResult = await readBodyWithLimit(request, MAX_BODY_BYTES);
    if (!bodyResult.ok) {
      logEvent({
        event: "feedback_rejected_size",
        status: 413,
        platform: null,
        category: null,
        issueNumber: null,
        elapsedMs: Date.now() - startedAt,
      });
      return jsonResponse(
        { ok: false, error: "提交内容过大，请精简后重试" },
        413,
      );
    }

    const rawBodyBytes = bodyResult.bytes;

    const signingSecret = getSecret(env.FEEDBACK_SIGNING_SECRET);
    if (signingSecret) {
      const sigResult = await verifyRequestSignature(
        request.headers,
        rawBodyBytes,
        signingSecret,
        nowSeconds,
      );
      if (!sigResult.ok) {
        logEvent({
          event: "feedback_rejected_signature",
          status: 401,
          platform: null,
          category: null,
          issueNumber: null,
          elapsedMs: Date.now() - startedAt,
        });
        return jsonResponse({ ok: false, error: sigResult.error }, 401);
      }
    }

    let parsedJSON;
    try {
      const bodyText = textDecoder.decode(rawBodyBytes);
      parsedJSON = JSON.parse(bodyText);
    } catch {
      logEvent({
        event: "feedback_rejected_json",
        status: 400,
        platform: null,
        category: null,
        issueNumber: null,
        elapsedMs: Date.now() - startedAt,
      });
      return jsonResponse({ ok: false, error: "请求体不是有效的 JSON" }, 400);
    }

    const validation = validateFeedbackPayload(parsedJSON);
    if (!validation.ok) {
      logEvent({
        event: "feedback_rejected_validation",
        status: 400,
        platform: null,
        category: null,
        issueNumber: null,
        elapsedMs: Date.now() - startedAt,
      });
      return jsonResponse({ ok: false, error: validation.error }, 400);
    }

    const feedback = validation.value;
    const githubToken = getSecret(env.GITHUB_TOKEN);
    if (!githubToken) {
      logEvent({
        event: "feedback_unconfigured",
        status: 503,
        platform: feedback.diagnostics.platform,
        category: feedback.category,
        issueNumber: null,
        elapsedMs: Date.now() - startedAt,
      });
      return jsonResponse(
        { ok: false, error: "反馈服务尚未配置 GitHub Token，请稍后再试" },
        503,
      );
    }

    let rateLimitRecord = null;
    if (env.RATE_LIMIT_KV) {
      const clientIP = extractClientIP(request.headers);
      const ipHash = await sha256Hex(clientIP, 32);
      const cidHash = feedback.clientID ? await sha256Hex(feedback.clientID, 32) : null;
      const dedupHash = await sha256Hex(`${ipHash}:${feedback.category}:${feedback.message}`, 64);

      const rlResult = await checkRateLimit(env.RATE_LIMIT_KV, {
        ipHash,
        cidHash,
        dedupHash,
        nowSeconds,
      });

      if (!rlResult.ok) {
        logEvent({
          event: "feedback_rate_limited",
          status: 429,
          platform: feedback.diagnostics.platform,
          category: feedback.category,
          issueNumber: null,
          elapsedMs: Date.now() - startedAt,
        });
        return jsonResponse(
          { ok: false, error: rlResult.error },
          429,
          { "retry-after": String(rlResult.retryAfter) },
        );
      }

      rateLimitRecord = rlResult.record;
    }

    const issuePayload = {
      title: buildIssueTitle(feedback),
      body: buildIssueBody(feedback, receivedAt),
      labels: buildIssueLabels(feedback),
    };

    let ghResponse;
    try {
      ghResponse = await fetch(`https://api.github.com/repos/${repo}/issues`, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${githubToken}`,
          Accept: "application/vnd.github+json",
          "X-GitHub-Api-Version": "2022-11-28",
          "Content-Type": "application/json",
          "User-Agent": "GoCo-Feedback-Worker/1.0",
        },
        body: JSON.stringify(issuePayload),
      });
    } catch {
      logEvent({
        event: "feedback_github_network_error",
        status: 503,
        platform: feedback.diagnostics.platform,
        category: feedback.category,
        issueNumber: null,
        elapsedMs: Date.now() - startedAt,
      });
      return jsonResponse(
        { ok: false, error: "无法连接到反馈存储服务，请稍后再试" },
        503,
      );
    }

    if (!ghResponse.ok) {
      logEvent({
        event: "feedback_github_error",
        status: ghResponse.status,
        platform: feedback.diagnostics.platform,
        category: feedback.category,
        issueNumber: null,
        elapsedMs: Date.now() - startedAt,
      });
      return jsonResponse(
        { ok: false, error: "反馈提交通道暂时异常，请稍后再试" },
        502,
      );
    }

    let ghData;
    try {
      ghData = await ghResponse.json();
    } catch {
      logEvent({
        event: "feedback_github_invalid_json",
        status: 502,
        platform: feedback.diagnostics.platform,
        category: feedback.category,
        issueNumber: null,
        elapsedMs: Date.now() - startedAt,
      });
      return jsonResponse(
        { ok: false, error: "反馈服务返回了异常结果，请稍后再试" },
        502,
      );
    }

    const issueNumber = ghData?.number;
    if (typeof issueNumber !== "number" || !Number.isInteger(issueNumber) || issueNumber <= 0) {
      logEvent({
        event: "feedback_github_missing_issue_number",
        status: 502,
        platform: feedback.diagnostics.platform,
        category: feedback.category,
        issueNumber: null,
        elapsedMs: Date.now() - startedAt,
      });
      return jsonResponse(
        { ok: false, error: "反馈服务返回了异常结果，请稍后再试" },
        502,
      );
    }

    if (env.RATE_LIMIT_KV && rateLimitRecord) {
      const writePromise = recordRateLimit(env.RATE_LIMIT_KV, rateLimitRecord).catch(() => {
        // Do not fail a committed feedback issue if KV write fails
      });
      if (ctx && typeof ctx.waitUntil === "function") {
        ctx.waitUntil(writePromise);
      } else {
        await writePromise;
      }
    }

    logEvent({
      event: "feedback_submitted",
      status: 201,
      platform: feedback.diagnostics.platform,
      category: feedback.category,
      issueNumber,
      elapsedMs: Date.now() - startedAt,
    });

    return jsonResponse(
      {
        ok: true,
        issueNumber,
        receivedAt,
      },
      201,
    );
  },
};
