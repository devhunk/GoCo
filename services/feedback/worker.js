import { handleFeedbackTicketRequest } from "./ticket-feedback.js";
import { handlePushRequest } from "./push-notifications.js";
import { deleteLogAttachment, handleLogAttachmentRequest, storeLogAttachment } from "./log-attachment.js";
import { handleAppUpdateRequest } from "./app-updates.js";
import { handleSponsorRequest } from "./sponsor.js";
import {
  TELEMETRY_RATE_LIMIT_INSTALL_HOURLY,
  TELEMETRY_RATE_LIMIT_IP_DAILY,
  TELEMETRY_RATE_LIMIT_IP_HOURLY,
  handleTelemetryRequest,
} from "./telemetry.js";

const MAX_BODY_BYTES = 128 * 1024;
const MAX_MESSAGE_LENGTH = 2000;
const MAX_CONTACT_LENGTH = 120;
const MAX_DIAG_FIELD_LENGTH = 128;
const MAX_LOG_EXCERPT_LENGTH = 60000;
const MAX_ISSUE_BODY_LENGTH = 60000;
const MAX_TITLE_SUMMARY_LENGTH = 60;
const SIGNATURE_TOLERANCE_SECONDS = 600;
const SIGNATURE_REPLAY_TTL_SECONDS = SIGNATURE_TOLERANCE_SECONDS * 2;

const RATE_LIMIT_IP_HOURLY = 5;
const RATE_LIMIT_IP_DAILY = 15;
const RATE_LIMIT_CLIENT_HOURLY = 5;
const HOUR_SECONDS = 3600;
const DAY_SECONDS = 86400;
const DEDUP_TTL_SECONDS = 300;

const DEFAULT_GITHUB_REPO = "devhunk/GoCo";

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
      ...extraHeaders,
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

function sanitizeControlChars(str) {
  return String(str).replace(/[\u0000-\u001F\u007F]/g, "");
}

function sanitizeDiagField(value, fallback = "", maxChars = MAX_DIAG_FIELD_LENGTH) {
  if (typeof value !== "string") return fallback;
  const cleaned = sanitizeControlChars(value).trim();
  if (!cleaned) return fallback;
  return truncateChars(cleaned, maxChars);
}

function neutralizeIssueDirectives(text) {
  return text
    .replace(/!\[/g, "&#33;[")
    .replace(/\]\(/g, "]\u200b(")
    .replace(
      /(^|[^A-Za-z0-9._%+-])@([A-Za-z0-9](?:[A-Za-z0-9-]{0,38}))/g,
      "$1@\u200b$2",
    )
    .replace(
      /\b(close[sd]?|fix(?:e[sd])?|resolve[sd]?)(\s+)((?:[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)?#\d+|GH-\d+)/gi,
      "$1\u200b$2$3",
    )
    .replace(/^(\s*)\/([a-z]+)/gim, "$1\u200b/$2");
}

export function escapeTableCell(value) {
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

function sanitizeIssueProse(value) {
  const normalized = String(value)
    .replace(/\r\n?/g, "\n")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/```+/g, "'''")
    .replace(/~~~+/g, "'''")
    .replace(/^(\s*)(#{1,6}\s)/gm, "$1\\$2");
  return neutralizeIssueDirectives(normalized);
}

function sanitizeLogFence(logText) {
  return String(logText)
    .replace(/```+/g, "'''")
    .replace(/~~~+/g, "'''");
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

  const sigHash = await sha256Hex(`${timestampHeader}.${signatureHeader}`, 64);
  return { ok: true, sigHash };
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
    clientID = sanitizeDiagField(raw.clientID, "", MAX_DIAG_FIELD_LENGTH);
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

  const submittedAt = sanitizeDiagField(raw.submittedAt, "", MAX_DIAG_FIELD_LENGTH);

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
        deviceModel: sanitizeDiagField(raw.diagnostics.deviceModel, "unknown", MAX_DIAG_FIELD_LENGTH),
        osVersion: sanitizeDiagField(raw.diagnostics.osVersion, "unknown", MAX_DIAG_FIELD_LENGTH),
        appVersion: sanitizeDiagField(raw.diagnostics.appVersion, "unknown", MAX_DIAG_FIELD_LENGTH),
        appBuild: sanitizeDiagField(raw.diagnostics.appBuild, "unknown", MAX_DIAG_FIELD_LENGTH),
        gitCommit: sanitizeDiagField(raw.diagnostics.gitCommit, null, MAX_DIAG_FIELD_LENGTH),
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

function makeLimiterKeys(context) {
  const { ipHash, cidHash, dedupHash, sigHash, nowSeconds } = context;
  const hourBucket = Math.floor(nowSeconds / HOUR_SECONDS);
  const dayBucket = Math.floor(nowSeconds / DAY_SECONDS);
  return {
    ipHourKey: `rl:ip:h:${ipHash}:${hourBucket}`,
    ipDayKey: `rl:ip:d:${ipHash}:${dayBucket}`,
    cidHourKey: cidHash ? `rl:cid:h:${cidHash}:${hourBucket}` : null,
    dedupKey: `dedup:${dedupHash}`,
    replayKey: sigHash ? `replay:${sigHash}` : null,
    ipHourExpiry: (hourBucket + 1) * HOUR_SECONDS,
    ipDayExpiry: (dayBucket + 1) * DAY_SECONDS,
    dedupExpiry: nowSeconds + DEDUP_TTL_SECONDS,
    replayExpiry: nowSeconds + SIGNATURE_REPLAY_TTL_SECONDS,
  };
}

export class FeedbackRateLimiter {
  constructor(ctx, env) {
    this.ctx = ctx;
    this.env = env;
    this.schemaReady = false;
  }

  _hasSql() {
    return typeof this.ctx?.storage?.sql?.exec === "function";
  }

  _ensureSchema() {
    if (this.schemaReady || !this._hasSql()) return;
    const sql = this.ctx.storage.sql;
    sql.exec(
      "CREATE TABLE IF NOT EXISTS replay (sig_hash TEXT PRIMARY KEY, expires_at INTEGER NOT NULL)",
    );
    sql.exec(
      "CREATE TABLE IF NOT EXISTS dedup (dedup_hash TEXT PRIMARY KEY, expires_at INTEGER NOT NULL)",
    );
    sql.exec(
      "CREATE TABLE IF NOT EXISTS counters (key TEXT PRIMARY KEY, count INTEGER NOT NULL, expires_at INTEGER NOT NULL)",
    );
    this.schemaReady = true;
  }

  _withConcurrencyLock(fn) {
    if (typeof this.ctx?.storage?.blockConcurrencyWhile === "function") {
      return this.ctx.storage.blockConcurrencyWhile(fn);
    }
    return fn();
  }

  _sqlReadSingle(query, ...params) {
    const cursor = this.ctx.storage.sql.exec(query, ...params);
    if (typeof cursor?.toArray === "function") {
      const rows = cursor.toArray();
      return rows.length > 0 ? rows[0] : null;
    }
    for (const row of cursor) {
      return row;
    }
    return null;
  }

  _reserveWithSql(input) {
    this._ensureSchema();
    const sql = this.ctx.storage.sql;
    const nowSeconds = input.nowSeconds;
    const keys = makeLimiterKeys(input);

    sql.exec("DELETE FROM replay WHERE expires_at <= ?", nowSeconds);
    sql.exec("DELETE FROM dedup WHERE expires_at <= ?", nowSeconds);
    sql.exec("DELETE FROM counters WHERE expires_at <= ?", nowSeconds);

    if (input.sigHash) {
      const replayRow = this._sqlReadSingle(
        "SELECT expires_at FROM replay WHERE sig_hash = ?",
        input.sigHash,
      );
      if (replayRow && Number(replayRow.expires_at) > nowSeconds) {
        return {
          status: 409,
          body: {
            ok: false,
            reason: "replay",
            error: "请求签名已被使用，请勿重放请求",
          },
        };
      }
      sql.exec(
        "INSERT OR REPLACE INTO replay (sig_hash, expires_at) VALUES (?, ?)",
        input.sigHash,
        keys.replayExpiry,
      );
    }

    const dedupRow = this._sqlReadSingle(
      "SELECT expires_at FROM dedup WHERE dedup_hash = ?",
      input.dedupHash,
    );
    if (dedupRow && Number(dedupRow.expires_at) > nowSeconds) {
      const expiry = Number(dedupRow.expires_at);
      return {
        status: 429,
        body: {
          ok: false,
          reason: "dedup",
          retryAfter: Math.max(1, expiry - nowSeconds),
          error: "5 分钟内已提交过相同反馈，请勿重复提交",
        },
      };
    }

    const ipHourRow = this._sqlReadSingle(
      "SELECT count FROM counters WHERE key = ?",
      keys.ipHourKey,
    );
    const ipDayRow = this._sqlReadSingle(
      "SELECT count FROM counters WHERE key = ?",
      keys.ipDayKey,
    );
    const cidHourRow = keys.cidHourKey
      ? this._sqlReadSingle("SELECT count FROM counters WHERE key = ?", keys.cidHourKey)
      : null;

    const ipHourCount = parseCounter(ipHourRow?.count);
    const ipDayCount = parseCounter(ipDayRow?.count);
    const cidHourCount = parseCounter(cidHourRow?.count);

    if (ipHourCount >= RATE_LIMIT_IP_HOURLY) {
      return {
        status: 429,
        body: {
          ok: false,
          reason: "rate_limit",
          retryAfter: Math.max(1, HOUR_SECONDS - (nowSeconds % HOUR_SECONDS)),
          error: "提交过于频繁，请稍后再试",
        },
      };
    }

    if (ipDayCount >= RATE_LIMIT_IP_DAILY) {
      return {
        status: 429,
        body: {
          ok: false,
          reason: "rate_limit",
          retryAfter: Math.max(1, DAY_SECONDS - (nowSeconds % DAY_SECONDS)),
          error: "今日反馈次数已达上限，请明天再试",
        },
      };
    }

    if (keys.cidHourKey && cidHourCount >= RATE_LIMIT_CLIENT_HOURLY) {
      return {
        status: 429,
        body: {
          ok: false,
          reason: "rate_limit",
          retryAfter: Math.max(1, HOUR_SECONDS - (nowSeconds % HOUR_SECONDS)),
          error: "提交过于频繁，请稍后再试",
        },
      };
    }

    sql.exec(
      "INSERT OR REPLACE INTO dedup (dedup_hash, expires_at) VALUES (?, ?)",
      input.dedupHash,
      keys.dedupExpiry,
    );
    sql.exec(
      "INSERT OR REPLACE INTO counters (key, count, expires_at) VALUES (?, ?, ?)",
      keys.ipHourKey,
      ipHourCount + 1,
      keys.ipHourExpiry,
    );
    sql.exec(
      "INSERT OR REPLACE INTO counters (key, count, expires_at) VALUES (?, ?, ?)",
      keys.ipDayKey,
      ipDayCount + 1,
      keys.ipDayExpiry,
    );
    if (keys.cidHourKey) {
      sql.exec(
        "INSERT OR REPLACE INTO counters (key, count, expires_at) VALUES (?, ?, ?)",
        keys.cidHourKey,
        cidHourCount + 1,
        keys.ipHourExpiry,
      );
    }

    return {
      status: 200,
      body: {
        ok: true,
        reserved: {
          ipHourKey: keys.ipHourKey,
          ipDayKey: keys.ipDayKey,
          cidHourKey: keys.cidHourKey,
          dedupHash: input.dedupHash,
          dedupKey: keys.dedupKey,
        },
      },
    };
  }

  _rollbackWithSql(reserved) {
    this._ensureSchema();
    const sql = this.ctx.storage.sql;
    if (reserved.dedupHash) {
      sql.exec("DELETE FROM dedup WHERE dedup_hash = ?", reserved.dedupHash);
    }
    const counterKeys = [reserved.ipHourKey, reserved.ipDayKey, reserved.cidHourKey].filter(Boolean);
    for (const key of counterKeys) {
      const row = this._sqlReadSingle("SELECT count, expires_at FROM counters WHERE key = ?", key);
      if (!row) continue;
      const next = parseCounter(row.count) - 1;
      if (next <= 0) {
        sql.exec("DELETE FROM counters WHERE key = ?", key);
      } else {
        sql.exec("UPDATE counters SET count = ? WHERE key = ?", next, key);
      }
    }
    return { status: 200, body: { ok: true } };
  }

  async _getActiveEntry(storage, key, nowSeconds) {
    const entry = await storage.get(key);
    if (!entry || typeof entry !== "object") return null;
    if (Number(entry.expiresAt) <= nowSeconds) {
      if (typeof storage.delete === "function") {
        await storage.delete(key);
      }
      return null;
    }
    return entry;
  }

  async _reserveWithStorage(input) {
    const storage = this.ctx.storage;
    const nowSeconds = input.nowSeconds;
    const keys = makeLimiterKeys(input);

    if (keys.replayKey) {
      const replayEntry = await this._getActiveEntry(storage, keys.replayKey, nowSeconds);
      if (replayEntry) {
        return {
          status: 409,
          body: {
            ok: false,
            reason: "replay",
            error: "请求签名已被使用，请勿重放请求",
          },
        };
      }
      await storage.put(keys.replayKey, { expiresAt: keys.replayExpiry });
    }

    const dedupEntry = await this._getActiveEntry(storage, keys.dedupKey, nowSeconds);
    if (dedupEntry) {
      return {
        status: 429,
        body: {
          ok: false,
          reason: "dedup",
          retryAfter: Math.max(1, Number(dedupEntry.expiresAt) - nowSeconds),
          error: "5 分钟内已提交过相同反馈，请勿重复提交",
        },
      };
    }

    const ipHourEntry = await this._getActiveEntry(storage, keys.ipHourKey, nowSeconds);
    const ipDayEntry = await this._getActiveEntry(storage, keys.ipDayKey, nowSeconds);
    const cidHourEntry = keys.cidHourKey
      ? await this._getActiveEntry(storage, keys.cidHourKey, nowSeconds)
      : null;

    const ipHourCount = parseCounter(ipHourEntry?.count);
    const ipDayCount = parseCounter(ipDayEntry?.count);
    const cidHourCount = parseCounter(cidHourEntry?.count);

    if (ipHourCount >= RATE_LIMIT_IP_HOURLY) {
      return {
        status: 429,
        body: {
          ok: false,
          reason: "rate_limit",
          retryAfter: Math.max(1, HOUR_SECONDS - (nowSeconds % HOUR_SECONDS)),
          error: "提交过于频繁，请稍后再试",
        },
      };
    }

    if (ipDayCount >= RATE_LIMIT_IP_DAILY) {
      return {
        status: 429,
        body: {
          ok: false,
          reason: "rate_limit",
          retryAfter: Math.max(1, DAY_SECONDS - (nowSeconds % DAY_SECONDS)),
          error: "今日反馈次数已达上限，请明天再试",
        },
      };
    }

    if (keys.cidHourKey && cidHourCount >= RATE_LIMIT_CLIENT_HOURLY) {
      return {
        status: 429,
        body: {
          ok: false,
          reason: "rate_limit",
          retryAfter: Math.max(1, HOUR_SECONDS - (nowSeconds % HOUR_SECONDS)),
          error: "提交过于频繁，请稍后再试",
        },
      };
    }

    const writes = [
      storage.put(keys.dedupKey, { expiresAt: keys.dedupExpiry }),
      storage.put(keys.ipHourKey, { count: ipHourCount + 1, expiresAt: keys.ipHourExpiry }),
      storage.put(keys.ipDayKey, { count: ipDayCount + 1, expiresAt: keys.ipDayExpiry }),
    ];
    if (keys.cidHourKey) {
      writes.push(
        storage.put(keys.cidHourKey, { count: cidHourCount + 1, expiresAt: keys.ipHourExpiry }),
      );
    }
    await Promise.all(writes);

    return {
      status: 200,
      body: {
        ok: true,
        reserved: {
          ipHourKey: keys.ipHourKey,
          ipDayKey: keys.ipDayKey,
          cidHourKey: keys.cidHourKey,
          dedupHash: input.dedupHash,
          dedupKey: keys.dedupKey,
        },
      },
    };
  }

  async _rollbackWithStorage(reserved) {
    const storage = this.ctx.storage;
    if (reserved.dedupKey && typeof storage.delete === "function") {
      await storage.delete(reserved.dedupKey);
    }
    const counterKeys = [reserved.ipHourKey, reserved.ipDayKey, reserved.cidHourKey].filter(Boolean);
    for (const key of counterKeys) {
      const entry = await storage.get(key);
      if (!entry || typeof entry !== "object") continue;
      const next = parseCounter(entry.count) - 1;
      if (next <= 0) {
        if (typeof storage.delete === "function") {
          await storage.delete(key);
        } else {
          await storage.put(key, { count: 0, expiresAt: entry.expiresAt });
        }
      } else {
        await storage.put(key, { count: next, expiresAt: entry.expiresAt });
      }
    }
    return { status: 200, body: { ok: true } };
  }

  _telemetryCheckWithSql(input) {
    this._ensureSchema();
    const sql = this.ctx.storage.sql;
    const nowSeconds = input.nowSeconds;
    const hourBucket = Math.floor(nowSeconds / HOUR_SECONDS);
    const dayBucket = Math.floor(nowSeconds / DAY_SECONDS);
    const installHourKey = `tl:ins:h:${input.installHash}:${hourBucket}`;
    const ipHourKey = `tl:ip:h:${input.ipHash}:${hourBucket}`;
    const ipDayKey = `tl:ip:d:${input.ipHash}:${dayBucket}`;
    const hourExpiry = (hourBucket + 1) * HOUR_SECONDS;
    const dayExpiry = (dayBucket + 1) * DAY_SECONDS;

    sql.exec("DELETE FROM counters WHERE expires_at <= ?", nowSeconds);

    const installHourCount = parseCounter(
      this._sqlReadSingle("SELECT count FROM counters WHERE key = ?", installHourKey)?.count,
    );
    const ipHourCount = parseCounter(
      this._sqlReadSingle("SELECT count FROM counters WHERE key = ?", ipHourKey)?.count,
    );
    const ipDayCount = parseCounter(
      this._sqlReadSingle("SELECT count FROM counters WHERE key = ?", ipDayKey)?.count,
    );

    if (installHourCount >= TELEMETRY_RATE_LIMIT_INSTALL_HOURLY) {
      return {
        status: 429,
        body: {
          ok: false,
          reason: "rate_limit",
          retryAfter: Math.max(1, hourExpiry - nowSeconds),
          error: "安装上报频率已达每小时上限",
        },
      };
    }

    if (ipHourCount >= TELEMETRY_RATE_LIMIT_IP_HOURLY) {
      return {
        status: 429,
        body: {
          ok: false,
          reason: "rate_limit",
          retryAfter: Math.max(1, hourExpiry - nowSeconds),
          error: "IP 上报频率已达每小时上限",
        },
      };
    }

    if (ipDayCount >= TELEMETRY_RATE_LIMIT_IP_DAILY) {
      return {
        status: 429,
        body: {
          ok: false,
          reason: "rate_limit",
          retryAfter: Math.max(1, dayExpiry - nowSeconds),
          error: "IP 上报频率已达每日上限",
        },
      };
    }

    sql.exec(
      "INSERT OR REPLACE INTO counters (key, count, expires_at) VALUES (?, ?, ?)",
      installHourKey,
      installHourCount + 1,
      hourExpiry,
    );
    sql.exec(
      "INSERT OR REPLACE INTO counters (key, count, expires_at) VALUES (?, ?, ?)",
      ipHourKey,
      ipHourCount + 1,
      hourExpiry,
    );
    sql.exec(
      "INSERT OR REPLACE INTO counters (key, count, expires_at) VALUES (?, ?, ?)",
      ipDayKey,
      ipDayCount + 1,
      dayExpiry,
    );

    return { status: 200, body: { ok: true } };
  }

  async _telemetryCheckWithStorage(input) {
    const storage = this.ctx.storage;
    const nowSeconds = input.nowSeconds;
    const hourBucket = Math.floor(nowSeconds / HOUR_SECONDS);
    const dayBucket = Math.floor(nowSeconds / DAY_SECONDS);
    const installHourKey = `tl:ins:h:${input.installHash}:${hourBucket}`;
    const ipHourKey = `tl:ip:h:${input.ipHash}:${hourBucket}`;
    const ipDayKey = `tl:ip:d:${input.ipHash}:${dayBucket}`;
    const hourExpiry = (hourBucket + 1) * HOUR_SECONDS;
    const dayExpiry = (dayBucket + 1) * DAY_SECONDS;

    const [installHourEntry, ipHourEntry, ipDayEntry] = await Promise.all([
      this._getActiveEntry(storage, installHourKey, nowSeconds),
      this._getActiveEntry(storage, ipHourKey, nowSeconds),
      this._getActiveEntry(storage, ipDayKey, nowSeconds),
    ]);

    const installHourCount = parseCounter(installHourEntry?.count);
    const ipHourCount = parseCounter(ipHourEntry?.count);
    const ipDayCount = parseCounter(ipDayEntry?.count);

    if (installHourCount >= TELEMETRY_RATE_LIMIT_INSTALL_HOURLY) {
      return {
        status: 429,
        body: {
          ok: false,
          reason: "rate_limit",
          retryAfter: Math.max(1, hourExpiry - nowSeconds),
          error: "安装上报频率已达每小时上限",
        },
      };
    }

    if (ipHourCount >= TELEMETRY_RATE_LIMIT_IP_HOURLY) {
      return {
        status: 429,
        body: {
          ok: false,
          reason: "rate_limit",
          retryAfter: Math.max(1, hourExpiry - nowSeconds),
          error: "IP 上报频率已达每小时上限",
        },
      };
    }

    if (ipDayCount >= TELEMETRY_RATE_LIMIT_IP_DAILY) {
      return {
        status: 429,
        body: {
          ok: false,
          reason: "rate_limit",
          retryAfter: Math.max(1, dayExpiry - nowSeconds),
          error: "IP 上报频率已达每日上限",
        },
      };
    }

    await Promise.all([
      storage.put(installHourKey, { count: installHourCount + 1, expiresAt: hourExpiry }),
      storage.put(ipHourKey, { count: ipHourCount + 1, expiresAt: hourExpiry }),
      storage.put(ipDayKey, { count: ipDayCount + 1, expiresAt: dayExpiry }),
    ]);

    return { status: 200, body: { ok: true } };
  }

  async fetch(request) {
    const url = new URL(request.url);
    if (request.method !== "POST") {
      return jsonResponse({ ok: false, error: "method not allowed" }, 405);
    }

    let payload;
    try {
      payload = await request.json();
    } catch {
      return jsonResponse({ ok: false, error: "invalid json" }, 400);
    }

    if (url.pathname === "/reserve") {
      if (!isPlainObject(payload) || typeof payload.ipHash !== "string" || typeof payload.dedupHash !== "string") {
        return jsonResponse({ ok: false, error: "invalid reserve payload" }, 400);
      }
      const input = {
        ipHash: payload.ipHash,
        cidHash: typeof payload.cidHash === "string" && payload.cidHash ? payload.cidHash : null,
        dedupHash: payload.dedupHash,
        sigHash: typeof payload.sigHash === "string" && payload.sigHash ? payload.sigHash : null,
        nowSeconds: Number.isFinite(payload.nowSeconds) ? Math.floor(payload.nowSeconds) : Math.floor(Date.now() / 1000),
      };
      const result = await this._withConcurrencyLock(() =>
        this._hasSql() ? this._reserveWithSql(input) : this._reserveWithStorage(input),
      );
      return jsonResponse(result.body, result.status);
    }

    if (url.pathname === "/rollback") {
      if (!isPlainObject(payload)) {
        return jsonResponse({ ok: false, error: "invalid rollback payload" }, 400);
      }
      const result = await this._withConcurrencyLock(() =>
        this._hasSql() ? this._rollbackWithSql(payload) : this._rollbackWithStorage(payload),
      );
      return jsonResponse(result.body, result.status);
    }

    if (url.pathname === "/telemetry-check") {
      if (
        !isPlainObject(payload)
        || typeof payload.ipHash !== "string"
        || !payload.ipHash
        || typeof payload.installHash !== "string"
        || !payload.installHash
      ) {
        return jsonResponse({ ok: false, error: "invalid telemetry-check payload" }, 400);
      }
      const input = {
        ipHash: payload.ipHash,
        installHash: payload.installHash,
        nowSeconds: Number.isFinite(payload.nowSeconds) ? Math.floor(payload.nowSeconds) : Math.floor(Date.now() / 1000),
      };
      const result = await this._withConcurrencyLock(() =>
        this._hasSql() ? this._telemetryCheckWithSql(input) : this._telemetryCheckWithStorage(input),
      );
      return jsonResponse(result.body, result.status);
    }

    return jsonResponse({ ok: false, error: "not found" }, 404);
  }
}

export async function checkRateLimit(kv, context) {
  if (!kv) return { ok: true };

  const { sigHash, nowSeconds } = context;
  const keys = makeLimiterKeys(context);

  const [replayVal, dedupVal, ipHourVal, ipDayVal, cidHourVal] = await Promise.all([
    keys.replayKey ? kv.get(keys.replayKey) : Promise.resolve(null),
    kv.get(keys.dedupKey),
    kv.get(keys.ipHourKey),
    kv.get(keys.ipDayKey),
    keys.cidHourKey ? kv.get(keys.cidHourKey) : Promise.resolve(null),
  ]);

  if (keys.replayKey && replayVal !== null) {
    const expiry = Number.parseInt(String(replayVal), 10);
    if (!Number.isFinite(expiry) || expiry > nowSeconds) {
      return {
        ok: false,
        status: 409,
        reason: "replay",
        error: "请求签名已被使用，请勿重放请求",
      };
    }
  }

  if (dedupVal !== null) {
    const expiry = Number.parseInt(String(dedupVal), 10);
    if (!Number.isFinite(expiry) || expiry > nowSeconds) {
      const retryAfter = Number.isFinite(expiry) && expiry > nowSeconds
        ? expiry - nowSeconds
        : DEDUP_TTL_SECONDS;
      return {
        ok: false,
        status: 429,
        reason: "dedup",
        retryAfter,
        replayKey: keys.replayKey,
        replayExpiry: sigHash ? keys.replayExpiry : null,
        error: "5 分钟内已提交过相同反馈，请勿重复提交",
      };
    }
  }

  const ipHourCount = parseCounter(ipHourVal);
  const ipDayCount = parseCounter(ipDayVal);
  const cidHourCount = parseCounter(cidHourVal);

  if (ipHourCount >= RATE_LIMIT_IP_HOURLY) {
    return {
      ok: false,
      status: 429,
      reason: "rate_limit",
      retryAfter: Math.max(1, HOUR_SECONDS - (nowSeconds % HOUR_SECONDS)),
      replayKey: keys.replayKey,
      replayExpiry: sigHash ? keys.replayExpiry : null,
      error: "提交过于频繁，请稍后再试",
    };
  }

  if (ipDayCount >= RATE_LIMIT_IP_DAILY) {
    return {
      ok: false,
      status: 429,
      reason: "rate_limit",
      retryAfter: Math.max(1, DAY_SECONDS - (nowSeconds % DAY_SECONDS)),
      replayKey: keys.replayKey,
      replayExpiry: sigHash ? keys.replayExpiry : null,
      error: "今日反馈次数已达上限，请明天再试",
    };
  }

  if (keys.cidHourKey && cidHourCount >= RATE_LIMIT_CLIENT_HOURLY) {
    return {
      ok: false,
      status: 429,
      reason: "rate_limit",
      retryAfter: Math.max(1, HOUR_SECONDS - (nowSeconds % HOUR_SECONDS)),
      replayKey: keys.replayKey,
      replayExpiry: sigHash ? keys.replayExpiry : null,
      error: "提交过于频繁，请稍后再试",
    };
  }

  return {
    ok: true,
    record: {
      ipHourKey: keys.ipHourKey,
      ipHourNext: ipHourCount + 1,
      ipDayKey: keys.ipDayKey,
      ipDayNext: ipDayCount + 1,
      cidHourKey: keys.cidHourKey,
      cidHourNext: cidHourCount + 1,
      dedupKey: keys.dedupKey,
      dedupExpiry: keys.dedupExpiry,
      replayKey: keys.replayKey,
      replayExpiry: keys.replayExpiry,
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
  if (record.replayKey) {
    writes.push(
      kv.put(record.replayKey, String(record.replayExpiry), {
        expirationTtl: SIGNATURE_REPLAY_TTL_SECONDS,
      }),
    );
  }
  await Promise.all(writes);
}

export async function rollbackRateLimit(kv, record) {
  if (!kv || !record) return;
  // Intentionally keep replayKey consumed.
  const ops = [];
  if (record.dedupKey && typeof kv.delete === "function") {
    ops.push(kv.delete(record.dedupKey));
  }
  const counterEntries = [
    [record.ipHourKey, HOUR_SECONDS],
    [record.ipDayKey, DAY_SECONDS],
    record.cidHourKey ? [record.cidHourKey, HOUR_SECONDS] : null,
  ].filter(Boolean);
  for (const [key, ttl] of counterEntries) {
    ops.push(
      (async () => {
        const current = parseCounter(await kv.get(key));
        const next = current - 1;
        if (next <= 0) {
          if (typeof kv.delete === "function") {
            await kv.delete(key);
          } else {
            await kv.put(key, "0", { expirationTtl: ttl });
          }
        } else {
          await kv.put(key, String(next), { expirationTtl: ttl });
        }
      })(),
    );
  }
  await Promise.all(ops);
}

export function buildIssueTitle(feedback) {
  const firstLine = sanitizeControlChars(
    feedback.message
      .split(/\r?\n/)
      .map((line) => line.trim())
      .find((line) => line.length > 0) || "",
  );
  const normalized = firstLine.replace(/\s+/g, " ").trim();
  const summary = truncateChars(normalized, MAX_TITLE_SUMMARY_LENGTH);
  return `[${feedback.diagnostics.platformTag}][${feedback.categoryTitle}] ${summary}`;
}

export function buildIssueLabels(feedback) {
  return [feedback.diagnostics.platform, feedback.categoryLabel, "in-app-feedback"];
}

export function buildIssueBody(feedback, receivedAt, logAttachment = null) {
  const diag = feedback.diagnostics;
  const lines = [
    "## 反馈内容",
    "",
    sanitizeIssueProse(feedback.message),
  ];

  if (feedback.contact) {
    lines.push("", "## 联系方式", "", neutralizeIssueDirectives(escapeTableCell(feedback.contact)));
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

  if (logAttachment) {
    const attachmentLines = [
      "",
      "## 运行日志",
      "",
      `📎 [下载日志文件 \`${logAttachment.fileName}\`](${logAttachment.url})${feedback.runLogTruncated ? "（原日志过长已截取最近部分）" : ""}`,
      "",
      "点击链接即可下载 `.json` 日志文件。",
    ].join("\n");
    return truncateChars(`${baseBody}\n${attachmentLines}`, MAX_ISSUE_BODY_LENGTH);
  }

  const sanitizedLog = sanitizeLogFence(feedback.runLogExcerpt);
  const summaryNote = feedback.runLogTruncated ? "（已截断）" : "";
  const logHeader = `\n\n<details>\n<summary>运行日志${summaryNote}</summary>\n\n\`\`\`text\n`;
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
  async fetch(request, env = {}) {
    const startedAt = Date.now();
    const url = new URL(request.url);
    const repo = getRepo(env);

    if (url.pathname === "/" || url.pathname === "/health") {
      if (request.method !== "GET" && request.method !== "HEAD") {
        return jsonResponse(
          { ok: false, error: "不支持的请求方法" },
          405,
          { allow: "GET, HEAD" },
        );
      }
      const response = jsonResponse({ ok: true });
      return request.method === "HEAD" ? new Response(null, response) : response;
    }

    const updateResponse = await handleAppUpdateRequest(request, env);
    if (updateResponse) return updateResponse;

    const pushResponse = await handlePushRequest(request, env);
    if (pushResponse) return pushResponse;

    const logResponse = await handleLogAttachmentRequest(request, env);
    if (logResponse) return logResponse;

    const ticketResponse = await handleFeedbackTicketRequest(request, env);
    if (ticketResponse) return ticketResponse;

    const telemetryResponse = await handleTelemetryRequest(request, env);
    if (telemetryResponse) return telemetryResponse;

    const sponsorResponse = await handleSponsorRequest(request, env);
    if (sponsorResponse) return sponsorResponse;

    if (url.pathname !== "/v1/feedback") {
      return jsonResponse({ ok: false, error: "接口不存在" }, 404);
    }

    if (request.method !== "POST") {
      return jsonResponse(
        { ok: false, error: "不支持的请求方法" },
        405,
        { allow: "POST" },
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
    const allowUnsigned = env.ALLOW_UNSIGNED_FEEDBACK === "true";
    let sigHash = null;
    if (!signingSecret) {
      if (!allowUnsigned) {
        logEvent({
          event: "feedback_signing_unconfigured",
          status: 503,
          platform: null,
          category: null,
          issueNumber: null,
          elapsedMs: Date.now() - startedAt,
        });
        return jsonResponse(
          { ok: false, error: "反馈服务尚未配置签名密钥，请稍后再试" },
          503,
        );
      }
    } else {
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
      sigHash = sigResult.sigHash;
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

    let rateLimiterStub = null;
    let doReserved = null;
    let kvReserved = null;

    if (env.RATE_LIMITER || env.RATE_LIMIT_KV) {
      const clientIP = extractClientIP(request.headers);
      const ipHash = await sha256Hex(clientIP, 32);
      const cidHash = feedback.clientID ? await sha256Hex(feedback.clientID, 32) : null;
      const dedupHash = await sha256Hex(`${ipHash}:${feedback.category}:${feedback.message}`, 64);

      if (env.RATE_LIMITER) {
        const id = env.RATE_LIMITER.idFromName("global");
        rateLimiterStub = env.RATE_LIMITER.get(id);
        const reserveRes = await rateLimiterStub.fetch("https://rate-limiter/reserve", {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({
            ipHash,
            cidHash,
            dedupHash,
            sigHash,
            nowSeconds,
          }),
        });
        const reserveData = await reserveRes.json();
        if (!reserveRes.ok || !reserveData?.ok) {
          const status = reserveRes.status === 409 ? 409 : 429;
          const extraHeaders = status === 429 && reserveData?.retryAfter
            ? { "retry-after": String(reserveData.retryAfter) }
            : {};
          logEvent({
            event: status === 409 ? "feedback_rejected_replay" : "feedback_rate_limited",
            status,
            platform: feedback.diagnostics.platform,
            category: feedback.category,
            issueNumber: null,
            elapsedMs: Date.now() - startedAt,
          });
          return jsonResponse(
            { ok: false, error: reserveData?.error || "请求受限，请稍后再试" },
            status,
            extraHeaders,
          );
        }
        doReserved = reserveData.reserved;
      } else {
        const rlResult = await checkRateLimit(env.RATE_LIMIT_KV, {
          ipHash,
          cidHash,
          dedupHash,
          sigHash,
          nowSeconds,
        });

        if (!rlResult.ok) {
          if (rlResult.replayKey && rlResult.replayExpiry) {
            await env.RATE_LIMIT_KV.put(rlResult.replayKey, String(rlResult.replayExpiry), {
              expirationTtl: SIGNATURE_REPLAY_TTL_SECONDS,
            });
          }
          const status = rlResult.status || 429;
          const extraHeaders = status === 429 && rlResult.retryAfter
            ? { "retry-after": String(rlResult.retryAfter) }
            : {};
          logEvent({
            event: status === 409 ? "feedback_rejected_replay" : "feedback_rate_limited",
            status,
            platform: feedback.diagnostics.platform,
            category: feedback.category,
            issueNumber: null,
            elapsedMs: Date.now() - startedAt,
          });
          return jsonResponse(
            { ok: false, error: rlResult.error },
            status,
            extraHeaders,
          );
        }

        // Reserve replay key, dedup key, and rate-limit counters BEFORE calling GitHub.
        await recordRateLimit(env.RATE_LIMIT_KV, rlResult.record);
        kvReserved = rlResult.record;
      }
    }

    const rollbackReservation = async () => {
      if (rateLimiterStub && doReserved) {
        try {
          await rateLimiterStub.fetch("https://rate-limiter/rollback", {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify(doReserved),
          });
        } catch {
          // Best effort rollback; replay key stays consumed.
        }
      } else if (env.RATE_LIMIT_KV && kvReserved) {
        try {
          await rollbackRateLimit(env.RATE_LIMIT_KV, kvReserved);
        } catch {
          // Best effort rollback; replay key stays consumed.
        }
      }
    };

    let logAttachment = null;
    if (feedback.runLogExcerpt) {
      logAttachment = await storeLogAttachment(
        env,
        {
          format: "goco-feedback-logs",
          version: 1,
          issueType: "legacy",
          category: feedback.category,
          platform: feedback.diagnostics.platform,
          osVersion: feedback.diagnostics.osVersion,
          deviceModel: feedback.diagnostics.deviceModel,
          appVersion: feedback.diagnostics.appVersion,
          appBuild: feedback.diagnostics.appBuild,
          submittedAt: feedback.submittedAt || null,
          receivedAt,
          truncated: feedback.runLogTruncated,
          environment: feedback.diagnostics,
          logs: feedback.runLogExcerpt.split("\n").filter(Boolean),
        },
        url.origin,
      );
    }

    const issuePayload = {
      title: buildIssueTitle(feedback),
      body: buildIssueBody(feedback, receivedAt, logAttachment),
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
      if (logAttachment) await deleteLogAttachment(env, logAttachment.id);
      await rollbackReservation();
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
      if (logAttachment) await deleteLogAttachment(env, logAttachment.id);
      await rollbackReservation();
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
      await rollbackReservation();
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
      await rollbackReservation();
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
