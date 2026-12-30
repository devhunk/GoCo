const MAX_REGISTRATION_BODY_BYTES = 16 * 1024;
const MAX_REGISTRATION_KEYS = 8;
const REGISTRATION_TTL_SECONDS = 90 * 24 * 60 * 60;
const REGISTRATION_RATE_LIMIT_DEVICE_HOURLY = 20;
const REGISTRATION_RATE_LIMIT_IP_HOURLY = 60;
const MAX_WEBHOOK_BODY_BYTES = 512 * 1024;
const MIN_APNS_TOKEN_LENGTH = 64;
const MAX_APNS_TOKEN_LENGTH = 128;
const SENT_TTL_SECONDS = 7 * 24 * 60 * 60;
const JWT_CACHE_TTL_SECONDS = 50 * 60;
const APNS_MAX_ATTEMPTS = 3;
const APNS_RETRY_DELAYS_MS = [100, 250];
const MAX_NOTIFICATION_BODY_CHARS = 140;
const DEFAULT_GITHUB_REPO = "devhunk/GoCo";
const DEFAULT_IOS_TOPIC = "com.iodevo.goco";
const DEFAULT_WATCHOS_TOPIC = "com.iodevo.goco.watchkitapp";
const FEEDBACK_THREAD_ID = "com.iodevo.goco.feedback";
const REGISTRATION_KEY_PREFIX = "goco:push:registration:";
const SENT_KEY_PREFIX = "goco:push:sent:";
const VALID_PLATFORMS = new Set(["ios", "watchos"]);
const VALID_ENVIRONMENTS = new Set(["production", "sandbox"]);
const DEVELOPER_ASSOCIATIONS = new Set(["OWNER", "MEMBER", "COLLABORATOR"]);

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder("utf-8", { fatal: true });
const jwtCache = new Map();
const privateKeyCache = new Map();

class ApnsConfigurationError extends Error {}

function isPlainObject(value) {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function getSecret(value) {
  return typeof value === "string" ? value.trim() : "";
}

function getRepo(env) {
  const value = typeof env?.GITHUB_REPO === "string" ? env.GITHUB_REPO.trim() : "";
  return value || DEFAULT_GITHUB_REPO;
}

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

function logEvent(fields) {
  console.log(JSON.stringify(fields));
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
  for (let index = 0; index < bytes.length; index += 1) {
    bytes[index] = Number.parseInt(hex.slice(index * 2, index * 2 + 2), 16);
  }
  return bytes;
}

function bytesToBase64Url(bytes) {
  let binary = "";
  for (const byte of new Uint8Array(bytes)) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function stringToBase64Url(value) {
  return bytesToBase64Url(textEncoder.encode(value));
}

function constantTimeEqualStrings(lhs, rhs) {
  if (lhs.length !== rhs.length) return false;
  let difference = 0;
  for (let index = 0; index < lhs.length; index += 1) {
    difference |= lhs.charCodeAt(index) ^ rhs.charCodeAt(index);
  }
  return difference === 0;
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

async function readBodyWithLimit(request, maxBytes) {
  const contentLength = request.headers.get("content-length");
  if (contentLength !== null && /^\d+$/.test(contentLength.trim())) {
    if (Number.parseInt(contentLength.trim(), 10) > maxBytes) {
      try {
        await request.body?.cancel();
      } catch {
        // best effort
      }
      return { ok: false, reason: "too_large" };
    }
  }
  if (!request.body) return { ok: true, bytes: new Uint8Array(0) };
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
          // best effort
        }
        return { ok: false, reason: "too_large" };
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

  const bytes = new Uint8Array(totalBytes);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return { ok: true, bytes };
}

function parseJsonBytes(bytes) {
  try {
    return { ok: true, value: JSON.parse(textDecoder.decode(bytes)) };
  } catch {
    return { ok: false };
  }
}

function parseDeviceAuth(headers) {
  const authorization = headers.get("Authorization") || "";
  const match = /^Bearer ([0-9a-f]{64})$/.exec(authorization.trim());
  const deviceID = (headers.get("X-GoCo-Device-ID") || "").trim();
  if (!match || !/^[0-9a-f]{64}$/.test(deviceID)) return null;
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

function validateRegistrationPayload(raw) {
  if (!isPlainObject(raw)) {
    return { ok: false, error: "请求内容必须是 JSON 对象" };
  }
  if (Object.keys(raw).length > MAX_REGISTRATION_KEYS) {
    return { ok: false, error: "请求字段过多" };
  }

  const platform = typeof raw.platform === "string" ? raw.platform.trim().toLowerCase() : "";
  if (!VALID_PLATFORMS.has(platform)) {
    return { ok: false, error: "推送平台仅支持 ios 或 watchos" };
  }

  const rawToken = typeof raw.token === "string" ? raw.token.trim() : "";
  if (
    rawToken.length < MIN_APNS_TOKEN_LENGTH
    || rawToken.length > MAX_APNS_TOKEN_LENGTH
    || !/^[0-9a-fA-F]+$/.test(rawToken)
  ) {
    return { ok: false, error: "推送 token 格式无效" };
  }

  const environment = typeof raw.environment === "string"
    ? raw.environment.trim().toLowerCase()
    : "";
  if (!VALID_ENVIRONMENTS.has(environment)) {
    return { ok: false, error: "推送环境仅支持 production 或 sandbox" };
  }

  return {
    ok: true,
    value: {
      platform,
      token: rawToken.toLowerCase(),
      environment,
    },
  };
}

function registrationKey(deviceID, platform) {
  return `${REGISTRATION_KEY_PREFIX}${deviceID}:${platform}`;
}

async function loadRegistration(kv, deviceID, platform) {
  if (!VALID_PLATFORMS.has(platform)) return null;
  const raw = await kv.get(registrationKey(deviceID, platform));
  if (!raw) return null;
  let record;
  try {
    record = JSON.parse(String(raw));
  } catch {
    return null;
  }
  if (
    !isPlainObject(record)
    || record.device_id !== deviceID
    || record.platform !== platform
    || !VALID_ENVIRONMENTS.has(record.environment)
    || typeof record.token !== "string"
    || !/^[0-9a-f]{64,128}$/.test(record.token)
  ) {
    return null;
  }
  return record;
}

function clientIP(headers) {
  return (headers.get("CF-Connecting-IP")
    || headers.get("EO-Connecting-IP")
    || headers.get("X-Forwarded-For")?.split(",")[0]
    || "unknown").trim();
}

async function enforcePushRegistrationRateLimit(request, env, deviceID) {
  const kv = env?.RATE_LIMIT_KV;
  if (!kv) return { ok: true };
  const nowSeconds = Math.floor(Date.now() / 1000);
  const hourBucket = Math.floor(nowSeconds / 3600);
  const retryAfter = Math.max(1, 3600 - (nowSeconds % 3600));
  const ipHash = await sha256Hex(clientIP(request.headers));
  const deviceKey = `goco:push:rate:device:${deviceID}:${hourBucket}`;
  const ipKey = `goco:push:rate:ip:${ipHash}:${hourBucket}`;
  const deviceCount = Number.parseInt(String(await kv.get(deviceKey) || "0"), 10) || 0;
  if (deviceCount >= REGISTRATION_RATE_LIMIT_DEVICE_HOURLY) {
    return { ok: false, status: 429, error: "推送注册过于频繁，请稍后再试", retryAfter };
  }
  const ipCount = Number.parseInt(String(await kv.get(ipKey) || "0"), 10) || 0;
  if (ipCount >= REGISTRATION_RATE_LIMIT_IP_HOURLY) {
    return { ok: false, status: 429, error: "当前网络推送注册过于频繁，请稍后再试", retryAfter };
  }
  await Promise.all([
    kv.put(deviceKey, String(deviceCount + 1), { expirationTtl: 3600 }),
    kv.put(ipKey, String(ipCount + 1), { expirationTtl: 3600 }),
  ]);
  return { ok: true };
}

async function handlePushRegistration(request, env, url) {
  if (url.pathname !== "/v1/push/registrations") return null;
  if (request.method !== "POST" && request.method !== "DELETE") {
    return jsonResponse(
      { ok: false, error: "不支持的请求方法" },
      405,
      { allow: "POST, DELETE" },
    );
  }

  const device = await verifyDeviceAuth(request.headers);
  if (!device) {
    return jsonResponse({ ok: false, error: "缺少或无效的设备凭据" }, 401);
  }

  const kv = env?.RATE_LIMIT_KV;
  if (!kv) {
    return jsonResponse({ ok: false, error: "推送注册服务尚未配置存储" }, 503);
  }

  const limited = await enforcePushRegistrationRateLimit(request, env, device.deviceID);
  if (!limited.ok) {
    return jsonResponse(
      { ok: false, error: limited.error },
      limited.status,
      { "retry-after": String(limited.retryAfter) },
    );
  }

  if (request.method === "DELETE") {
    const platform = (url.searchParams.get("platform") || "").trim().toLowerCase();
    if (!VALID_PLATFORMS.has(platform)) {
      return jsonResponse({ ok: false, error: "缺少有效 platform 参数" }, 400);
    }
    await kv.delete(registrationKey(device.deviceID, platform));
    logEvent({
      event: "push_registration_deleted",
      platform,
    });
    return jsonResponse({ ok: true }, 200);
  }

  const bodyResult = await readBodyWithLimit(request, MAX_REGISTRATION_BODY_BYTES);
  if (!bodyResult.ok) {
    return jsonResponse({ ok: false, error: "请求内容过大" }, 413);
  }
  const parsed = parseJsonBytes(bodyResult.bytes);
  if (!parsed.ok) {
    return jsonResponse({ ok: false, error: "请求体不是有效的 JSON" }, 400);
  }

  const validation = validateRegistrationPayload(parsed.value);
  if (!validation.ok) {
    return jsonResponse({ ok: false, error: validation.error }, 400);
  }

  const { platform, token, environment } = validation.value;
  const updatedAt = new Date().toISOString();
  const record = {
    device_id: device.deviceID,
    platform,
    token,
    environment,
    updated_at: updatedAt,
  };
  await kv.put(
    registrationKey(device.deviceID, platform),
    JSON.stringify(record),
    { expirationTtl: REGISTRATION_TTL_SECONDS },
  );
  logEvent({
    event: "push_registration_saved",
    platform,
    environment,
  });
  return jsonResponse({
    ok: true,
    registration: {
      platform,
      environment,
      updated_at: updatedAt,
    },
  }, 200);
}

async function verifyGitHubSignature(header, rawBody, secret) {
  if (typeof header !== "string" || typeof secret !== "string" || !secret) return false;
  const match = /^sha256=([0-9a-f]{64})$/i.exec(header.trim());
  if (!match) return false;
  const expected = await hmacHex(secret, rawBody);
  return constantTimeEqualStrings(match[1].toLowerCase(), expected);
}

function issueLabelNames(issue) {
  if (!Array.isArray(issue?.labels)) return [];
  return issue.labels
    .map((label) => (typeof label === "string" ? label : label?.name))
    .filter((label) => typeof label === "string")
    .map((label) => label.trim())
    .filter(Boolean);
}

function extractDeviceID(issueBody) {
  const match = /<!--\s*goco-feedback:device-id:([0-9a-f]{64})\s*-->/i.exec(String(issueBody || ""));
  return match ? match[1].toLowerCase() : null;
}

function isFeedbackIssue(issue) {
  const labels = issueLabelNames(issue).map((label) => label.toLowerCase());
  return labels.includes("source/app-feedback");
}

function inferWebhookEventName(request, payload) {
  const header = (request.headers.get("X-GitHub-Event") || "").trim().toLowerCase();
  if (header) return header;
  if (isPlainObject(payload?.comment) && isPlainObject(payload?.issue)) return "issue_comment";
  if (isPlainObject(payload?.issue)) return "issues";
  return "";
}

function normalizeWebhookEvent(eventName, payload) {
  const action = typeof payload?.action === "string"
    ? payload.action.trim().toLowerCase()
    : "";
  const issue = payload?.issue;
  const issueNumber = Number(issue?.number);
  if (!Number.isInteger(issueNumber) || issueNumber <= 0 || !isFeedbackIssue(issue)) {
    return { event: null, ignoredReason: "not_feedback_issue" };
  }
  if (issue?.pull_request) {
    return { event: null, ignoredReason: "pull_request" };
  }

  const deviceID = extractDeviceID(issue?.body);
  if (!deviceID) {
    return { event: null, ignoredReason: "missing_device_id" };
  }

  if (eventName === "issue_comment") {
    if (action !== "created") {
      return { event: null, ignoredReason: "unsupported_action" };
    }
    const comment = payload?.comment;
    const association = typeof comment?.author_association === "string"
      ? comment.author_association.trim().toUpperCase()
      : "";
    if (!DEVELOPER_ASSOCIATIONS.has(association)) {
      return { event: null, ignoredReason: "not_developer" };
    }
    const commentBody = typeof comment?.body === "string" ? comment.body : "";
    if (/goco-feedback:user:/i.test(commentBody)) {
      return { event: null, ignoredReason: "user_comment" };
    }
    const commentID = comment?.id;
    return {
      event: {
        type: "developer_reply",
        eventId: `comment:${issueNumber}:${commentID ?? fallbackCommentID(commentBody, comment)}`,
        issueNumber,
        deviceID,
        commentBody,
      },
      ignoredReason: null,
    };
  }

  if (eventName === "issues") {
    if (action === "labeled") {
      const labelName = typeof payload?.label?.name === "string"
        ? payload.label.name.trim().toLowerCase()
        : "";
      if (labelName !== "status/resolved") {
        return { event: null, ignoredReason: "unsupported_label" };
      }
      if (String(issue?.state || "").toLowerCase() === "closed") {
        return { event: null, ignoredReason: "resolved_while_closed" };
      }
      return {
        event: {
          type: "resolved",
          eventId: `resolved:${issueNumber}:${issue?.updated_at || ""}`,
          issueNumber,
          deviceID,
        },
        ignoredReason: null,
      };
    }

    if (action === "closed") {
      return {
        event: {
          type: "closed",
          eventId: `closed:${issueNumber}:${issue?.closed_at || issue?.updated_at || ""}`,
          issueNumber,
          deviceID,
        },
        ignoredReason: null,
      };
    }
    return { event: null, ignoredReason: "unsupported_action" };
  }

  return { event: null, ignoredReason: "unsupported_event" };
}

function fallbackCommentID(commentBody, comment) {
  const timestamp = comment?.created_at || "";
  return `${timestamp}:${commentBody.length}:${commentBody.slice(0, 24)}`;
}

function truncateChars(value, limit) {
  const chars = Array.from(String(value));
  if (chars.length <= limit) return chars.join("");
  if (limit <= 1) return chars.slice(0, limit).join("");
  return `${chars.slice(0, limit - 1).join("")}…`;
}

function sanitizeNotificationText(value, maxChars) {
  const cleaned = String(value || "")
    .replace(/<!--[\s\S]*?-->/g, " ")
    .replace(/[\u0000-\u001F\u007F]/g, " ")
    .replace(/\s+/g, " ")
    .trim();
  return truncateChars(cleaned, maxChars);
}

function buildNotificationPayload(event) {
  let title;
  let body;

  if (event.type === "developer_reply") {
    title = "开发者回复了你的反馈";
    const snippet = sanitizeNotificationText(event.commentBody, 100);
    body = snippet
      ? `工单 #${event.issueNumber}：${snippet}`
      : `工单 #${event.issueNumber} 有新回复。`;
  } else if (event.type === "resolved") {
    title = "反馈已解决";
    body = `工单 #${event.issueNumber} 已标记为已解决。`;
  } else {
    title = "反馈工单已关闭";
    body = `工单 #${event.issueNumber} 已关闭。`;
  }

  return {
    route: "feedback",
    issue_number: event.issueNumber,
    aps: {
      alert: {
        title,
        body: truncateChars(body, MAX_NOTIFICATION_BODY_CHARS),
      },
      sound: "default",
      "thread-id": FEEDBACK_THREAD_ID,
    },
  };
}

function apnsTopicForPlatform(env, platform) {
  if (platform === "watchos") {
    return getSecret(env?.APNS_WATCHOS_TOPIC) || DEFAULT_WATCHOS_TOPIC;
  }
  return getSecret(env?.APNS_IOS_TOPIC) || DEFAULT_IOS_TOPIC;
}

function getApnsConfig(env) {
  const keyId = getSecret(env?.APNS_KEY_ID);
  const teamId = getSecret(env?.APNS_TEAM_ID);
  const privateKey = getSecret(env?.APNS_PRIVATE_KEY);
  if (!keyId || !teamId || !privateKey) {
    return { ok: false };
  }
  return {
    ok: true,
    config: {
      keyId,
      teamId,
      privateKey,
    },
  };
}

function decodePrivateKeyPem(rawValue) {
  let pem = getSecret(rawValue);
  if (!pem) throw new ApnsConfigurationError("missing private key");
  if (!pem.includes("-----BEGIN")) {
    const compact = pem.replace(/\s+/g, "");
    let binary;
    try {
      binary = atob(compact);
    } catch {
      throw new ApnsConfigurationError("invalid base64 private key");
    }
    const decoded = new Uint8Array(binary.length);
    for (let index = 0; index < binary.length; index += 1) {
      decoded[index] = binary.charCodeAt(index);
    }
    pem = new TextDecoder().decode(decoded);
  }
  pem = pem.replace(/\\n/g, "\n");
  const match = /-----BEGIN ([A-Z0-9 ]+)-----([\s\S]*?)-----END \1-----/.exec(pem);
  if (!match) throw new ApnsConfigurationError("unsupported private key format");
  const base64 = match[2].replace(/\s+/g, "");
  let binary;
  try {
    binary = atob(base64);
  } catch {
    throw new ApnsConfigurationError("invalid PEM private key");
  }
  const bytes = new Uint8Array(binary.length);
  for (let index = 0; index < binary.length; index += 1) {
    bytes[index] = binary.charCodeAt(index);
  }
  return bytes;
}

async function importApnsPrivateKey(config) {
  const cacheKey = `${config.keyId}\u0000${config.teamId}\u0000${config.privateKey}`;
  const cached = privateKeyCache.get(cacheKey);
  if (cached) return { cacheKey, key: cached };
  const pkcs8 = decodePrivateKeyPem(config.privateKey);
  let key;
  try {
    key = await crypto.subtle.importKey(
      "pkcs8",
      pkcs8,
      { name: "ECDSA", namedCurve: "P-256" },
      false,
      ["sign"],
    );
  } catch {
    throw new ApnsConfigurationError("APNs private key import failed");
  }
  privateKeyCache.set(cacheKey, key);
  return { cacheKey, key };
}

async function getApnsJwt(env, nowMilliseconds = Date.now()) {
  const configResult = getApnsConfig(env);
  if (!configResult.ok) throw new ApnsConfigurationError("APNs configuration missing");
  const { config } = configResult;
  const nowSeconds = Math.floor(nowMilliseconds / 1000);
  const { cacheKey, key } = await importApnsPrivateKey(config);

  const cached = jwtCache.get(cacheKey);
  if (cached && nowSeconds < cached.expiresAt) {
    return cached.token;
  }

  const header = stringToBase64Url(JSON.stringify({
    alg: "ES256",
    kid: config.keyId,
  }));
  const payload = stringToBase64Url(JSON.stringify({
    iss: config.teamId,
    iat: nowSeconds,
  }));
  const signingInput = `${header}.${payload}`;
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    key,
    textEncoder.encode(signingInput),
  );
  const token = `${signingInput}.${bytesToBase64Url(signature)}`;
  if (jwtCache.size > 16) jwtCache.clear();
  jwtCache.set(cacheKey, {
    token,
    expiresAt: nowSeconds + JWT_CACHE_TTL_SECONDS,
  });
  return token;
}

function clearApnsJwtCache() {
  jwtCache.clear();
  privateKeyCache.clear();
}

function defaultSleep(milliseconds) {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}

async function readApnsReason(response) {
  try {
    const text = await response.text();
    if (!text) return "";
    const parsed = JSON.parse(text);
    const reason = typeof parsed?.reason === "string" ? parsed.reason : "";
    return /^[A-Za-z0-9_.-]{1,64}$/.test(reason) ? reason : "";
  } catch {
    return "";
  }
}

async function sendApnsNotification({
  env,
  platform,
  token,
  environment,
  payload,
  nowMilliseconds = Date.now(),
  fetchImpl = globalThis.fetch,
  sleep = defaultSleep,
  retryDelaysMs = APNS_RETRY_DELAYS_MS,
}) {
  const jwt = await getApnsJwt(env, nowMilliseconds);
  const origin = environment === "sandbox"
    ? "https://api.sandbox.push.apple.com"
    : "https://api.push.apple.com";
  const url = `${origin}/3/device/${encodeURIComponent(token)}`;
  const headers = {
    authorization: `bearer ${jwt}`,
    "apns-topic": apnsTopicForPlatform(env, platform),
    "apns-push-type": "alert",
    "apns-priority": "10",
    "content-type": "application/json",
  };
  const body = JSON.stringify(payload);

  let lastStatus = 0;
  let lastReason = "";
  for (let attempt = 1; attempt <= APNS_MAX_ATTEMPTS; attempt += 1) {
    let response;
    try {
      response = await fetchImpl(url, { method: "POST", headers, body });
    } catch {
      lastStatus = 0;
      lastReason = "network_error";
      if (attempt < APNS_MAX_ATTEMPTS) {
        await sleep(retryDelaysMs[Math.min(attempt - 1, retryDelaysMs.length - 1)] ?? 0);
        continue;
      }
      return {
        ok: false,
        status: 0,
        reason: "network_error",
        attempts: attempt,
        unregistered: false,
      };
    }

    const status = Number(response?.status || 0);
    lastStatus = status;
    if (status === 200 || response?.ok === true) {
      return {
        ok: true,
        status: 200,
        reason: "",
        attempts: attempt,
        unregistered: false,
      };
    }

    lastReason = await readApnsReason(response);
    if (status === 410) {
      return {
        ok: false,
        status: 410,
        reason: lastReason || "Unregistered",
        attempts: attempt,
        unregistered: true,
      };
    }

    const retryable = status === 429 || status >= 500 || status === 0;
    if (retryable && attempt < APNS_MAX_ATTEMPTS) {
      await sleep(retryDelaysMs[Math.min(attempt - 1, retryDelaysMs.length - 1)] ?? 0);
      continue;
    }
    return {
      ok: false,
      status,
      reason: lastReason,
      attempts: attempt,
      unregistered: false,
    };
  }

  return {
    ok: false,
    status: lastStatus,
    reason: lastReason,
    attempts: APNS_MAX_ATTEMPTS,
    unregistered: false,
  };
}

async function buildSentKey(eventID, deviceID, platform, token) {
  const tokenHash = await sha256Hex(token);
  const digest = await sha256Hex(`${eventID}:${deviceID}:${platform}:${tokenHash}`);
  return `${SENT_KEY_PREFIX}${digest}`;
}

async function handleGitHubWebhook(request, env) {
  if (request.method !== "POST") {
    return jsonResponse(
      { ok: false, error: "不支持的请求方法" },
      405,
      { allow: "POST" },
    );
  }

  const webhookSecret = getSecret(env?.GITHUB_WEBHOOK_SECRET);
  if (!webhookSecret) {
    return jsonResponse({ ok: false, error: "GitHub Webhook 尚未配置签名密钥" }, 503);
  }

  const bodyResult = await readBodyWithLimit(request, MAX_WEBHOOK_BODY_BYTES);
  if (!bodyResult.ok) {
    return jsonResponse({ ok: false, error: "请求内容过大" }, 413);
  }
  const rawBody = bodyResult.bytes;

  const signature = request.headers.get("X-Hub-Signature-256") || "";
  if (!await verifyGitHubSignature(signature, rawBody, webhookSecret)) {
    return jsonResponse({ ok: false, error: "缺少或无效的 Webhook 签名" }, 401);
  }

  const parsed = parseJsonBytes(rawBody);
  if (!parsed.ok || !isPlainObject(parsed.value)) {
    return jsonResponse({ ok: false, error: "Webhook 请求体不是有效的 JSON" }, 400);
  }
  const webhookPayload = parsed.value;

  const payloadRepo = typeof webhookPayload?.repository?.full_name === "string"
    ? webhookPayload.repository.full_name.trim().toLowerCase()
    : "";
  const expectedRepo = getRepo(env);
  if (!payloadRepo || payloadRepo !== expectedRepo.toLowerCase()) {
    logEvent({
      event: "webhook_ignored",
      reason: "repository",
      repo: payloadRepo || null,
      expectedRepo,
    });
    return jsonResponse({ ok: true, ignored: true, reason: "repository" }, 200);
  }

  const eventName = inferWebhookEventName(request, webhookPayload);
  const normalized = normalizeWebhookEvent(eventName, webhookPayload);
  if (!normalized.event) {
    return jsonResponse(
      { ok: true, ignored: true, reason: normalized.ignoredReason || "ignored" },
      200,
    );
  }
  const event = normalized.event;

  const apnsConfig = getApnsConfig(env);
  if (!apnsConfig.ok) {
    return jsonResponse({ ok: false, error: "APNs 配置不完整" }, 503);
  }
  try {
    await getApnsJwt(env);
  } catch {
    return jsonResponse({ ok: false, error: "APNs 配置无效" }, 503);
  }

  const kv = env?.RATE_LIMIT_KV;
  if (!kv) {
    return jsonResponse({ ok: false, error: "推送服务尚未配置存储" }, 503);
  }

  const registrations = [];
  for (const platform of ["ios", "watchos"]) {
    const registration = await loadRegistration(kv, event.deviceID, platform);
    if (registration) registrations.push(registration);
  }

  if (registrations.length === 0) {
    logEvent({
      event: "push_skipped",
      kind: event.type,
      issueNumber: event.issueNumber,
      reason: "no_registration",
    });
    return jsonResponse({ ok: true, delivered: 0, deduped: 0, unregistered: 0, failed: 0 }, 200);
  }

  const notificationPayload = buildNotificationPayload(event);
  let delivered = 0;
  let deduped = 0;
  let unregistered = 0;
  let failed = 0;

  const outcomes = await Promise.all(registrations.map(async (registration) => {
    const sentKey = await buildSentKey(
      event.eventId,
      event.deviceID,
      registration.platform,
      registration.token,
    );
    if (await kv.get(sentKey)) {
      return "deduped";
    }

    let result;
    try {
      result = await sendApnsNotification({
        env,
        platform: registration.platform,
        token: registration.token,
        environment: registration.environment,
        payload: notificationPayload,
      });
    } catch (error) {
      result = {
        ok: false,
        status: 0,
        reason: error instanceof ApnsConfigurationError ? "configuration_error" : "send_error",
        attempts: 0,
        unregistered: false,
      };
    }

    if (result.ok) {
      await kv.put(sentKey, "1", { expirationTtl: SENT_TTL_SECONDS });
    } else if (result.unregistered) {
      await kv.delete(registrationKey(event.deviceID, registration.platform));
    }

    logEvent({
      event: "push_delivery",
      kind: event.type,
      issueNumber: event.issueNumber,
      platform: registration.platform,
      environment: registration.environment,
      status: result.status,
      attempts: result.attempts,
      unregistered: result.unregistered,
      reason: result.reason || "",
    });
    if (result.ok) return "delivered";
    if (result.unregistered) return "unregistered";
    return "failed";
  }));

  for (const outcome of outcomes) {
    if (outcome === "delivered") delivered += 1;
    else if (outcome === "deduped") deduped += 1;
    else if (outcome === "unregistered") unregistered += 1;
    else failed += 1;
  }

  const status = failed > 0 ? 502 : 200;
  return jsonResponse(
    {
      ok: failed === 0,
      delivered,
      deduped,
      unregistered,
      failed,
    },
    status,
  );
}

export async function handlePushRequest(request, env = {}) {
  const url = new URL(request.url);
  if (url.pathname === "/v1/push/registrations") {
    return handlePushRegistration(request, env, url);
  }
  if (url.pathname === "/v1/github/webhook") {
    return handleGitHubWebhook(request, env);
  }
  return null;
}

export {
  REGISTRATION_KEY_PREFIX,
  SENT_KEY_PREFIX,
  buildNotificationPayload,
  buildSentKey,
  clearApnsJwtCache,
  extractDeviceID,
  getApnsJwt,
  registrationKey,
  sendApnsNotification,
  validateRegistrationPayload,
  verifyGitHubSignature,
};
