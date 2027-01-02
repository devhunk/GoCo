import { renderTelemetryDashboardResponse } from "./telemetry-dashboard.js";
import {
  computeEvents,
  computeFeatures,
  computeGeo,
  computeInstallDetail,
  computeInstallsList,
  computeIps,
  computeOverview,
  computeReleases,
  parseFilterParams,
  parseIntParam,
  queryFirstRow,
} from "./telemetry-analytics.js";

const MAX_BODY_BYTES = 128 * 1024;
const MAX_LOGIN_BODY_BYTES = 4 * 1024;
const MAX_EVENTS_PER_BATCH = 50;
const MAX_STRING_LENGTH = 128;
const MAX_ARRAY_LENGTH = 16;
const SIGNATURE_TOLERANCE_SECONDS = 600;

export const TELEMETRY_RATE_LIMIT_INSTALL_HOURLY = 60;
export const TELEMETRY_RATE_LIMIT_IP_HOURLY = 240;
export const TELEMETRY_RATE_LIMIT_IP_DAILY = 1000;
const HOUR_SECONDS = 3600;
const DAY_SECONDS = 86400;

const SESSION_COOKIE_NAME = "goco_telemetry_session";
const SESSION_MAX_AGE_SECONDS = 43200; // 12 hours
const LOGIN_FAIL_WINDOW_SECONDS = 900; // 15 minutes
const LOGIN_FAIL_MAX_ATTEMPTS = 10;

const HEX64_PATTERN = /^[0-9a-f]{64}$/i;
const ID_PATTERN = /^(?:[0-9a-f]{16,64}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$/i;
const ISO8601_PATTERN = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/;

const VALID_PLATFORMS = new Set(["ios", "watchos"]);
const VALID_CHANNELS = new Set(["appstore", "testflight", "debug", "unknown"]);

export const FORBIDDEN_PROPERTY_KEYS = Object.freeze([
  "title",
  "artist",
  "album",
  "query",
  "keyword",
  "song_name",
  "track_name",
  "playlist_name",
  "user_id",
  "uid",
  "cookie",
  "token",
  "password",
  "download_url",
]);
const FORBIDDEN_KEY_SET = new Set(FORBIDDEN_PROPERTY_KEYS);

const enumSpec = (values) => Object.freeze({ type: "enum", values: new Set(values) });
const STR = Object.freeze({ type: "string" });
const BOOL = Object.freeze({ type: "boolean" });
const INT = Object.freeze({ type: "int" });
const STR_ARR = Object.freeze({ type: "string_array" });

const DELIVERY_MODES = [
  "stream_official",
  "stream_unblock",
  "stream_plugin_proxy",
  "cache",
  "offline",
  "local",
  "remote_iphone",
];
const PLUGIN_ORIGINS_WITH_NONE = ["official", "custom", "none"];
const WATCH_ROUTES = ["local", "remote_iphone"];

export const EVENT_PROPERTY_SCHEMAS = Object.freeze({
  app_launch: Object.freeze({
    cold_start: BOOL,
    watch_paired: BOOL,
    watch_app_installed: BOOL,
    icloud_sync_enabled: BOOL,
    connected_platforms: STR_ARR,
    installed_plugin_count: INT,
    official_plugin_count: INT,
    custom_plugin_count: INT,
  }),
  session_end: Object.freeze({
    duration_ms: INT,
    duration_bucket: STR,
    tracks_started: INT,
    playback_errors: INT,
  }),
  playback_start: Object.freeze({
    source_platform: STR,
    delivery_mode: enumSpec(DELIVERY_MODES),
    unblock_source: STR,
    plugin_id: STR,
    plugin_origin: enumSpec(PLUGIN_ORIGINS_WITH_NONE),
    requested_quality: STR,
    served_quality: STR,
    is_trial: BOOL,
    watch_route: enumSpec(WATCH_ROUTES),
    audio_output: enumSpec(["bluetooth_external", "speaker_longform", "speaker_compat"]),
  }),
  playback_complete: Object.freeze({
    source_platform: STR,
    delivery_mode: STR,
    served_quality: STR,
    completed: BOOL,
    duration_bucket: STR,
    auto_upgraded: BOOL,
  }),
  playback_error: Object.freeze({
    source_platform: STR,
    delivery_mode: STR,
    unblock_source: STR,
    plugin_id: STR,
    plugin_origin: enumSpec(PLUGIN_ORIGINS_WITH_NONE),
    error_category: enumSpec([
      "network",
      "timeout",
      "copyright_or_vip",
      "login_required",
      "no_match",
      "no_stream",
      "decode_or_codec",
      "audio_session",
      "local_missing",
      "cellular_disabled",
      "remote_unreachable",
      "other",
    ]),
    is_terminal: BOOL,
    retry_count: INT,
    watch_route: enumSpec(WATCH_ROUTES),
  }),
  watch_transfer_result: Object.freeze({
    outcome: enumSpec(["stored", "failed"]),
    channel: enumSpec(["watch_connectivity", "watch_direct_download", "qishui_cow"]),
    source_platform: STR,
    encoding: STR,
    size_bucket: STR,
    duration_bucket: STR,
    failure_reason: enumSpec([
      "insufficient_space",
      "unreadable",
      "send_failed",
      "network",
      "other",
    ]),
  }),
  sync_result: Object.freeze({
    sync_type: enumSpec([
      "watch_accounts",
      "watch_playlists",
      "icloud_accounts",
      "icloud_config",
      "icloud_plugins",
      "folder_sync",
    ]),
    direction: enumSpec(["push", "pull", "bidirectional"]),
    outcome: enumSpec(["success", "queued", "failed"]),
    error_category: STR,
    item_count_bucket: STR,
  }),
  plugin_action: Object.freeze({
    action: enumSpec(["install", "update", "uninstall", "state_change"]),
    plugin_id: STR,
    plugin_version: STR,
    previous_version: STR,
    plugin_origin: enumSpec(["official", "custom"]),
    plugin_state: STR,
    outcome: enumSpec(["success", "failed"]),
    error_category: STR,
  }),
  search_executed: Object.freeze({
    scope: enumSpec(["all", "single_platform"]),
    target_platform: STR,
    search_tab: enumSpec(["all", "songs", "artists", "albums", "playlists"]),
    result_status: enumSpec(["hit", "empty", "error"]),
    failed_provider_count: INT,
    latency_bucket: STR,
  }),
  lyrics_loaded: Object.freeze({
    track_platform: STR,
    requested_source: STR,
    resolved_source: enumSpec([
      "amll",
      "netease",
      "qq",
      "kugou",
      "qishui",
      "bodian",
      "plugin",
      "lrclib",
      "embedded",
      "offline_cache",
      "none",
    ]),
    outcome: enumSpec(["hit", "miss", "error"]),
    cache_hit: BOOL,
    word_timed: BOOL,
    has_translation: BOOL,
    user_initiated: BOOL,
    latency_bucket: STR,
  }),
  update_prompt: Object.freeze({
    action: enumSpec(["shown", "clicked_update", "postponed", "skipped", "manual_check"]),
    target_version: STR,
    update_channel: enumSpec(["appstore", "testflight", "none"]),
    outcome: STR,
  }),
  feedback_funnel: Object.freeze({
    action: enumSpec([
      "center_opened",
      "compose_opened",
      "submitted",
      "submit_failed",
      "comment_submitted",
    ]),
    category: STR,
    include_run_log: BOOL,
    error_category: STR,
  }),
});

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder("utf-8", { fatal: true });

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

function getSecret(value) {
  return typeof value === "string" ? value.trim() : "";
}

function isPlainObject(value) {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function countChars(str) {
  return Array.from(str).length;
}

function stripControlChars(str) {
  return String(str).replace(/[\u0000-\u001F\u007F]/g, "");
}

function truncateChars(str, maxChars) {
  const chars = Array.from(str);
  if (chars.length <= maxChars) return str;
  return chars.slice(0, maxChars).join("");
}

function bytesToHex(buffer) {
  const bytes = new Uint8Array(buffer);
  let out = "";
  for (let i = 0; i < bytes.length; i += 1) {
    out += bytes[i].toString(16).padStart(2, "0");
  }
  return out;
}

function hexToBytes(hex) {
  const bytes = new Uint8Array(hex.length / 2);
  for (let i = 0; i < bytes.length; i += 1) {
    bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return bytes;
}

async function sha256Hex(input, truncateLength = 64) {
  const data = typeof input === "string" ? textEncoder.encode(input) : input;
  const digest = await crypto.subtle.digest("SHA-256", data);
  const hex = bytesToHex(digest);
  return truncateLength < 64 ? hex.slice(0, truncateLength) : hex;
}

async function hmacSha256Bytes(secret, message) {
  const key = await crypto.subtle.importKey(
    "raw",
    textEncoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign(
    "HMAC",
    key,
    typeof message === "string" ? textEncoder.encode(message) : message,
  );
  return new Uint8Array(sig);
}

async function constantTimeEqual(a, b) {
  const [sigA, sigB] = await Promise.all([
    hmacSha256Bytes("goco-telemetry-ct-compare-v1", String(a)),
    hmacSha256Bytes("goco-telemetry-ct-compare-v1", String(b)),
  ]);
  let diff = 0;
  for (let i = 0; i < sigA.length; i += 1) {
    diff |= sigA[i] ^ sigB[i];
  }
  return diff === 0;
}

function extractClientIP(headers) {
  const cfIP = (headers.get("CF-Connecting-IP") || "").trim();
  if (cfIP) return cfIP;

  const eoIP = (headers.get("EO-Connecting-IP") || "").trim();
  if (eoIP) return eoIP;

  const xff = headers.get("X-Forwarded-For") || "";
  const first = xff.split(",")[0]?.trim() || "";
  if (first) return first;

  return "unknown";
}

function extractCloudflareMeta(request) {
  const cf = request?.cf;
  if (!cf || typeof cf !== "object") {
    return { country: "", region: "", city: "", asn: null, asOrg: "" };
  }
  const clean = (val, maxLen) =>
    typeof val === "string" ? truncateChars(stripControlChars(val).trim(), maxLen) : "";
  let asn = null;
  if (cf.asn !== undefined && cf.asn !== null && cf.asn !== "") {
    const parsed = Number(cf.asn);
    if (Number.isInteger(parsed) && parsed > 0 && Number.isSafeInteger(parsed)) {
      asn = parsed;
    }
  }
  return {
    country: clean(cf.country, 16),
    region: clean(cf.region, 64),
    city: clean(cf.city, 64),
    asn,
    asOrg: clean(cf.asOrganization, MAX_STRING_LENGTH),
  };
}

async function readBodyWithLimit(request, maxBytes = MAX_BODY_BYTES) {
  const contentLengthHeader = request.headers.get("content-length");
  if (contentLengthHeader !== null && /^\d+$/.test(contentLengthHeader.trim())) {
    const declared = Number.parseInt(contentLengthHeader.trim(), 10);
    if (declared > maxBytes) {
      if (request.body) {
        try {
          await request.body.cancel();
        } catch {
          // ignore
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
          // ignore
        }
        return { ok: false, reason: "too_large" };
      }
      chunks.push(value);
    }
  } finally {
    try {
      reader.releaseLock();
    } catch {
      // ignore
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

async function verifyTelemetrySignature(headers, rawBodyBytes, secret, nowSeconds) {
  const timestampHeader = (headers.get("X-GoCo-Timestamp") || "").trim();
  const signatureHeader = (headers.get("X-GoCo-Signature") || "").trim();

  if (!/^\d+$/.test(timestampHeader)) {
    return { ok: false, error: "缺少或无效的时间戳签名头" };
  }

  const timestamp = Number.parseInt(timestampHeader, 10);
  if (!Number.isSafeInteger(timestamp) || Math.abs(nowSeconds - timestamp) > SIGNATURE_TOLERANCE_SECONDS) {
    return { ok: false, error: "请求签名已过期" };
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
  const valid = await crypto.subtle.verify("HMAC", key, hexToBytes(sigMatch[1]), payload);
  if (!valid) {
    return { ok: false, error: "请求签名校验失败" };
  }
  return { ok: true };
}

function findForbiddenKey(value, depth = 0) {
  if (depth > 8 || value === null || typeof value !== "object") return null;
  if (Array.isArray(value)) {
    for (const item of value) {
      const found = findForbiddenKey(item, depth + 1);
      if (found) return found;
    }
    return null;
  }
  for (const [key, nested] of Object.entries(value)) {
    if (FORBIDDEN_KEY_SET.has(key.toLowerCase())) {
      return key;
    }
    const found = findForbiddenKey(nested, depth + 1);
    if (found) return found;
  }
  return null;
}

function validateEnvString(value, fieldName) {
  if (value === undefined || value === null) return { ok: true, value: "" };
  if (typeof value !== "string") {
    return { ok: false, error: `environment.${fieldName} 必须是字符串` };
  }
  const cleaned = stripControlChars(value).trim();
  if (countChars(cleaned) > MAX_STRING_LENGTH) {
    return { ok: false, error: `environment.${fieldName} 超过 ${MAX_STRING_LENGTH} 个字符` };
  }
  return { ok: true, value: cleaned };
}

export function validateTelemetryBatch(raw) {
  if (!isPlainObject(raw)) {
    return { ok: false, error: "请求体必须是 JSON 对象" };
  }

  if (raw.schema_version !== 1) {
    return { ok: false, error: "不支持的 schema_version" };
  }

  if (typeof raw.install_id !== "string" || !HEX64_PATTERN.test(raw.install_id)) {
    return { ok: false, error: "install_id 必须是 64 位十六进制字符串" };
  }
  const installId = raw.install_id.toLowerCase();

  if (!isPlainObject(raw.environment)) {
    return { ok: false, error: "缺少 environment 对象" };
  }

  const platform = typeof raw.environment.platform === "string"
    ? raw.environment.platform.trim()
    : "";
  if (!VALID_PLATFORMS.has(platform)) {
    return { ok: false, error: "不支持的 platform" };
  }

  let distributionChannel = "unknown";
  if (raw.environment.distribution_channel !== undefined && raw.environment.distribution_channel !== null) {
    if (typeof raw.environment.distribution_channel !== "string") {
      return { ok: false, error: "environment.distribution_channel 必须是字符串" };
    }
    const chan = raw.environment.distribution_channel.trim();
    if (!VALID_CHANNELS.has(chan)) {
      return { ok: false, error: "不支持的 distribution_channel" };
    }
    distributionChannel = chan;
  }

  const envFields = {};
  for (const field of ["app_version", "app_build", "git_commit", "os_version", "device_model", "locale", "timezone"]) {
    const res = validateEnvString(raw.environment[field], field);
    if (!res.ok) return res;
    envFields[field] = res.value;
  }

  if (!Array.isArray(raw.events) || raw.events.length === 0) {
    return { ok: false, error: "events 必须是非空数组" };
  }
  if (raw.events.length > MAX_EVENTS_PER_BATCH) {
    return { ok: false, error: `单批事件不能超过 ${MAX_EVENTS_PER_BATCH} 条` };
  }

  const events = [];
  for (let i = 0; i < raw.events.length; i += 1) {
    const item = raw.events[i];
    if (!isPlainObject(item)) {
      return { ok: false, error: `events[${i}] 必须是对象` };
    }

    if (typeof item.event_id !== "string" || !ID_PATTERN.test(item.event_id)) {
      return { ok: false, error: `events[${i}].event_id 格式无效` };
    }
    if (typeof item.session_id !== "string" || !ID_PATTERN.test(item.session_id)) {
      return { ok: false, error: `events[${i}].session_id 格式无效` };
    }

    const name = typeof item.name === "string" ? item.name.trim() : "";
    const schema = Object.prototype.hasOwnProperty.call(EVENT_PROPERTY_SCHEMAS, name)
      ? EVENT_PROPERTY_SCHEMAS[name]
      : null;
    if (!schema) {
      return { ok: false, error: `不支持的事件类型: ${name || "(空)"}` };
    }

    if (
      typeof item.occurred_at !== "string"
      || !ISO8601_PATTERN.test(item.occurred_at)
      || Number.isNaN(Date.parse(item.occurred_at))
    ) {
      return { ok: false, error: `events[${i}].occurred_at 必须是有效的 ISO8601 时间` };
    }

    const propsRaw = item.properties === undefined ? {} : item.properties;
    if (!isPlainObject(propsRaw)) {
      return { ok: false, error: `events[${i}].properties 必须是对象` };
    }

    const forbiddenKey = findForbiddenKey(propsRaw);
    if (forbiddenKey) {
      return { ok: false, error: `events[${i}].properties 包含禁用字段: ${forbiddenKey}` };
    }

    const cleanProps = {};
    for (const [propKey, propVal] of Object.entries(propsRaw)) {
      if (!Object.prototype.hasOwnProperty.call(schema, propKey)) {
        return { ok: false, error: `events[${i}].properties 包含未允许字段: ${propKey}` };
      }
      const rule = schema[propKey];
      if (rule.type === "boolean") {
        if (typeof propVal !== "boolean") {
          return { ok: false, error: `events[${i}].properties.${propKey} 必须是布尔值` };
        }
        cleanProps[propKey] = propVal;
      } else if (rule.type === "int") {
        if (typeof propVal !== "number" || !Number.isInteger(propVal) || !Number.isSafeInteger(propVal) || propVal < 0) {
          return { ok: false, error: `events[${i}].properties.${propKey} 必须是非负整数` };
        }
        cleanProps[propKey] = propVal;
      } else if (rule.type === "string") {
        if (typeof propVal !== "string") {
          return { ok: false, error: `events[${i}].properties.${propKey} 必须是字符串` };
        }
        const cleaned = stripControlChars(propVal).trim();
        if (countChars(cleaned) > MAX_STRING_LENGTH) {
          return { ok: false, error: `events[${i}].properties.${propKey} 超过 ${MAX_STRING_LENGTH} 个字符` };
        }
        cleanProps[propKey] = cleaned;
      } else if (rule.type === "enum") {
        if (typeof propVal !== "string" || !rule.values.has(propVal)) {
          return { ok: false, error: `events[${i}].properties.${propKey} 取值无效` };
        }
        cleanProps[propKey] = propVal;
      } else if (rule.type === "string_array") {
        if (!Array.isArray(propVal) || propVal.length > MAX_ARRAY_LENGTH) {
          return { ok: false, error: `events[${i}].properties.${propKey} 必须是最多 ${MAX_ARRAY_LENGTH} 项的字符串数组` };
        }
        const arr = [];
        for (const entry of propVal) {
          if (typeof entry !== "string") {
            return { ok: false, error: `events[${i}].properties.${propKey} 数组元素必须是字符串` };
          }
          const cleaned = stripControlChars(entry).trim();
          if (countChars(cleaned) > MAX_STRING_LENGTH) {
            return { ok: false, error: `events[${i}].properties.${propKey} 元素超过 ${MAX_STRING_LENGTH} 个字符` };
          }
          arr.push(cleaned);
        }
        cleanProps[propKey] = arr;
      }
    }

    events.push({
      eventId: item.event_id.toLowerCase(),
      sessionId: item.session_id.toLowerCase(),
      name,
      occurredAt: item.occurred_at,
      properties: cleanProps,
    });
  }

  return {
    ok: true,
    value: {
      installId,
      environment: {
        platform,
        appVersion: envFields.app_version,
        appBuild: envFields.app_build,
        gitCommit: envFields.git_commit,
        distributionChannel,
        osVersion: envFields.os_version,
        deviceModel: envFields.device_model,
        locale: envFields.locale,
        timezone: envFields.timezone,
      },
      events,
    },
  };
}

function parseCounter(raw) {
  if (raw === null || raw === undefined) return 0;
  const parsed = Number.parseInt(String(raw), 10);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
}

export async function checkTelemetryRateLimitKV(kv, { ipHash, installHash, nowSeconds }) {
  const hourBucket = Math.floor(nowSeconds / HOUR_SECONDS);
  const dayBucket = Math.floor(nowSeconds / DAY_SECONDS);
  const ipHourKey = `tl:ip:h:${ipHash}:${hourBucket}`;
  const ipDayKey = `tl:ip:d:${ipHash}:${dayBucket}`;
  const installHourKey = `tl:ins:h:${installHash}:${hourBucket}`;

  const [ipHourRaw, ipDayRaw, installHourRaw] = await Promise.all([
    kv.get(ipHourKey),
    kv.get(ipDayKey),
    kv.get(installHourKey),
  ]);

  const ipHourCount = parseCounter(ipHourRaw);
  const ipDayCount = parseCounter(ipDayRaw);
  const installHourCount = parseCounter(installHourRaw);

  if (installHourCount >= TELEMETRY_RATE_LIMIT_INSTALL_HOURLY) {
    return {
      ok: false,
      retryAfter: Math.max(1, HOUR_SECONDS - (nowSeconds % HOUR_SECONDS)),
      error: "安装上报频率已达每小时上限",
    };
  }
  if (ipHourCount >= TELEMETRY_RATE_LIMIT_IP_HOURLY) {
    return {
      ok: false,
      retryAfter: Math.max(1, HOUR_SECONDS - (nowSeconds % HOUR_SECONDS)),
      error: "IP 上报频率已达每小时上限",
    };
  }
  if (ipDayCount >= TELEMETRY_RATE_LIMIT_IP_DAILY) {
    return {
      ok: false,
      retryAfter: Math.max(1, DAY_SECONDS - (nowSeconds % DAY_SECONDS)),
      error: "IP 上报频率已达每日上限",
    };
  }

  const hourTtl = Math.max(60, (hourBucket + 1) * HOUR_SECONDS - nowSeconds);
  const dayTtl = Math.max(60, (dayBucket + 1) * DAY_SECONDS - nowSeconds);
  await Promise.all([
    kv.put(installHourKey, String(installHourCount + 1), { expirationTtl: hourTtl }),
    kv.put(ipHourKey, String(ipHourCount + 1), { expirationTtl: hourTtl }),
    kv.put(ipDayKey, String(ipDayCount + 1), { expirationTtl: dayTtl }),
  ]);
  return { ok: true };
}

function getTelemetrySigningSecret(env) {
  return getSecret(env?.TELEMETRY_SIGNING_SECRET) || getSecret(env?.FEEDBACK_SIGNING_SECRET);
}

function getTelemetryAdminToken(env) {
  return getSecret(env?.TELEMETRY_ADMIN_TOKEN) || getSecret(env?.FEEDBACK_ADMIN_TOKEN);
}

function getTelemetryDashboardPassword(env) {
  return (
    getSecret(env?.TELEMETRY_DASHBOARD_PASSWORD) ||
    getSecret(env?.TELEMETRY_ADMIN_TOKEN) ||
    getSecret(env?.FEEDBACK_ADMIN_TOKEN)
  );
}

function parseCookies(cookieHeader) {
  const result = {};
  if (!cookieHeader) return result;
  for (const part of cookieHeader.split(";")) {
    const idx = part.indexOf("=");
    if (idx === -1) continue;
    const key = part.slice(0, idx).trim();
    const val = part.slice(idx + 1).trim();
    if (key) result[key] = val;
  }
  return result;
}

async function createSessionToken(adminToken, nowSeconds) {
  const exp = nowSeconds + SESSION_MAX_AGE_SECONDS;
  const nonceBytes = new Uint8Array(16);
  crypto.getRandomValues(nonceBytes);
  const nonce = bytesToHex(nonceBytes);
  const sig = bytesToHex(await hmacSha256Bytes(adminToken, `goco-telemetry-session:v1:${exp}:${nonce}`));
  return { token: `v1.${exp}.${nonce}.${sig}`, exp };
}

async function verifySessionToken(cookieValue, adminToken, nowSeconds) {
  if (typeof cookieValue !== "string") return false;
  const match = /^v1\.(\d+)\.([0-9a-f]{32})\.([0-9a-f]{64})$/.exec(cookieValue);
  if (!match) return false;
  const exp = Number.parseInt(match[1], 10);
  if (!Number.isSafeInteger(exp) || exp <= nowSeconds) return false;
  const nonce = match[2];
  const suppliedSig = match[3];
  const expectedSig = bytesToHex(await hmacSha256Bytes(adminToken, `goco-telemetry-session:v1:${exp}:${nonce}`));
  return constantTimeEqual(suppliedSig, expectedSig);
}

function buildSessionCookie(value, maxAge, isHttps) {
  const parts = [
    `${SESSION_COOKIE_NAME}=${value}`,
    "HttpOnly",
    "SameSite=Strict",
    "Path=/",
    `Max-Age=${maxAge}`,
  ];
  if (isHttps) parts.push("Secure");
  return parts.join("; ");
}

export async function authenticateAdmin(request, env, nowSeconds) {
  const dashboardPassword = getTelemetryDashboardPassword(env);
  const apiToken = getTelemetryAdminToken(env);
  const dedicatedPassword = getSecret(env?.TELEMETRY_DASHBOARD_PASSWORD);
  if (!dashboardPassword && !apiToken) {
    return { ok: false, status: 503, error: "遥测管理接口尚未配置管理凭证" };
  }

  const headerToken = (request.headers.get("X-GoCo-Admin-Token") || "").trim();
  if (headerToken) {
    const matchesApiToken = apiToken ? await constantTimeEqual(headerToken, apiToken) : false;
    const matchesDashboardPassword = dedicatedPassword
      ? await constantTimeEqual(headerToken, dedicatedPassword)
      : false;
    if (!matchesApiToken && !matchesDashboardPassword) {
      return { ok: false, status: 401, error: "管理令牌无效" };
    }
    return { ok: true, method: "header" };
  }

  const cookies = parseCookies(request.headers.get("cookie") || "");
  const sessionCookie = cookies[SESSION_COOKIE_NAME];
  if (sessionCookie) {
    if (!dashboardPassword) {
      return { ok: false, status: 401, error: "会话无效或已过期" };
    }
    const valid = await verifySessionToken(sessionCookie, dashboardPassword, nowSeconds);
    if (!valid) {
      return { ok: false, status: 401, error: "会话无效或已过期" };
    }
    return { ok: true, method: "cookie" };
  }

  return { ok: false, status: 401, error: "需要管理认证" };
}

async function handleTelemetryIngest(request, env, startedAt) {
  if (request.method !== "POST") {
    return jsonResponse({ ok: false, error: "不支持的请求方法" }, 405, { allow: "POST" });
  }

  const nowMs = Date.now();
  const nowSeconds = Math.floor(nowMs / 1000);
  const receivedAt = new Date(nowMs).toISOString();
  const receivedDay = receivedAt.slice(0, 10);

  const bodyResult = await readBodyWithLimit(request, MAX_BODY_BYTES);
  if (!bodyResult.ok) {
    logEvent({ event: "telemetry_rejected_size", status: 413, elapsedMs: Date.now() - startedAt });
    return jsonResponse({ ok: false, error: "请求体过大，最大支持 128 KB" }, 413);
  }

  const signingSecret = getTelemetrySigningSecret(env);
  const allowUnsigned = env?.ALLOW_UNSIGNED_TELEMETRY === "true";
  if (!signingSecret) {
    if (!allowUnsigned) {
      logEvent({ event: "telemetry_signing_unconfigured", status: 503, elapsedMs: Date.now() - startedAt });
      return jsonResponse({ ok: false, error: "遥测服务尚未配置签名密钥" }, 503);
    }
  } else {
    const sigRes = await verifyTelemetrySignature(request.headers, bodyResult.bytes, signingSecret, nowSeconds);
    if (!sigRes.ok) {
      logEvent({ event: "telemetry_rejected_signature", status: 401, elapsedMs: Date.now() - startedAt });
      return jsonResponse({ ok: false, error: sigRes.error }, 401);
    }
  }

  let parsed;
  try {
    parsed = JSON.parse(textDecoder.decode(bodyResult.bytes));
  } catch {
    logEvent({ event: "telemetry_rejected_json", status: 400, elapsedMs: Date.now() - startedAt });
    return jsonResponse({ ok: false, error: "请求体不是有效的 JSON" }, 400);
  }

  const validation = validateTelemetryBatch(parsed);
  if (!validation.ok) {
    logEvent({ event: "telemetry_rejected_validation", status: 400, elapsedMs: Date.now() - startedAt });
    return jsonResponse({ ok: false, error: validation.error }, 400);
  }

  if (!env?.TELEMETRY_DB) {
    logEvent({ event: "telemetry_db_unconfigured", status: 503, elapsedMs: Date.now() - startedAt });
    return jsonResponse({ ok: false, error: "遥测数据库尚未配置" }, 503);
  }

  const batch = validation.value;
  const clientIP = extractClientIP(request.headers);
  const cfMeta = extractCloudflareMeta(request);

  if (env.RATE_LIMITER || env.RATE_LIMIT_KV) {
    const [ipHash, installHash] = await Promise.all([
      sha256Hex(clientIP, 32),
      sha256Hex(batch.installId, 32),
    ]);

    if (env.RATE_LIMITER) {
      const id = env.RATE_LIMITER.idFromName("global");
      const stub = env.RATE_LIMITER.get(id);
      const rlRes = await stub.fetch("https://rate-limiter/telemetry-check", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ ipHash, installHash, nowSeconds }),
      });
      const rlData = await rlRes.json().catch(() => ({}));
      if (!rlRes.ok || !rlData?.ok) {
        const extra = rlData?.retryAfter ? { "retry-after": String(rlData.retryAfter) } : {};
        logEvent({ event: "telemetry_rate_limited", status: 429, backend: "do", elapsedMs: Date.now() - startedAt });
        return jsonResponse({ ok: false, error: rlData?.error || "上报过于频繁" }, 429, extra);
      }
    } else {
      const rlResult = await checkTelemetryRateLimitKV(env.RATE_LIMIT_KV, { ipHash, installHash, nowSeconds });
      if (!rlResult.ok) {
        logEvent({ event: "telemetry_rate_limited", status: 429, backend: "kv", elapsedMs: Date.now() - startedAt });
        return jsonResponse(
          { ok: false, error: rlResult.error },
          429,
          { "retry-after": String(rlResult.retryAfter) },
        );
      }
    }
  }

  // Deduplicate duplicate event_ids within the same batch before writing to D1.
  const seenIds = new Set();
  const uniqueEvents = [];
  for (const ev of batch.events) {
    if (seenIds.has(ev.eventId)) continue;
    seenIds.add(ev.eventId);
    uniqueEvents.push(ev);
  }

  const db = env.TELEMETRY_DB;
  const envInfo = batch.environment;

  const insertStmt = db.prepare(
    `INSERT OR IGNORE INTO telemetry_events (
      event_id, install_id, session_id, event_name, occurred_at, received_at, received_day,
      platform, app_version, app_build, distribution_channel, os_version, device_model,
      locale, timezone, ip, country, region, city, asn, as_org, props_json
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  );

  const insertStmts = uniqueEvents.map((ev) =>
    insertStmt.bind(
      ev.eventId,
      batch.installId,
      ev.sessionId,
      ev.name,
      ev.occurredAt,
      receivedAt,
      receivedDay,
      envInfo.platform,
      envInfo.appVersion,
      envInfo.appBuild,
      envInfo.distributionChannel,
      envInfo.osVersion,
      envInfo.deviceModel,
      envInfo.locale,
      envInfo.timezone,
      clientIP,
      cfMeta.country,
      cfMeta.region,
      cfMeta.city,
      cfMeta.asn,
      cfMeta.asOrg,
      JSON.stringify(ev.properties),
    ),
  );

  const insertResults = await db.batch(insertStmts);
  const acceptedEvents = [];
  for (let i = 0; i < uniqueEvents.length; i += 1) {
    if (Number(insertResults?.[i]?.meta?.changes || 0) > 0) {
      acceptedEvents.push(uniqueEvents[i]);
    }
  }

  const accepted = acceptedEvents.length;
  const deduplicated = batch.events.length - accepted;

  if (accepted > 0) {
    let watchPaired = null;
    let watchAppInstalled = null;
    let connectedPlatformsJson = null;
    let installedPluginCount = null;

    for (const ev of acceptedEvents) {
      if (ev.name !== "app_launch") continue;
      if (typeof ev.properties.watch_paired === "boolean") {
        watchPaired = ev.properties.watch_paired ? 1 : 0;
      }
      if (typeof ev.properties.watch_app_installed === "boolean") {
        watchAppInstalled = ev.properties.watch_app_installed ? 1 : 0;
      }
      if (Array.isArray(ev.properties.connected_platforms)) {
        connectedPlatformsJson = JSON.stringify(ev.properties.connected_platforms);
      }
      if (typeof ev.properties.installed_plugin_count === "number") {
        installedPluginCount = ev.properties.installed_plugin_count;
      }
    }

    const sessionRow = await queryFirstRow(
      db,
      `SELECT COUNT(DISTINCT session_id) AS cnt FROM telemetry_events WHERE received_day = ? AND install_id = ?`,
      [receivedDay, batch.installId],
    );
    const sessionsCount = Number(sessionRow?.cnt || 0);

    const upsertInstallStmt = db.prepare(
      `INSERT INTO telemetry_installs (
        install_id, platform, first_seen_at, last_seen_at, first_seen_day,
        last_app_version, last_app_build, last_distribution_channel,
        last_os_version, last_device_model, last_locale, last_timezone,
        last_ip, last_country, last_region, last_city, last_asn, last_as_org,
        watch_paired, watch_app_installed, connected_platforms_json, installed_plugin_count,
        event_count
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(install_id) DO UPDATE SET
        platform = excluded.platform,
        last_seen_at = excluded.last_seen_at,
        last_app_version = excluded.last_app_version,
        last_app_build = excluded.last_app_build,
        last_distribution_channel = excluded.last_distribution_channel,
        last_os_version = excluded.last_os_version,
        last_device_model = excluded.last_device_model,
        last_locale = excluded.last_locale,
        last_timezone = excluded.last_timezone,
        last_ip = excluded.last_ip,
        last_country = excluded.last_country,
        last_region = excluded.last_region,
        last_city = excluded.last_city,
        last_asn = excluded.last_asn,
        last_as_org = excluded.last_as_org,
        watch_paired = COALESCE(excluded.watch_paired, telemetry_installs.watch_paired),
        watch_app_installed = COALESCE(excluded.watch_app_installed, telemetry_installs.watch_app_installed),
        connected_platforms_json = COALESCE(excluded.connected_platforms_json, telemetry_installs.connected_platforms_json),
        installed_plugin_count = COALESCE(excluded.installed_plugin_count, telemetry_installs.installed_plugin_count),
        event_count = telemetry_installs.event_count + excluded.event_count`,
    ).bind(
      batch.installId,
      envInfo.platform,
      receivedAt,
      receivedAt,
      receivedDay,
      envInfo.appVersion,
      envInfo.appBuild,
      envInfo.distributionChannel,
      envInfo.osVersion,
      envInfo.deviceModel,
      envInfo.locale,
      envInfo.timezone,
      clientIP,
      cfMeta.country,
      cfMeta.region,
      cfMeta.city,
      cfMeta.asn,
      cfMeta.asOrg,
      watchPaired,
      watchAppInstalled,
      connectedPlatformsJson,
      installedPluginCount,
      accepted,
    );

    const upsertDailyStmt = db.prepare(
      `INSERT INTO telemetry_daily_active (
        day, install_id, platform, app_version, distribution_channel, country, ip,
        sessions_count, events_count, first_seen_at, last_seen_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(day, install_id) DO UPDATE SET
        platform = excluded.platform,
        app_version = excluded.app_version,
        distribution_channel = excluded.distribution_channel,
        country = excluded.country,
        ip = excluded.ip,
        sessions_count = excluded.sessions_count,
        events_count = telemetry_daily_active.events_count + excluded.events_count,
        last_seen_at = excluded.last_seen_at`,
    ).bind(
      receivedDay,
      batch.installId,
      envInfo.platform,
      envInfo.appVersion,
      envInfo.distributionChannel,
      cfMeta.country,
      clientIP,
      sessionsCount,
      accepted,
      receivedAt,
      receivedAt,
    );

    await db.batch([upsertInstallStmt, upsertDailyStmt]);
  }

  logEvent({
    event: "telemetry_ingested",
    status: 202,
    platform: envInfo.platform,
    channel: envInfo.distributionChannel,
    accepted,
    deduplicated,
    elapsedMs: Date.now() - startedAt,
  });

  return jsonResponse({ ok: true, accepted, deduplicated }, 202);
}

async function reserveAdminLoginAttemptDO(rateLimiter, ipHash, nowSeconds) {
  // FeedbackRateLimiter /reserve enforces 5 attempts per hourly bucket per ipHash.
  // Two isolated shards scoped to the 15-minute window give an atomic cap of 10 attempts.
  const windowBucket = Math.floor(nowSeconds / LOGIN_FAIL_WINDOW_SECONDS);
  const id = rateLimiter.idFromName(`tl-login:${ipHash}`);
  const stub = rateLimiter.get(id);
  const attemptNonce = `${nowSeconds}-${crypto.randomUUID()}`;
  const dedupHash = await sha256Hex(`tl-login:${ipHash}:${attemptNonce}`, 32);
  let lastRetryAfter = LOGIN_FAIL_WINDOW_SECONDS;
  for (let shard = 0; shard < 2; shard += 1) {
    const res = await stub.fetch("https://rate-limiter/reserve", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        ipHash: `tl-login:${ipHash}:w${windowBucket}:s${shard}`,
        cidHash: null,
        dedupHash,
        sigHash: null,
        nowSeconds,
      }),
    });
    const data = await res.json().catch(() => ({}));
    if (res.ok && data?.ok && data.reserved) {
      return {
        ok: true,
        rollback: async () => {
          await stub.fetch("https://rate-limiter/rollback", {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify(data.reserved),
          });
        },
      };
    }
    if (data?.retryAfter) {
      lastRetryAfter = Math.min(LOGIN_FAIL_WINDOW_SECONDS, Math.max(1, Number(data.retryAfter) || LOGIN_FAIL_WINDOW_SECONDS));
    }
  }
  return { ok: false, retryAfter: lastRetryAfter };
}

async function handleAdminLogin(request, env, url) {
  if (request.method !== "POST") {
    return jsonResponse({ ok: false, error: "不支持的请求方法" }, 405, { allow: "POST" });
  }
  const loginPassword = getTelemetryDashboardPassword(env);
  if (!loginPassword) {
    return jsonResponse({ ok: false, error: "遥测看板尚未配置登录密码" }, 503);
  }
  const bodyResult = await readBodyWithLimit(request, MAX_LOGIN_BODY_BYTES);
  if (!bodyResult.ok) {
    return jsonResponse({ ok: false, error: "请求体过大" }, 413);
  }
  let parsed;
  try {
    parsed = JSON.parse(textDecoder.decode(bodyResult.bytes));
  } catch {
    return jsonResponse({ ok: false, error: "请求体不是有效的 JSON" }, 400);
  }

  const nowSeconds = Math.floor(Date.now() / 1000);
  const clientIP = extractClientIP(request.headers) || "unknown";
  const ipHash = await sha256Hex(clientIP, 32);
  let doReservation = null;
  const kv = env?.RATE_LIMIT_KV;
  let failKey = null;
  let failCount = 0;

  if (env?.RATE_LIMITER) {
    try {
      const reserved = await reserveAdminLoginAttemptDO(env.RATE_LIMITER, ipHash, nowSeconds);
      if (!reserved.ok) {
        logEvent({ event: "telemetry_admin_login_throttled", status: 429, backend: "do" });
        return jsonResponse(
          { ok: false, error: "登录尝试过于频繁，请稍后再试" },
          429,
          { "retry-after": String(reserved.retryAfter) },
        );
      }
      doReservation = reserved;
    } catch {
      logEvent({ event: "telemetry_admin_login_limiter_error", status: 503, backend: "do" });
      return jsonResponse({ ok: false, error: "登录限流服务暂不可用" }, 503);
    }
  } else if (kv && typeof kv.get === "function") {
    failKey = `goco:tl:login-fail:${ipHash}`;
    try {
      const rawCount = await kv.get(failKey);
      const parsedCount = Number.parseInt(String(rawCount || "0"), 10);
      if (Number.isFinite(parsedCount) && parsedCount > 0) {
        failCount = parsedCount;
      }
    } catch {
      // Best effort KV read; do not lock out valid logins on transient KV error.
    }
    if (failCount >= LOGIN_FAIL_MAX_ATTEMPTS) {
      logEvent({ event: "telemetry_admin_login_throttled", status: 429, backend: "kv" });
      return jsonResponse(
        { ok: false, error: "登录尝试过于频繁，请稍后再试" },
        429,
        { "retry-after": String(LOGIN_FAIL_WINDOW_SECONDS) },
      );
    }
  }

  const supplied = typeof parsed?.password === "string"
    ? parsed.password.trim()
    : (typeof parsed?.token === "string" ? parsed.token.trim() : "");
  if (!supplied || !(await constantTimeEqual(supplied, loginPassword))) {
    if (!doReservation && failKey && typeof kv.put === "function") {
      try {
        await kv.put(failKey, String(failCount + 1), {
          expirationTtl: LOGIN_FAIL_WINDOW_SECONDS,
        });
      } catch {
        // Best effort KV write.
      }
    }
    logEvent({ event: "telemetry_admin_login_failed", status: 401 });
    return jsonResponse({ ok: false, error: "管理密码错误" }, 401);
  }

  if (doReservation) {
    try {
      await doReservation.rollback();
    } catch {
      // Best effort rollback.
    }
  } else if (failKey && failCount > 0 && typeof kv.delete === "function") {
    try {
      await kv.delete(failKey);
    } catch {
      // Best effort KV cleanup.
    }
  }

  const { token, exp } = await createSessionToken(loginPassword, nowSeconds);
  const cookie = buildSessionCookie(token, SESSION_MAX_AGE_SECONDS, url.protocol === "https:");
  logEvent({ event: "telemetry_admin_login_ok", status: 200 });
  return jsonResponse(
    { ok: true, authenticated: true, expires_at: new Date(exp * 1000).toISOString() },
    200,
    { "set-cookie": cookie },
  );
}

function handleAdminLogout(request, url) {
  if (request.method !== "POST") {
    return jsonResponse({ ok: false, error: "不支持的请求方法" }, 405, { allow: "POST" });
  }
  const cookie = buildSessionCookie("", 0, url.protocol === "https:");
  return jsonResponse({ ok: true }, 200, { "set-cookie": cookie });
}

async function guardAdminGet(request, env) {
  if (request.method !== "GET") {
    return { response: jsonResponse({ ok: false, error: "不支持的请求方法" }, 405, { allow: "GET" }) };
  }
  const nowMs = Date.now();
  const auth = await authenticateAdmin(request, env, Math.floor(nowMs / 1000));
  if (!auth.ok) {
    return { response: jsonResponse({ ok: false, error: auth.error }, auth.status) };
  }
  if (!env?.TELEMETRY_DB) {
    return { response: jsonResponse({ ok: false, error: "遥测数据库尚未配置" }, 503) };
  }
  return { db: env.TELEMETRY_DB, nowMs };
}

async function handleAdminOverview(request, env, url) {
  const guard = await guardAdminGet(request, env);
  if (guard.response) return guard.response;
  const filters = parseFilterParams(url, guard.nowMs);
  return jsonResponse(await computeOverview(guard.db, filters));
}

async function handleAdminFeatures(request, env, url) {
  const guard = await guardAdminGet(request, env);
  if (guard.response) return guard.response;
  const filters = parseFilterParams(url, guard.nowMs);
  return jsonResponse(await computeFeatures(guard.db, filters));
}

async function handleAdminReleases(request, env, url) {
  const guard = await guardAdminGet(request, env);
  if (guard.response) return guard.response;
  const filters = parseFilterParams(url, guard.nowMs);
  return jsonResponse(await computeReleases(guard.db, filters));
}

async function handleAdminGeo(request, env, url) {
  const guard = await guardAdminGet(request, env);
  if (guard.response) return guard.response;
  const filters = parseFilterParams(url, guard.nowMs);
  const mode = (url.searchParams.get("mode") || "installs").trim();
  const province = (url.searchParams.get("province") || "").trim();
  return jsonResponse(await computeGeo(guard.db, filters, { mode, province }));
}

async function handleAdminEvents(request, env, url) {
  const guard = await guardAdminGet(request, env);
  if (guard.response) return guard.response;
  const filters = parseFilterParams(url, guard.nowMs);
  const limit = parseIntParam(url.searchParams.get("limit"), 50, 1, 200);
  const offset = parseIntParam(url.searchParams.get("offset"), 0, 0, 1000000);
  const eventName = (url.searchParams.get("event_name") || "").trim();
  const ip = (url.searchParams.get("ip") || "").trim();
  const installId = (url.searchParams.get("install_id") || "").trim().toLowerCase();
  return jsonResponse(
    await computeEvents(guard.db, filters, { eventName, ip, installId, limit, offset }),
  );
}

async function handleAdminIps(request, env, url) {
  const guard = await guardAdminGet(request, env);
  if (guard.response) return guard.response;
  const filters = parseFilterParams(url, guard.nowMs);
  const limit = parseIntParam(url.searchParams.get("limit"), 100, 1, 200);
  const offset = parseIntParam(url.searchParams.get("offset"), 0, 0, 1000000);
  return jsonResponse(await computeIps(guard.db, filters, { limit, offset }));
}

async function handleAdminInstalls(request, env, url) {
  const guard = await guardAdminGet(request, env);
  if (guard.response) return guard.response;
  const filters = parseFilterParams(url, guard.nowMs);
  const limit = parseIntParam(url.searchParams.get("limit"), 50, 1, 200);
  const offset = parseIntParam(url.searchParams.get("offset"), 0, 0, 1000000);
  const q = url.searchParams.get("q") || "";
  const sort = (url.searchParams.get("sort") || "last_seen_at").trim();
  return jsonResponse(
    await computeInstallsList(guard.db, filters, { q, sort, limit, offset }),
  );
}

async function handleAdminInstallDetail(request, env, url) {
  const guard = await guardAdminGet(request, env);
  if (guard.response) return guard.response;
  const installId = (url.searchParams.get("install_id") || "").trim().toLowerCase();
  if (!installId) {
    return jsonResponse({ ok: false, error: "缺少 install_id 参数" }, 400);
  }
  const limit = parseIntParam(url.searchParams.get("limit"), 100, 1, 200);
  const detail = await computeInstallDetail(guard.db, { installId, limit });
  if (!detail) {
    return jsonResponse({ ok: false, error: "未找到该安装记录" }, 404);
  }
  return jsonResponse(detail);
}

async function handleDashboardPage(request, env) {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return jsonResponse({ ok: false, error: "不支持的请求方法" }, 405, { allow: "GET, HEAD" });
  }
  const nowSeconds = Math.floor(Date.now() / 1000);
  const auth = await authenticateAdmin(request, env, nowSeconds);
  return renderTelemetryDashboardResponse({
    authenticated: auth.ok,
    isHead: request.method === "HEAD",
  });
}

export async function handleTelemetryRequest(request, env = {}) {
  const startedAt = Date.now();
  const url = new URL(request.url);

  switch (url.pathname) {
    case "/v1/telemetry/events":
      return handleTelemetryIngest(request, env, startedAt);
    case "/v1/admin/telemetry/login":
      return handleAdminLogin(request, env, url);
    case "/v1/admin/telemetry/logout":
      return handleAdminLogout(request, url);
    case "/v1/admin/telemetry/overview":
      return handleAdminOverview(request, env, url);
    case "/v1/admin/telemetry/features":
      return handleAdminFeatures(request, env, url);
    case "/v1/admin/telemetry/releases":
      return handleAdminReleases(request, env, url);
    case "/v1/admin/telemetry/geo":
      return handleAdminGeo(request, env, url);
    case "/v1/admin/telemetry/events":
      return handleAdminEvents(request, env, url);
    case "/v1/admin/telemetry/ips":
      return handleAdminIps(request, env, url);
    case "/v1/admin/telemetry/installs":
      return handleAdminInstalls(request, env, url);
    case "/v1/admin/telemetry/install":
      return handleAdminInstallDetail(request, env, url);
    case "/admin/telemetry":
      return handleDashboardPage(request, env);
    default:
      return null;
  }
}
