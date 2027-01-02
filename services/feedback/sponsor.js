import { authenticateAdmin } from "./telemetry.js";

export const SPONSOR_CONFIG_KV_KEY = "goco:sponsor:config";
const SPONSOR_RL_PREFIX = "goco:sponsor:rl:";
const SPONSOR_RL_MAX_FAILURES = 10;
const SPONSOR_RL_WINDOW_SECONDS = 15 * 60;
const SPONSOR_RL_LOCKOUT_SECONDS = 15 * 60;
const SPONSOR_MAX_BODY_BYTES = 32 * 1024;
const SECONDS_PER_DAY = 86400;
const SECONDS_PER_HOUR = 3600;

// De-confused Base32 alphabet excluding 0, O, 1, I, L (31 chars).
const CODE_ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
const CODE_ALPHABET_SET = new Set(CODE_ALPHABET.split(""));
const DEVICE_ID_RE = /^[0-9a-f]{64}$/i;
const HEX_64_RE = /^[0-9a-f]{64}$/i;
const SUBSCRIBER_ID_RE = /^GC-[23456789ABCDEFGHJKMNPQRSTUVWXYZ]{6}$/;

// ASN.1 DER prefixes for Ed25519 keys in WebCrypto.
const ED25519_PKCS8_PREFIX = hexToBytes("302e020100300506032b657004220420");
const ED25519_SPKI_PREFIX = hexToBytes("302a300506032b6570032100");

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();

export const DEFAULT_SPONSOR_CONFIG = Object.freeze({
  gate_enabled: true,
  gate_plugins_enabled: true,
  gate_icloud_sync_enabled: true,
  gate_downloaded_tracks_enabled: true,
  gate_watch_account_sync_enabled: true,
  gate_watch_local_transfer_enabled: false,
  new_user_trial_enabled: true,
  new_user_trial_days: 3,
  new_user_trial_auto_start: false,
  legacy_grace_enabled: true,
  legacy_grace_days: 7,
  legacy_grace_cutoff_at: null,
  default_max_devices: 3,
  offline_grace_days: 7,
  lease_refresh_interval_hours: 6,
  expiry_reminder_days: 3,
  show_about_sponsor_entry: false,
  show_unlock_community_hint: true,
  community_qq_group: "1136187351",
  unlock_notice_title: "",
  unlock_notice_body: "",
  default_free_tab_library: true,
  plugin_feed_require_token: false,
});

const CONFIG_BOOLEAN_KEYS = [
  "gate_enabled",
  "gate_plugins_enabled",
  "gate_icloud_sync_enabled",
  "gate_downloaded_tracks_enabled",
  "gate_watch_account_sync_enabled",
  "gate_watch_local_transfer_enabled",
  "new_user_trial_enabled",
  "new_user_trial_auto_start",
  "legacy_grace_enabled",
  "show_about_sponsor_entry",
  "show_unlock_community_hint",
  "default_free_tab_library",
  "plugin_feed_require_token",
];

const CONFIG_INT_RANGES = {
  new_user_trial_days: [1, 90],
  legacy_grace_days: [1, 90],
  default_max_devices: [1, 20],
  offline_grace_days: [1, 30],
  lease_refresh_interval_hours: [1, 168],
  expiry_reminder_days: [0, 30],
};

const CONFIG_STRING_LIMITS = {
  community_qq_group: 64,
  unlock_notice_title: 120,
  unlock_notice_body: 1000,
};

const ALL_CONFIG_KEYS = new Set(Object.keys(DEFAULT_SPONSOR_CONFIG));

function jsonResponse(payload, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "no-store",
      "x-content-type-options": "nosniff",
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
  return Boolean(value) && typeof value === "object" && !Array.isArray(value);
}

function stripControlChars(value, { allowNewlines = false } = {}) {
  const str = String(value ?? "");
  let out = "";
  for (let i = 0; i < str.length; i += 1) {
    const code = str.charCodeAt(i);
    if (allowNewlines && (code === 10 || code === 13)) {
      out += str[i];
      continue;
    }
    if (code < 0x20 || code === 0x7f) continue;
    out += str[i];
  }
  return out;
}

function sanitizeText(value, maxLen, { allowNewlines = false } = {}) {
  if (typeof value !== "string") return "";
  const cleaned = stripControlChars(value, { allowNewlines }).trim();
  const chars = Array.from(cleaned);
  return chars.length > maxLen ? chars.slice(0, maxLen).join("") : cleaned;
}

function bytesToHex(buffer) {
  const bytes = buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer);
  let out = "";
  for (let i = 0; i < bytes.length; i += 1) {
    out += bytes[i].toString(16).padStart(2, "0");
  }
  return out;
}

function hexToBytes(hex) {
  const clean = String(hex || "").trim();
  if (!/^(?:[0-9a-f]{2})*$/i.test(clean)) {
    throw new Error("Invalid hex string");
  }
  const out = new Uint8Array(clean.length / 2);
  for (let i = 0; i < out.length; i += 1) {
    out[i] = Number.parseInt(clean.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

export function bytesToBase64Url(bytes) {
  const arr = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  let binary = "";
  for (let i = 0; i < arr.length; i += 1) {
    binary += String.fromCharCode(arr[i]);
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function base64UrlToBytes(input) {
  if (typeof input !== "string" || !input || !/^[A-Za-z0-9_-]+$/.test(input)) {
    return null;
  }
  if (input.length % 4 === 1) return null;
  const padded = input.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (input.length % 4)) % 4);
  try {
    const binary = atob(padded);
    const out = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i += 1) {
      out[i] = binary.charCodeAt(i);
    }
    if (bytesToBase64Url(out) !== input) return null;
    return out;
  } catch {
    return null;
  }
}

function decodeBase64Flexible(input) {
  const compact = String(input || "").replace(/\s+/g, "");
  if (!compact) return null;
  const normalized = compact.replace(/-/g, "+").replace(/_/g, "/");
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(normalized)) return null;
  const noPad = normalized.replace(/=+$/, "");
  if (noPad.length % 4 === 1) return null;
  const padded = noPad + "=".repeat((4 - (noPad.length % 4)) % 4);
  try {
    const binary = atob(padded);
    const out = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i += 1) {
      out[i] = binary.charCodeAt(i);
    }
    return out;
  } catch {
    return null;
  }
}

function concatBytes(prefix, body) {
  const out = new Uint8Array(prefix.length + body.length);
  out.set(prefix, 0);
  out.set(body, prefix.length);
  return out;
}

async function sha256Hex(value) {
  const bytes = typeof value === "string" ? textEncoder.encode(value) : value;
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return bytesToHex(digest);
}

function extractClientIP(headers) {
  const cfIP = headers.get("cf-connecting-ip");
  if (cfIP && cfIP.trim()) return cfIP.trim().slice(0, 64);
  const forwarded = headers.get("x-forwarded-for");
  if (forwarded && forwarded.trim()) {
    const first = forwarded.split(",")[0]?.trim();
    if (first) return first.slice(0, 64);
  }
  return "unknown";
}

function extractDeviceID(headers) {
  const raw = (headers.get("X-GoCo-Sponsor-Device-ID") || "").trim().toLowerCase();
  if (!DEVICE_ID_RE.test(raw)) return null;
  return raw;
}

function extractBearerToken(headers) {
  const auth = headers.get("Authorization") || "";
  const match = /^Bearer\s+(\S+)$/i.exec(auth.trim());
  return match ? match[1] : null;
}

function randomBase32Chars(length) {
  const limit = Math.floor(256 / CODE_ALPHABET.length) * CODE_ALPHABET.length;
  let out = "";
  const buf = new Uint8Array(length * 2);
  while (out.length < length) {
    crypto.getRandomValues(buf);
    for (let i = 0; i < buf.length && out.length < length; i += 1) {
      if (buf[i] < limit) {
        out += CODE_ALPHABET[buf[i] % CODE_ALPHABET.length];
      }
    }
  }
  return out;
}

export function generateRedeemCode() {
  const raw = randomBase32Chars(12);
  return `GOCO-${raw.slice(0, 4)}-${raw.slice(4, 8)}-${raw.slice(8, 12)}`;
}

export function normalizeRedeemCode(raw) {
  if (typeof raw !== "string") return null;
  const cleaned = raw.trim().toUpperCase().replace(/[\s-]+/g, "");
  let body = cleaned;
  if (body.length === 16 && body.startsWith("GOCO")) {
    body = body.slice(4);
  }
  if (body.length !== 12) return null;
  for (let i = 0; i < body.length; i += 1) {
    if (!CODE_ALPHABET_SET.has(body[i])) return null;
  }
  return `GOCO-${body.slice(0, 4)}-${body.slice(4, 8)}-${body.slice(8, 12)}`;
}

function generateSubscriberID() {
  return `GC-${randomBase32Chars(6)}`;
}

function generateSessionToken() {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return bytesToHex(bytes);
}

function generateRecordID() {
  if (typeof crypto.randomUUID === "function") return crypto.randomUUID();
  const bytes = new Uint8Array(16);
  crypto.getRandomValues(bytes);
  return bytesToHex(bytes);
}

function escapeLikePattern(raw) {
  return String(raw || "").replace(/[\\%_]/g, (ch) => `\\${ch}`);
}

function parseIntParam(raw, fallback, min, max) {
  if (raw === null || raw === undefined || raw === "") return fallback;
  const n = Number.parseInt(String(raw), 10);
  if (!Number.isFinite(n)) return fallback;
  return Math.max(min, Math.min(max, n));
}

function parseUnixTimestamp(value) {
  if (value === null || value === undefined || value === "") return null;
  if (typeof value === "number" && Number.isInteger(value) && value > 0) {
    return value;
  }
  if (typeof value === "string") {
    const trimmed = value.trim();
    if (/^\d+$/.test(trimmed)) {
      const parsed = Number.parseInt(trimmed, 10);
      return Number.isInteger(parsed) && parsed > 0 ? parsed : undefined;
    }
    const ms = Date.parse(trimmed);
    if (Number.isFinite(ms) && ms > 0) {
      return Math.floor(ms / 1000);
    }
  }
  return undefined;
}

async function readJsonBody(request, maxBytes = SPONSOR_MAX_BODY_BYTES) {
  const contentLength = request.headers.get("content-length");
  if (contentLength && /^\d+$/.test(contentLength.trim())) {
    if (Number.parseInt(contentLength.trim(), 10) > maxBytes) {
      return { ok: false, status: 413, error: "请求体过大" };
    }
  }
  if (!request.body) {
    return { ok: true, value: {} };
  }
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
          // ignore
        }
        return { ok: false, status: 413, error: "请求体过大" };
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
  if (total === 0) return { ok: true, value: {} };
  const merged = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    merged.set(chunk, offset);
    offset += chunk.byteLength;
  }
  try {
    const parsed = JSON.parse(textDecoder.decode(merged));
    if (!isPlainObject(parsed)) {
      return { ok: false, status: 400, error: "请求体必须是 JSON 对象" };
    }
    return { ok: true, value: parsed };
  } catch {
    return { ok: false, status: 400, error: "请求体不是有效的 JSON" };
  }
}

export async function importSponsorPrivateKey(rawKey) {
  const trimmed = getSecret(rawKey);
  if (!trimmed) throw new Error("Missing sponsor Ed25519 private key");

  let pkcs8Bytes = null;
  if (trimmed.includes("BEGIN PRIVATE KEY")) {
    const inner = trimmed
      .replace(/-----BEGIN PRIVATE KEY-----/g, "")
      .replace(/-----END PRIVATE KEY-----/g, "")
      .replace(/\\n/g, "");
    pkcs8Bytes = decodeBase64Flexible(inner);
    if (!pkcs8Bytes || pkcs8Bytes.length < 40) {
      throw new Error("Invalid PKCS#8 PEM private key");
    }
  } else if (HEX_64_RE.test(trimmed)) {
    pkcs8Bytes = concatBytes(ED25519_PKCS8_PREFIX, hexToBytes(trimmed));
  } else {
    const decoded = decodeBase64Flexible(trimmed);
    if (!decoded) throw new Error("Invalid Ed25519 private key encoding");
    if (decoded.length === 32) {
      pkcs8Bytes = concatBytes(ED25519_PKCS8_PREFIX, decoded);
    } else if (decoded.length === 48) {
      pkcs8Bytes = decoded;
    } else {
      throw new Error("Invalid Ed25519 private key length");
    }
  }

  return crypto.subtle.importKey("pkcs8", pkcs8Bytes, { name: "Ed25519" }, false, ["sign"]);
}

export async function importSponsorPublicKey(rawKey) {
  const trimmed = getSecret(rawKey);
  if (!trimmed) return null;

  let spkiBytes = null;
  if (trimmed.includes("BEGIN PUBLIC KEY")) {
    const inner = trimmed
      .replace(/-----BEGIN PUBLIC KEY-----/g, "")
      .replace(/-----END PUBLIC KEY-----/g, "")
      .replace(/\\n/g, "");
    spkiBytes = decodeBase64Flexible(inner);
    if (!spkiBytes || spkiBytes.length < 40) {
      throw new Error("Invalid SPKI PEM public key");
    }
  } else if (HEX_64_RE.test(trimmed)) {
    spkiBytes = concatBytes(ED25519_SPKI_PREFIX, hexToBytes(trimmed));
  } else {
    const decoded = decodeBase64Flexible(trimmed);
    if (!decoded) throw new Error("Invalid Ed25519 public key encoding");
    if (decoded.length === 32) {
      spkiBytes = concatBytes(ED25519_SPKI_PREFIX, decoded);
    } else if (decoded.length === 44) {
      spkiBytes = decoded;
    } else {
      throw new Error("Invalid Ed25519 public key length");
    }
  }

  return crypto.subtle.importKey("spki", spkiBytes, { name: "Ed25519" }, false, ["verify"]);
}

export async function signSponsorToken(payload, privateKey) {
  const payloadBytes = textEncoder.encode(JSON.stringify(payload));
  const payloadB64 = bytesToBase64Url(payloadBytes);
  const sigBuffer = await crypto.subtle.sign(
    { name: "Ed25519" },
    privateKey,
    textEncoder.encode(payloadB64),
  );
  return `${payloadB64}.${bytesToBase64Url(new Uint8Array(sigBuffer))}`;
}

export async function verifySponsorToken(token, publicKeys) {
  if (typeof token !== "string") return { ok: false, reason: "malformed" };
  const parts = token.split(".");
  if (parts.length !== 2 || !parts[0] || !parts[1]) {
    return { ok: false, reason: "malformed" };
  }
  const [payloadB64, sigB64] = parts;
  const sigBytes = base64UrlToBytes(sigB64);
  if (!sigBytes || sigBytes.length !== 64) {
    return { ok: false, reason: "invalid_signature_encoding" };
  }
  const payloadBytes = base64UrlToBytes(payloadB64);
  if (!payloadBytes) {
    return { ok: false, reason: "invalid_payload_encoding" };
  }
  const signedData = textEncoder.encode(payloadB64);
  let verified = false;
  for (const key of publicKeys) {
    if (!key) continue;
    try {
      const ok = await crypto.subtle.verify({ name: "Ed25519" }, key, sigBytes, signedData);
      if (ok) {
        verified = true;
        break;
      }
    } catch {
      // keep trying fallback keys
    }
  }
  if (!verified) return { ok: false, reason: "invalid_signature" };
  try {
    const payload = JSON.parse(textDecoder.decode(payloadBytes));
    if (!isPlainObject(payload)) return { ok: false, reason: "invalid_payload" };
    return { ok: true, payload };
  } catch {
    return { ok: false, reason: "invalid_payload_json" };
  }
}

async function getSigningKey(env) {
  const raw = getSecret(env?.SPONSOR_ED25519_PRIVATE_KEY);
  if (!raw) return null;
  return importSponsorPrivateKey(raw);
}

export function normalizeConfigObject(input) {
  const base = { ...DEFAULT_SPONSOR_CONFIG };
  if (!isPlainObject(input)) return base;
  for (const key of CONFIG_BOOLEAN_KEYS) {
    if (typeof input[key] === "boolean") base[key] = input[key];
  }
  for (const [key, [min, max]] of Object.entries(CONFIG_INT_RANGES)) {
    const val = input[key];
    if (typeof val === "number" && Number.isInteger(val) && val >= min && val <= max) {
      base[key] = val;
    }
  }
  for (const [key, maxLen] of Object.entries(CONFIG_STRING_LIMITS)) {
    if (typeof input[key] === "string") {
      base[key] = sanitizeText(input[key], maxLen, { allowNewlines: key === "unlock_notice_body" });
    }
  }
  const cutoff = parseUnixTimestamp(input.legacy_grace_cutoff_at);
  if (cutoff === null || (typeof cutoff === "number" && Number.isInteger(cutoff))) {
    base.legacy_grace_cutoff_at = cutoff;
  }
  return base;
}

function validateConfigPatch(input, currentConfig) {
  if (!isPlainObject(input)) {
    return { ok: false, error: "配置必须是 JSON 对象" };
  }
  const next = { ...currentConfig };
  for (const [key, val] of Object.entries(input)) {
    if (!ALL_CONFIG_KEYS.has(key)) {
      return { ok: false, error: `未知配置项: ${key}` };
    }
    if (CONFIG_BOOLEAN_KEYS.includes(key)) {
      if (typeof val !== "boolean") {
        return { ok: false, error: `${key} 必须是布尔值` };
      }
      next[key] = val;
      continue;
    }
    if (Object.prototype.hasOwnProperty.call(CONFIG_INT_RANGES, key)) {
      const [min, max] = CONFIG_INT_RANGES[key];
      if (typeof val !== "number" || !Number.isInteger(val) || val < min || val > max) {
        return { ok: false, error: `${key} 必须是 ${min}-${max} 的整数` };
      }
      next[key] = val;
      continue;
    }
    if (Object.prototype.hasOwnProperty.call(CONFIG_STRING_LIMITS, key)) {
      if (typeof val !== "string") {
        return { ok: false, error: `${key} 必须是字符串` };
      }
      next[key] = sanitizeText(val, CONFIG_STRING_LIMITS[key], {
        allowNewlines: key === "unlock_notice_body",
      });
      continue;
    }
    if (key === "legacy_grace_cutoff_at") {
      const parsed = parseUnixTimestamp(val);
      if (parsed === undefined) {
        return { ok: false, error: "legacy_grace_cutoff_at 必须是 null、Unix 秒或有效的 ISO 时间" };
      }
      next.legacy_grace_cutoff_at = parsed;
    }
  }
  return { ok: true, config: next };
}

async function loadSponsorConfig(db) {
  const row = await db
    .prepare("SELECT version, config_json, updated_at, updated_by FROM sponsor_config WHERE id = 1")
    .first();
  if (!row) {
    return {
      version: 1,
      config: { ...DEFAULT_SPONSOR_CONFIG },
      updated_at: 0,
      updated_by: "default",
      persisted: false,
    };
  }
  let parsed = {};
  try {
    parsed = JSON.parse(row.config_json);
  } catch {
    parsed = {};
  }
  return {
    version: Number(row.version || 1),
    config: normalizeConfigObject(parsed),
    updated_at: Number(row.updated_at || 0),
    updated_by: String(row.updated_by || "system"),
    persisted: true,
  };
}

async function writeAuditLog(db, { actor, action, targetType, targetId, detail = {}, nowSeconds }) {
  try {
    await db
      .prepare(
        `INSERT INTO sponsor_audit_logs (actor, action, target_type, target_id, detail_json, created_at)
         VALUES (?, ?, ?, ?, ?, ?)`,
      )
      .bind(actor, action, targetType, String(targetId || ""), JSON.stringify(detail), nowSeconds)
      .run();
  } catch (err) {
    logEvent({ event: "sponsor_audit_write_failed", error: String(err?.message || err) });
  }
}

async function buildSignedConfigToken(configState, signingKey, nowSeconds) {
  const payload = {
    ver: 1,
    kind: "config",
    config_version: configState.version,
    iat: nowSeconds,
    config: configState.config,
  };
  return signSponsorToken(payload, signingKey);
}

async function buildSignedLeaseToken({ subscriber, deviceID, config, signingKey, nowSeconds }) {
  if (subscriber.revoked) return null;
  if (subscriber.expires_at <= nowSeconds) return null;
  const leaseExp = Math.min(
    subscriber.expires_at,
    nowSeconds + config.offline_grace_days * SECONDS_PER_DAY,
  );
  const payload = {
    ver: 1,
    kind: "lease",
    sub: subscriber.id,
    dev: deviceID,
    plan: subscriber.plan_type,
    iat: nowSeconds,
    exp: subscriber.expires_at,
    lease_exp: leaseExp,
  };
  return signSponsorToken(payload, signingKey);
}

function effectiveMaxDevices(subscriber, config) {
  const override = subscriber?.max_devices_override;
  if (override !== null && override !== undefined && Number.isInteger(Number(override)) && Number(override) > 0) {
    return Number(override);
  }
  return config.default_max_devices;
}

async function listSubscriberDevices(db, subscriberID, currentDeviceID = null) {
  const { results } = await db
    .prepare(
      `SELECT device_id, device_name, os_version, app_version, bound_at, last_seen_at
       FROM sponsor_devices
       WHERE subscriber_id = ?
       ORDER BY last_seen_at DESC, bound_at DESC`,
    )
    .bind(subscriberID)
    .all();
  return (results || []).map((row) => ({
    device_id: row.device_id,
    device_name: row.device_name || "",
    os_version: row.os_version || "",
    app_version: row.app_version || "",
    bound_at: Number(row.bound_at || 0),
    last_seen_at: Number(row.last_seen_at || 0),
    is_current: currentDeviceID ? row.device_id === currentDeviceID : false,
  }));
}

async function getSubscriberBySession(db, request) {
  const token = extractBearerToken(request.headers);
  if (!token) return { present: false, subscriber: null };
  const tokenHash = await sha256Hex(token);
  const row = await db
    .prepare(
      `SELECT id, plan_type, expires_at, max_devices_override, revoked, revoked_at, note, created_at, updated_at, last_redeemed_at
       FROM sponsor_subscribers
       WHERE session_token_hash = ?`,
    )
    .bind(tokenHash)
    .first();
  if (!row) return { present: true, subscriber: null };
  return {
    present: true,
    subscriber: {
      ...row,
      expires_at: Number(row.expires_at || 0),
      max_devices_override:
        row.max_devices_override === null || row.max_devices_override === undefined
          ? null
          : Number(row.max_devices_override),
      revoked: Number(row.revoked || 0) === 1,
      revoked_at: row.revoked_at === null ? null : Number(row.revoked_at),
      created_at: Number(row.created_at || 0),
      updated_at: Number(row.updated_at || 0),
      last_redeemed_at: row.last_redeemed_at === null ? null : Number(row.last_redeemed_at),
    },
  };
}

function readDeviceMeta(body) {
  return {
    deviceName: sanitizeText(body?.device_name, 80),
    osVersion: sanitizeText(body?.os_version, 40),
    appVersion: sanitizeText(body?.app_version, 40),
  };
}

async function checkRedeemRateLimit(kv, ipHash, deviceID, nowSeconds) {
  if (!kv) return { ok: true };
  const keys = [
    `${SPONSOR_RL_PREFIX}ip:${ipHash}`,
    `${SPONSOR_RL_PREFIX}dev:${deviceID}`,
  ];
  let maxRetry = 0;
  for (const key of keys) {
    let raw = null;
    try {
      raw = await kv.get(key);
    } catch {
      continue;
    }
    if (!raw) continue;
    try {
      const entry = JSON.parse(raw);
      const lockedUntil = Number(entry?.lockedUntil || 0);
      if (lockedUntil > nowSeconds) {
        maxRetry = Math.max(maxRetry, lockedUntil - nowSeconds);
      }
    } catch {
      // ignore corrupted entry
    }
  }
  if (maxRetry > 0) {
    return { ok: false, retryAfter: maxRetry };
  }
  return { ok: true };
}

async function recordRedeemFailure(kv, ipHash, deviceID, nowSeconds) {
  if (!kv) return;
  const keys = [
    `${SPONSOR_RL_PREFIX}ip:${ipHash}`,
    `${SPONSOR_RL_PREFIX}dev:${deviceID}`,
  ];
  for (const key of keys) {
    let count = 0;
    let windowStart = nowSeconds;
    let lockedUntil = 0;
    try {
      const raw = await kv.get(key);
      if (raw) {
        const entry = JSON.parse(raw);
        if (Number(entry?.windowStart || 0) + SPONSOR_RL_WINDOW_SECONDS > nowSeconds) {
          count = Number(entry?.count || 0);
          windowStart = Number(entry.windowStart);
        }
        if (Number(entry?.lockedUntil || 0) > nowSeconds) {
          lockedUntil = Number(entry.lockedUntil);
        }
      }
    } catch {
      // reset window
    }
    count += 1;
    if (count >= SPONSOR_RL_MAX_FAILURES) {
      lockedUntil = Math.max(lockedUntil, nowSeconds + SPONSOR_RL_LOCKOUT_SECONDS);
    }
    try {
      await kv.put(
        key,
        JSON.stringify({ count, windowStart, lockedUntil }),
        { expirationTtl: SPONSOR_RL_WINDOW_SECONDS + SPONSOR_RL_LOCKOUT_SECONDS },
      );
    } catch {
      // ignore KV write error
    }
  }
}

async function clearDeviceRedeemFailures(kv, deviceID) {
  if (!kv) return;
  try {
    await kv.delete(`${SPONSOR_RL_PREFIX}dev:${deviceID}`);
  } catch {
    // ignore
  }
}

async function bindOrReplaceDevice(db, { subscriberID, deviceID, meta, maxDevices, replaceDeviceID, nowSeconds }) {
  const existing = await listSubscriberDevices(db, subscriberID, deviceID);
  const alreadyBound = existing.some((d) => d.device_id === deviceID);

  if (alreadyBound) {
    await db
      .prepare(
        `UPDATE sponsor_devices
         SET device_name = ?, os_version = ?, app_version = ?, last_seen_at = ?
         WHERE subscriber_id = ? AND device_id = ?`,
      )
      .bind(meta.deviceName, meta.osVersion, meta.appVersion, nowSeconds, subscriberID, deviceID)
      .run();
    return { ok: true, devices: await listSubscriberDevices(db, subscriberID, deviceID) };
  }

  if (existing.length < maxDevices) {
    await db
      .prepare(
        `INSERT INTO sponsor_devices (subscriber_id, device_id, device_name, os_version, app_version, bound_at, last_seen_at)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
      )
      .bind(subscriberID, deviceID, meta.deviceName, meta.osVersion, meta.appVersion, nowSeconds, nowSeconds)
      .run();
    return { ok: true, devices: await listSubscriberDevices(db, subscriberID, deviceID) };
  }

  const normalizedReplace =
    typeof replaceDeviceID === "string" && DEVICE_ID_RE.test(replaceDeviceID.trim())
      ? replaceDeviceID.trim().toLowerCase()
      : null;

  if (normalizedReplace && existing.some((d) => d.device_id === normalizedReplace)) {
    await db.batch([
      db
        .prepare("DELETE FROM sponsor_devices WHERE subscriber_id = ? AND device_id = ?")
        .bind(subscriberID, normalizedReplace),
      db
        .prepare(
          `INSERT INTO sponsor_devices (subscriber_id, device_id, device_name, os_version, app_version, bound_at, last_seen_at)
           VALUES (?, ?, ?, ?, ?, ?, ?)`,
        )
        .bind(subscriberID, deviceID, meta.deviceName, meta.osVersion, meta.appVersion, nowSeconds, nowSeconds),
    ]);
    return { ok: true, devices: await listSubscriberDevices(db, subscriberID, deviceID) };
  }

  return {
    ok: false,
    max_devices: maxDevices,
    devices: existing,
  };
}

async function allocateUniqueSubscriberID(db) {
  for (let i = 0; i < 6; i += 1) {
    const candidate = generateSubscriberID();
    const exists = await db
      .prepare("SELECT id FROM sponsor_subscribers WHERE id = ?")
      .bind(candidate)
      .first();
    if (!exists) return candidate;
  }
  throw new Error("Unable to allocate unique subscriber id");
}

function requireDB(env) {
  if (!env?.TELEMETRY_DB) {
    return { ok: false, response: jsonResponse({ ok: false, error: "赞助服务数据库未配置" }, 503) };
  }
  return { ok: true, db: env.TELEMETRY_DB };
}

async function handleClientConfig(request, env, nowSeconds) {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return jsonResponse({ ok: false, error: "不支持的请求方法" }, 405, { allow: "GET, HEAD" });
  }
  const dbCheck = requireDB(env);
  if (!dbCheck.ok) return dbCheck.response;
  let signingKey;
  try {
    signingKey = await getSigningKey(env);
  } catch (err) {
    logEvent({ event: "sponsor_key_error", error: String(err?.message || err) });
    return jsonResponse({ ok: false, error: "赞助签名密钥配置无效" }, 503);
  }
  if (!signingKey) {
    return jsonResponse({ ok: false, error: "赞助签名密钥尚未配置" }, 503);
  }
  const configState = await loadSponsorConfig(dbCheck.db);
  const configToken = await buildSignedConfigToken(configState, signingKey, nowSeconds);
  const res = jsonResponse({
    ok: true,
    config_token: configToken,
    config: configState.config,
  });
  return request.method === "HEAD" ? new Response(null, res) : res;
}

async function handleClientRedeem(request, env, nowSeconds) {
  if (request.method !== "POST") {
    return jsonResponse({ ok: false, error: "不支持的请求方法" }, 405, { allow: "POST" });
  }
  const dbCheck = requireDB(env);
  if (!dbCheck.ok) return dbCheck.response;
  const db = dbCheck.db;

  const deviceID = extractDeviceID(request.headers);
  if (!deviceID) {
    return jsonResponse({ ok: false, error_code: "invalid_device_id", error: "缺少或无效的设备标识" }, 400);
  }

  let signingKey;
  try {
    signingKey = await getSigningKey(env);
  } catch {
    return jsonResponse({ ok: false, error: "赞助签名密钥配置无效" }, 503);
  }
  if (!signingKey) {
    return jsonResponse({ ok: false, error: "赞助签名密钥尚未配置" }, 503);
  }

  const clientIP = extractClientIP(request.headers);
  const ipHash = await sha256Hex(clientIP);
  const rlCheck = await checkRedeemRateLimit(env.RATE_LIMIT_KV, ipHash, deviceID, nowSeconds);
  if (!rlCheck.ok) {
    return jsonResponse(
      {
        ok: false,
        error_code: "rate_limited",
        error: "兑换失败次数过多，请稍后再试",
        retry_after: rlCheck.retryAfter,
      },
      429,
      { "retry-after": String(rlCheck.retryAfter) },
    );
  }

  const bodyRes = await readJsonBody(request);
  if (!bodyRes.ok) {
    return jsonResponse({ ok: false, error: bodyRes.error }, bodyRes.status);
  }
  const body = bodyRes.value;
  const normalizedCode = normalizeRedeemCode(body.code);
  if (!normalizedCode) {
    await recordRedeemFailure(env.RATE_LIMIT_KV, ipHash, deviceID, nowSeconds);
    return jsonResponse({ ok: false, error_code: "invalid_code", error: "激活码格式不正确" }, 400);
  }

  const meta = readDeviceMeta(body);
  const replaceDeviceID = typeof body.replace_device_id === "string" ? body.replace_device_id : null;

  const sessionLookup = await getSubscriberBySession(db, request);
  if (sessionLookup.present && !sessionLookup.subscriber) {
    return jsonResponse({ ok: false, error_code: "invalid_session", error: "订阅会话无效，请重新验证" }, 401);
  }
  let subscriber = sessionLookup.subscriber;
  if (subscriber && subscriber.revoked) {
    return jsonResponse({ ok: false, error_code: "subscriber_revoked", error: "该订阅已被停用，请联系管理员" }, 403);
  }

  const configState = await loadSponsorConfig(db);
  const codeHash = await sha256Hex(normalizedCode);
  const codeRow = await db
    .prepare(
      `SELECT id, duration_days, status
       FROM sponsor_codes
       WHERE code_hash = ?`,
    )
    .bind(codeHash)
    .first();

  if (!codeRow) {
    await recordRedeemFailure(env.RATE_LIMIT_KV, ipHash, deviceID, nowSeconds);
    return jsonResponse({ ok: false, error_code: "invalid_code", error: "激活码无效或不存在" }, 404);
  }
  if (codeRow.status === "revoked") {
    await recordRedeemFailure(env.RATE_LIMIT_KV, ipHash, deviceID, nowSeconds);
    return jsonResponse({ ok: false, error_code: "code_revoked", error: "该激活码已作废" }, 409);
  }
  if (codeRow.status === "redeemed") {
    await recordRedeemFailure(env.RATE_LIMIT_KV, ipHash, deviceID, nowSeconds);
    return jsonResponse({ ok: false, error_code: "code_already_redeemed", error: "该激活码已被使用" }, 409);
  }

  // Check device slot BEFORE consuming the code so a 409 never burns the user's code.
  if (subscriber) {
    const maxDevices = effectiveMaxDevices(subscriber, configState.config);
    const existingDevices = await listSubscriberDevices(db, subscriber.id, deviceID);
    const alreadyBound = existingDevices.some((d) => d.device_id === deviceID);
    const canReplace =
      typeof replaceDeviceID === "string" &&
      DEVICE_ID_RE.test(replaceDeviceID.trim()) &&
      existingDevices.some((d) => d.device_id === replaceDeviceID.trim().toLowerCase());
    if (!alreadyBound && existingDevices.length >= maxDevices && !canReplace) {
      return jsonResponse(
        {
          ok: false,
          error_code: "device_limit_reached",
          error: `已达到设备绑定上限（${maxDevices} 台），请先解绑或替换一台设备`,
          max_devices: maxDevices,
          devices: existingDevices,
        },
        409,
      );
    }
  }

  let newSessionToken = null;
  let targetSubscriberID = subscriber ? subscriber.id : null;
  if (!targetSubscriberID) {
    targetSubscriberID = await allocateUniqueSubscriberID(db);
    newSessionToken = generateSessionToken();
  }

  // Atomic conditional consume of the code.
  const consumeRes = await db
    .prepare(
      `UPDATE sponsor_codes
       SET status = 'redeemed',
           redeemed_at = ?,
           redeemed_by_subscriber_id = ?,
           redeemed_by_device_id = ?
       WHERE id = ? AND status = 'unused'`,
    )
    .bind(nowSeconds, targetSubscriberID, deviceID, codeRow.id)
    .run();
  if (!consumeRes?.meta?.changes) {
    await recordRedeemFailure(env.RATE_LIMIT_KV, ipHash, deviceID, nowSeconds);
    return jsonResponse({ ok: false, error_code: "code_already_redeemed", error: "该激活码已被使用" }, 409);
  }

  const durationSeconds = Number(codeRow.duration_days) * SECONDS_PER_DAY;
  let devices = [];

  try {
    if (subscriber) {
      const nextExpiresAt = Math.max(subscriber.expires_at, nowSeconds) + durationSeconds;
      await db
        .prepare(
          `UPDATE sponsor_subscribers
           SET plan_type = 'subscription',
               expires_at = ?,
               updated_at = ?,
               last_redeemed_at = ?
           WHERE id = ?`,
        )
        .bind(nextExpiresAt, nowSeconds, nowSeconds, subscriber.id)
        .run();
      subscriber = {
        ...subscriber,
        plan_type: "subscription",
        expires_at: nextExpiresAt,
        updated_at: nowSeconds,
        last_redeemed_at: nowSeconds,
      };
      const maxDevices = effectiveMaxDevices(subscriber, configState.config);
      const bindRes = await bindOrReplaceDevice(db, {
        subscriberID: subscriber.id,
        deviceID,
        meta,
        maxDevices,
        replaceDeviceID,
        nowSeconds,
      });
      if (!bindRes.ok) {
        // Revert code consumption if a concurrent bind filled the last slot.
        await db
          .prepare(
            `UPDATE sponsor_codes
             SET status = 'unused', redeemed_at = NULL, redeemed_by_subscriber_id = NULL, redeemed_by_device_id = NULL
             WHERE id = ?`,
          )
          .bind(codeRow.id)
          .run();
        return jsonResponse(
          {
            ok: false,
            error_code: "device_limit_reached",
            error: `已达到设备绑定上限（${bindRes.max_devices} 台），请先解绑或替换一台设备`,
            max_devices: bindRes.max_devices,
            devices: bindRes.devices,
          },
          409,
        );
      }
      devices = bindRes.devices;
    } else {
      const sessionHash = await sha256Hex(newSessionToken);
      const expiresAt = nowSeconds + durationSeconds;
      await db.batch([
        db
          .prepare(
            `INSERT INTO sponsor_subscribers (
              id, session_token_hash, plan_type, expires_at, revoked, note, created_at, updated_at, last_redeemed_at
            ) VALUES (?, ?, 'subscription', ?, 0, '', ?, ?, ?)`,
          )
          .bind(targetSubscriberID, sessionHash, expiresAt, nowSeconds, nowSeconds, nowSeconds),
        db
          .prepare(
            `INSERT INTO sponsor_devices (
              subscriber_id, device_id, device_name, os_version, app_version, bound_at, last_seen_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?)`,
          )
          .bind(targetSubscriberID, deviceID, meta.deviceName, meta.osVersion, meta.appVersion, nowSeconds, nowSeconds),
      ]);
      subscriber = {
        id: targetSubscriberID,
        plan_type: "subscription",
        expires_at: expiresAt,
        max_devices_override: null,
        revoked: false,
      };
      devices = await listSubscriberDevices(db, targetSubscriberID, deviceID);
    }
  } catch (err) {
    // Best-effort rollback of code consumption if persistence failed.
    await db
      .prepare(
        `UPDATE sponsor_codes
         SET status = 'unused', redeemed_at = NULL, redeemed_by_subscriber_id = NULL, redeemed_by_device_id = NULL
         WHERE id = ?`,
      )
      .bind(codeRow.id)
      .run()
      .catch(() => {});
    throw err;
  }

  await clearDeviceRedeemFailures(env.RATE_LIMIT_KV, deviceID);
  await writeAuditLog(db, {
    actor: `device:${deviceID.slice(0, 8)}`,
    action: "code_redeemed",
    targetType: "subscriber",
    targetId: subscriber.id,
    detail: { code_id: codeRow.id, duration_days: Number(codeRow.duration_days) },
    nowSeconds,
  });

  const maxDevices = effectiveMaxDevices(subscriber, configState.config);
  const leaseToken = await buildSignedLeaseToken({
    subscriber,
    deviceID,
    config: configState.config,
    signingKey,
    nowSeconds,
  });
  const configToken = await buildSignedConfigToken(configState, signingKey, nowSeconds);

  const responsePayload = {
    ok: true,
    subscriber_id: subscriber.id,
    plan_type: subscriber.plan_type,
    expires_at: subscriber.expires_at,
    max_devices: maxDevices,
    revoked: false,
    lease_token: leaseToken,
    devices,
    config_token: configToken,
  };
  if (newSessionToken) {
    responsePayload.session_token = newSessionToken;
  } else {
    responsePayload.session_token = extractBearerToken(request.headers);
  }
  return jsonResponse(responsePayload);
}

async function handleClientRefresh(request, env, nowSeconds) {
  if (request.method !== "POST") {
    return jsonResponse({ ok: false, error: "不支持的请求方法" }, 405, { allow: "POST" });
  }
  const dbCheck = requireDB(env);
  if (!dbCheck.ok) return dbCheck.response;
  const db = dbCheck.db;

  const deviceID = extractDeviceID(request.headers);
  if (!deviceID) {
    return jsonResponse({ ok: false, error_code: "invalid_device_id", error: "缺少或无效的设备标识" }, 400);
  }

  const sessionLookup = await getSubscriberBySession(db, request);
  if (!sessionLookup.subscriber) {
    return jsonResponse({ ok: false, error_code: "invalid_session", error: "需要有效的订阅会话" }, 401);
  }

  let signingKey;
  try {
    signingKey = await getSigningKey(env);
  } catch {
    return jsonResponse({ ok: false, error: "赞助签名密钥配置无效" }, 503);
  }
  if (!signingKey) {
    return jsonResponse({ ok: false, error: "赞助签名密钥尚未配置" }, 503);
  }

  const bodyRes = await readJsonBody(request);
  if (!bodyRes.ok) {
    return jsonResponse({ ok: false, error: bodyRes.error }, bodyRes.status);
  }
  const meta = readDeviceMeta(bodyRes.value);
  const replaceDeviceID =
    typeof bodyRes.value.replace_device_id === "string" ? bodyRes.value.replace_device_id : null;

  const subscriber = sessionLookup.subscriber;
  const configState = await loadSponsorConfig(db);
  const maxDevices = effectiveMaxDevices(subscriber, configState.config);
  const configToken = await buildSignedConfigToken(configState, signingKey, nowSeconds);

  if (subscriber.revoked || subscriber.expires_at <= nowSeconds) {
    const devices = await listSubscriberDevices(db, subscriber.id, deviceID);
    return jsonResponse({
      ok: true,
      subscriber_id: subscriber.id,
      session_token: extractBearerToken(request.headers),
      plan_type: subscriber.plan_type,
      expires_at: subscriber.expires_at,
      max_devices: maxDevices,
      revoked: subscriber.revoked,
      lease_token: null,
      devices,
      config_token: configToken,
    });
  }

  const bindRes = await bindOrReplaceDevice(db, {
    subscriberID: subscriber.id,
    deviceID,
    meta,
    maxDevices,
    replaceDeviceID,
    nowSeconds,
  });
  if (!bindRes.ok) {
    return jsonResponse(
      {
        ok: false,
        error_code: "device_limit_reached",
        error: `已达到设备绑定上限（${bindRes.max_devices} 台），请先解绑或替换一台设备`,
        max_devices: bindRes.max_devices,
        devices: bindRes.devices,
      },
      409,
    );
  }

  const leaseToken = await buildSignedLeaseToken({
    subscriber,
    deviceID,
    config: configState.config,
    signingKey,
    nowSeconds,
  });

  return jsonResponse({
    ok: true,
    subscriber_id: subscriber.id,
    session_token: extractBearerToken(request.headers),
    plan_type: subscriber.plan_type,
    expires_at: subscriber.expires_at,
    max_devices: maxDevices,
    revoked: false,
    lease_token: leaseToken,
    devices: bindRes.devices,
    config_token: configToken,
  });
}

async function createTrialEntitlement({ db, signingKey, configState, deviceID, meta, claimType, durationDays, installedPluginCount = null, nowSeconds }) {
  const subscriberID = await allocateUniqueSubscriberID(db);
  const sessionToken = generateSessionToken();
  const sessionHash = await sha256Hex(sessionToken);
  const expiresAt = nowSeconds + durationDays * SECONDS_PER_DAY;

  const claimRes = await db
    .prepare(
      `INSERT OR IGNORE INTO sponsor_trial_claims (device_id, claim_type, subscriber_id, duration_days, installed_plugin_count, claimed_at)
       VALUES (?, ?, ?, ?, ?, ?)`,
    )
    .bind(deviceID, claimType, subscriberID, durationDays, installedPluginCount, nowSeconds)
    .run();

  if (!claimRes?.meta?.changes) {
    return { ok: false, status: 409, error_code: "trial_already_claimed", error: "当前设备已领取过试用或过渡体验" };
  }

  try {
    await db.batch([
      db
        .prepare(
          `INSERT INTO sponsor_subscribers (
            id, session_token_hash, plan_type, expires_at, revoked, note, created_at, updated_at
          ) VALUES (?, ?, ?, ?, 0, '', ?, ?)`,
        )
        .bind(subscriberID, sessionHash, claimType, expiresAt, nowSeconds, nowSeconds),
      db
        .prepare(
          `INSERT INTO sponsor_devices (
            subscriber_id, device_id, device_name, os_version, app_version, bound_at, last_seen_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?)`,
        )
        .bind(subscriberID, deviceID, meta.deviceName, meta.osVersion, meta.appVersion, nowSeconds, nowSeconds),
    ]);
  } catch (err) {
    await db.prepare("DELETE FROM sponsor_trial_claims WHERE device_id = ?").bind(deviceID).run().catch(() => {});
    throw err;
  }

  const subscriber = {
    id: subscriberID,
    plan_type: claimType,
    expires_at: expiresAt,
    max_devices_override: null,
    revoked: false,
  };
  const maxDevices = effectiveMaxDevices(subscriber, configState.config);
  const devices = await listSubscriberDevices(db, subscriberID, deviceID);
  const leaseToken = await buildSignedLeaseToken({
    subscriber,
    deviceID,
    config: configState.config,
    signingKey,
    nowSeconds,
  });
  const configToken = await buildSignedConfigToken(configState, signingKey, nowSeconds);

  await writeAuditLog(db, {
    actor: `device:${deviceID.slice(0, 8)}`,
    action: claimType === "trial" ? "trial_started" : "legacy_grace_claimed",
    targetType: "subscriber",
    targetId: subscriberID,
    detail: { duration_days: durationDays, installed_plugin_count: installedPluginCount },
    nowSeconds,
  });

  return {
    ok: true,
    payload: {
      ok: true,
      subscriber_id: subscriberID,
      session_token: sessionToken,
      plan_type: claimType,
      expires_at: expiresAt,
      max_devices: maxDevices,
      revoked: false,
      lease_token: leaseToken,
      devices,
      config_token: configToken,
    },
  };
}

async function handleClientTrialStart(request, env, nowSeconds) {
  if (request.method !== "POST") {
    return jsonResponse({ ok: false, error: "不支持的请求方法" }, 405, { allow: "POST" });
  }
  const dbCheck = requireDB(env);
  if (!dbCheck.ok) return dbCheck.response;
  const db = dbCheck.db;

  const deviceID = extractDeviceID(request.headers);
  if (!deviceID) {
    return jsonResponse({ ok: false, error_code: "invalid_device_id", error: "缺少或无效的设备标识" }, 400);
  }

  let signingKey;
  try {
    signingKey = await getSigningKey(env);
  } catch {
    return jsonResponse({ ok: false, error: "赞助签名密钥配置无效" }, 503);
  }
  if (!signingKey) {
    return jsonResponse({ ok: false, error: "赞助签名密钥尚未配置" }, 503);
  }

  const bodyRes = await readJsonBody(request);
  if (!bodyRes.ok) {
    return jsonResponse({ ok: false, error: bodyRes.error }, bodyRes.status);
  }

  const configState = await loadSponsorConfig(db);
  if (!configState.config.new_user_trial_enabled) {
    return jsonResponse({ ok: false, error_code: "trial_disabled", error: "当前未开放新用户试用" }, 403);
  }

  const result = await createTrialEntitlement({
    db,
    signingKey,
    configState,
    deviceID,
    meta: readDeviceMeta(bodyRes.value),
    claimType: "trial",
    durationDays: configState.config.new_user_trial_days,
    nowSeconds,
  });

  if (!result.ok) {
    return jsonResponse({ ok: false, error_code: result.error_code, error: result.error }, result.status);
  }
  return jsonResponse(result.payload);
}

async function handleClientLegacyGrace(request, env, nowSeconds) {
  if (request.method !== "POST") {
    return jsonResponse({ ok: false, error: "不支持的请求方法" }, 405, { allow: "POST" });
  }
  const dbCheck = requireDB(env);
  if (!dbCheck.ok) return dbCheck.response;
  const db = dbCheck.db;

  const deviceID = extractDeviceID(request.headers);
  if (!deviceID) {
    return jsonResponse({ ok: false, error_code: "invalid_device_id", error: "缺少或无效的设备标识" }, 400);
  }

  let signingKey;
  try {
    signingKey = await getSigningKey(env);
  } catch {
    return jsonResponse({ ok: false, error: "赞助签名密钥配置无效" }, 503);
  }
  if (!signingKey) {
    return jsonResponse({ ok: false, error: "赞助签名密钥尚未配置" }, 503);
  }

  const bodyRes = await readJsonBody(request);
  if (!bodyRes.ok) {
    return jsonResponse({ ok: false, error: bodyRes.error }, bodyRes.status);
  }

  const configState = await loadSponsorConfig(db);
  if (!configState.config.legacy_grace_enabled) {
    return jsonResponse({ ok: false, error_code: "legacy_grace_disabled", error: "当前未开放老用户过渡体验" }, 403);
  }

  const cutoff = configState.config.legacy_grace_cutoff_at;
  if (cutoff !== null && cutoff !== undefined && nowSeconds > Number(cutoff)) {
    return jsonResponse({ ok: false, error_code: "legacy_grace_expired", error: "老用户过渡体验领取已截止" }, 403);
  }

  const pluginCount = bodyRes.value.installed_plugin_count;
  if (typeof pluginCount !== "number" || !Number.isInteger(pluginCount) || pluginCount < 1 || pluginCount > 500) {
    return jsonResponse({ ok: false, error_code: "legacy_grace_ineligible", error: "未检测到符合条件的已安装插件" }, 403);
  }

  const result = await createTrialEntitlement({
    db,
    signingKey,
    configState,
    deviceID,
    meta: readDeviceMeta(bodyRes.value),
    claimType: "legacy_grace",
    durationDays: configState.config.legacy_grace_days,
    installedPluginCount: pluginCount,
    nowSeconds,
  });

  if (!result.ok) {
    return jsonResponse({ ok: false, error_code: result.error_code, error: result.error }, result.status);
  }
  return jsonResponse(result.payload);
}

async function handleClientListDevices(request, env) {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return jsonResponse({ ok: false, error: "不支持的请求方法" }, 405, { allow: "GET, HEAD" });
  }
  const dbCheck = requireDB(env);
  if (!dbCheck.ok) return dbCheck.response;
  const db = dbCheck.db;

  const sessionLookup = await getSubscriberBySession(db, request);
  if (!sessionLookup.subscriber) {
    return jsonResponse({ ok: false, error_code: "invalid_session", error: "需要有效的订阅会话" }, 401);
  }
  const currentDeviceID = extractDeviceID(request.headers);
  const configState = await loadSponsorConfig(db);
  const maxDevices = effectiveMaxDevices(sessionLookup.subscriber, configState.config);
  const devices = await listSubscriberDevices(db, sessionLookup.subscriber.id, currentDeviceID);
  const res = jsonResponse({ ok: true, max_devices: maxDevices, devices });
  return request.method === "HEAD" ? new Response(null, res) : res;
}

async function handleClientDeleteDevice(request, env, rawTargetDeviceID) {
  if (request.method !== "DELETE") {
    return jsonResponse({ ok: false, error: "不支持的请求方法" }, 405, { allow: "DELETE" });
  }
  const dbCheck = requireDB(env);
  if (!dbCheck.ok) return dbCheck.response;
  const db = dbCheck.db;

  const sessionLookup = await getSubscriberBySession(db, request);
  if (!sessionLookup.subscriber) {
    return jsonResponse({ ok: false, error_code: "invalid_session", error: "需要有效的订阅会话" }, 401);
  }
  const targetDeviceID = String(rawTargetDeviceID || "").trim().toLowerCase();
  if (!DEVICE_ID_RE.test(targetDeviceID)) {
    return jsonResponse({ ok: false, error_code: "invalid_device_id", error: "无效的设备标识" }, 400);
  }

  await db
    .prepare("DELETE FROM sponsor_devices WHERE subscriber_id = ? AND device_id = ?")
    .bind(sessionLookup.subscriber.id, targetDeviceID)
    .run();

  const currentDeviceID = extractDeviceID(request.headers);
  const configState = await loadSponsorConfig(db);
  const maxDevices = effectiveMaxDevices(sessionLookup.subscriber, configState.config);
  const devices = await listSubscriberDevices(db, sessionLookup.subscriber.id, currentDeviceID);
  return jsonResponse({ ok: true, max_devices: maxDevices, devices });
}

async function guardAdmin(request, env, nowSeconds, allowedMethods) {
  if (!allowedMethods.includes(request.method)) {
    return {
      ok: false,
      response: jsonResponse(
        { ok: false, error: "不支持的请求方法" },
        405,
        { allow: allowedMethods.join(", ") },
      ),
    };
  }
  const auth = await authenticateAdmin(request, env, nowSeconds);
  if (!auth.ok) {
    return { ok: false, response: jsonResponse({ ok: false, error: auth.error }, auth.status) };
  }
  const dbCheck = requireDB(env);
  if (!dbCheck.ok) return { ok: false, response: dbCheck.response };
  return { ok: true, db: dbCheck.db, actor: `admin:${auth.method}` };
}

async function handleAdminOverview(request, env, nowSeconds) {
  const guard = await guardAdmin(request, env, nowSeconds, ["GET", "HEAD"]);
  if (!guard.ok) return guard.response;
  const db = guard.db;
  const expiringCutoff = nowSeconds + 7 * SECONDS_PER_DAY;

  const [subStats, codeStats, devStats, configState, auditRes] = await Promise.all([
    db
      .prepare(
        `SELECT
           COUNT(*) AS total,
           SUM(CASE WHEN revoked = 0 AND expires_at > ? THEN 1 ELSE 0 END) AS active,
           SUM(CASE WHEN revoked = 0 AND expires_at > ? AND plan_type = 'subscription' THEN 1 ELSE 0 END) AS active_paid,
           SUM(CASE WHEN revoked = 0 AND expires_at > ? AND plan_type = 'trial' THEN 1 ELSE 0 END) AS active_trial,
           SUM(CASE WHEN revoked = 0 AND expires_at > ? AND plan_type = 'legacy_grace' THEN 1 ELSE 0 END) AS active_legacy_grace,
           SUM(CASE WHEN revoked = 0 AND expires_at <= ? THEN 1 ELSE 0 END) AS expired,
           SUM(CASE WHEN revoked = 1 THEN 1 ELSE 0 END) AS revoked,
           SUM(CASE WHEN revoked = 0 AND expires_at > ? AND expires_at <= ? THEN 1 ELSE 0 END) AS expiring_7d
         FROM sponsor_subscribers`,
      )
      .bind(nowSeconds, nowSeconds, nowSeconds, nowSeconds, nowSeconds, nowSeconds, expiringCutoff)
      .first(),
    db
      .prepare(
        `SELECT
           COUNT(*) AS total,
           SUM(CASE WHEN status = 'unused' THEN 1 ELSE 0 END) AS unused,
           SUM(CASE WHEN status = 'redeemed' THEN 1 ELSE 0 END) AS redeemed,
           SUM(CASE WHEN status = 'revoked' THEN 1 ELSE 0 END) AS revoked
         FROM sponsor_codes`,
      )
      .first(),
    db.prepare("SELECT COUNT(*) AS total FROM sponsor_devices").first(),
    loadSponsorConfig(db),
    db
      .prepare(
        `SELECT id, actor, action, target_type, target_id, detail_json, created_at
         FROM sponsor_audit_logs
         ORDER BY created_at DESC, id DESC
         LIMIT 15`,
      )
      .all(),
  ]);

  const signingConfigured = Boolean(getSecret(env?.SPONSOR_ED25519_PRIVATE_KEY));
  const payload = {
    ok: true,
    stats: {
      total_subscribers: Number(subStats?.total || 0),
      active_subscribers: Number(subStats?.active || 0),
      active_paid: Number(subStats?.active_paid || 0),
      active_trial: Number(subStats?.active_trial || 0),
      active_legacy_grace: Number(subStats?.active_legacy_grace || 0),
      expired_subscribers: Number(subStats?.expired || 0),
      revoked_subscribers: Number(subStats?.revoked || 0),
      expiring_soon_7d: Number(subStats?.expiring_7d || 0),
      total_devices: Number(devStats?.total || 0),
      codes_total: Number(codeStats?.total || 0),
      codes_unused: Number(codeStats?.unused || 0),
      codes_redeemed: Number(codeStats?.redeemed || 0),
      codes_revoked: Number(codeStats?.revoked || 0),
    },
    config_version: configState.version,
    config_updated_at: configState.updated_at,
    gate_enabled: configState.config.gate_enabled,
    plugin_feed_require_token: configState.config.plugin_feed_require_token,
    signing_configured: signingConfigured,
    kv_configured: Boolean(env?.RATE_LIMIT_KV),
    recent_audit: (auditRes?.results || []).map((row) => {
      let detail = {};
      try {
        detail = JSON.parse(row.detail_json || "{}");
      } catch {
        detail = {};
      }
      return {
        id: Number(row.id),
        actor: row.actor,
        action: row.action,
        target_type: row.target_type,
        target_id: row.target_id,
        detail,
        created_at: Number(row.created_at || 0),
      };
    }),
  };

  const res = jsonResponse(payload);
  return request.method === "HEAD" ? new Response(null, res) : res;
}

async function handleAdminGetConfig(request, env, nowSeconds) {
  const guard = await guardAdmin(request, env, nowSeconds, ["GET", "HEAD"]);
  if (!guard.ok) return guard.response;
  const configState = await loadSponsorConfig(guard.db);
  const res = jsonResponse({
    ok: true,
    version: configState.version,
    updated_at: configState.updated_at,
    updated_by: configState.updated_by,
    config: configState.config,
    signing_configured: Boolean(getSecret(env?.SPONSOR_ED25519_PRIVATE_KEY)),
    kv_configured: Boolean(env?.RATE_LIMIT_KV),
  });
  return request.method === "HEAD" ? new Response(null, res) : res;
}

async function handleAdminPutConfig(request, env, nowSeconds) {
  const guard = await guardAdmin(request, env, nowSeconds, ["PUT"]);
  if (!guard.ok) return guard.response;
  const db = guard.db;

  const bodyRes = await readJsonBody(request);
  if (!bodyRes.ok) {
    return jsonResponse({ ok: false, error: bodyRes.error }, bodyRes.status);
  }
  const patchSource = isPlainObject(bodyRes.value.config) ? bodyRes.value.config : bodyRes.value;
  const current = await loadSponsorConfig(db);
  const validation = validateConfigPatch(patchSource, current.config);
  if (!validation.ok) {
    return jsonResponse({ ok: false, error: validation.error }, 400);
  }

  const nextVersion = current.persisted ? current.version + 1 : 2;
  const configJson = JSON.stringify(validation.config);
  await db
    .prepare(
      `INSERT INTO sponsor_config (id, version, config_json, updated_at, updated_by)
       VALUES (1, ?, ?, ?, ?)
       ON CONFLICT(id) DO UPDATE SET
         version = excluded.version,
         config_json = excluded.config_json,
         updated_at = excluded.updated_at,
         updated_by = excluded.updated_by`,
    )
    .bind(nextVersion, configJson, nowSeconds, guard.actor)
    .run();

  let kvSynced = false;
  if (env.RATE_LIMIT_KV) {
    try {
      await env.RATE_LIMIT_KV.put(
        SPONSOR_CONFIG_KV_KEY,
        JSON.stringify({
          version: nextVersion,
          updated_at: nowSeconds,
          config: validation.config,
        }),
      );
      kvSynced = true;
    } catch (err) {
      logEvent({ event: "sponsor_kv_sync_failed", error: String(err?.message || err) });
    }
  }

  await writeAuditLog(db, {
    actor: guard.actor,
    action: "config_updated",
    targetType: "config",
    targetId: String(nextVersion),
    detail: {
      kv_synced: kvSynced,
      gate_enabled: validation.config.gate_enabled,
      plugin_feed_require_token: validation.config.plugin_feed_require_token,
    },
    nowSeconds,
  });

  return jsonResponse({
    ok: true,
    version: nextVersion,
    updated_at: nowSeconds,
    updated_by: guard.actor,
    config: validation.config,
    kv_synced: kvSynced,
  });
}

async function handleAdminGenerateCodes(request, env, nowSeconds) {
  const guard = await guardAdmin(request, env, nowSeconds, ["POST"]);
  if (!guard.ok) return guard.response;
  const db = guard.db;

  const bodyRes = await readJsonBody(request);
  if (!bodyRes.ok) {
    return jsonResponse({ ok: false, error: bodyRes.error }, bodyRes.status);
  }
  const durationDays = bodyRes.value.duration_days;
  const count = bodyRes.value.count;
  if (typeof durationDays !== "number" || !Number.isInteger(durationDays) || durationDays < 1 || durationDays > 3650) {
    return jsonResponse({ ok: false, error: "duration_days 必须是 1-3650 的整数" }, 400);
  }
  if (typeof count !== "number" || !Number.isInteger(count) || count < 1 || count > 50) {
    return jsonResponse({ ok: false, error: "count 必须是 1-50 的整数" }, 400);
  }
  const batchLabel = sanitizeText(bodyRes.value.batch_label, 64);
  const note = sanitizeText(bodyRes.value.note, 200);

  const generated = [];
  const seenHashes = new Set();
  const statements = [];

  while (generated.length < count) {
    const code = generateRedeemCode();
    const codeHash = await sha256Hex(code);
    if (seenHashes.has(codeHash)) continue;
    seenHashes.add(codeHash);
    const id = generateRecordID();
    const last4 = code.slice(-4);
    statements.push(
      db
        .prepare(
          `INSERT INTO sponsor_codes (id, code_hash, code_last4, duration_days, batch_label, note, status, created_at)
           VALUES (?, ?, ?, ?, ?, ?, 'unused', ?)`,
        )
        .bind(id, codeHash, last4, durationDays, batchLabel, note, nowSeconds),
    );
    generated.push({
      id,
      code,
      code_last4: last4,
      duration_days: durationDays,
      batch_label: batchLabel,
      note,
      status: "unused",
      created_at: nowSeconds,
    });
  }

  await db.batch(statements);
  await writeAuditLog(db, {
    actor: guard.actor,
    action: "codes_generated",
    targetType: "batch",
    targetId: batchLabel || `${durationDays}d`,
    detail: { count, duration_days: durationDays, batch_label: batchLabel },
    nowSeconds,
  });

  return jsonResponse({
    ok: true,
    count: generated.length,
    duration_days: durationDays,
    batch_label: batchLabel,
    codes: generated,
  });
}

async function handleAdminListCodes(request, env, url, nowSeconds) {
  const guard = await guardAdmin(request, env, nowSeconds, ["GET", "HEAD"]);
  if (!guard.ok) return guard.response;
  const db = guard.db;

  const status = (url.searchParams.get("status") || "all").trim();
  const q = sanitizeText(url.searchParams.get("q") || "", 80);
  const limit = parseIntParam(url.searchParams.get("limit"), 50, 1, 200);
  const offset = parseIntParam(url.searchParams.get("offset"), 0, 0, 100000);

  const clauses = [];
  const params = [];
  if (status === "unused" || status === "redeemed" || status === "revoked") {
    clauses.push("status = ?");
    params.push(status);
  }
  if (q) {
    const pattern = `%${escapeLikePattern(q)}%`;
    clauses.push(
      `(code_last4 LIKE ? ESCAPE '\\' OR batch_label LIKE ? ESCAPE '\\' OR note LIKE ? ESCAPE '\\' OR id LIKE ? ESCAPE '\\' OR COALESCE(redeemed_by_subscriber_id, '') LIKE ? ESCAPE '\\')`,
    );
    params.push(pattern, pattern, pattern, pattern, pattern);
  }

  const whereSql = clauses.length > 0 ? `WHERE ${clauses.join(" AND ")}` : "";
  const countRow = await db
    .prepare(`SELECT COUNT(*) AS total FROM sponsor_codes ${whereSql}`)
    .bind(...params)
    .first();
  const { results } = await db
    .prepare(
      `SELECT id, code_last4, duration_days, batch_label, note, status, created_at,
              redeemed_at, redeemed_by_subscriber_id, redeemed_by_device_id, revoked_at
       FROM sponsor_codes
       ${whereSql}
       ORDER BY created_at DESC, id DESC
       LIMIT ? OFFSET ?`,
    )
    .bind(...params, limit, offset)
    .all();

  const res = jsonResponse({
    ok: true,
    total: Number(countRow?.total || 0),
    limit,
    offset,
    codes: (results || []).map((row) => ({
      id: row.id,
      code_last4: row.code_last4,
      duration_days: Number(row.duration_days),
      batch_label: row.batch_label || "",
      note: row.note || "",
      status: row.status,
      created_at: Number(row.created_at || 0),
      redeemed_at: row.redeemed_at === null ? null : Number(row.redeemed_at),
      redeemed_by_subscriber_id: row.redeemed_by_subscriber_id || null,
      redeemed_by_device_id: row.redeemed_by_device_id || null,
      revoked_at: row.revoked_at === null ? null : Number(row.revoked_at),
    })),
  });
  return request.method === "HEAD" ? new Response(null, res) : res;
}

async function handleAdminRevokeCode(request, env, codeID, nowSeconds) {
  const guard = await guardAdmin(request, env, nowSeconds, ["POST"]);
  if (!guard.ok) return guard.response;
  const db = guard.db;

  const existing = await db
    .prepare("SELECT id, status, code_last4 FROM sponsor_codes WHERE id = ?")
    .bind(codeID)
    .first();
  if (!existing) {
    return jsonResponse({ ok: false, error: "激活码不存在" }, 404);
  }
  if (existing.status === "redeemed") {
    return jsonResponse({ ok: false, error: "已兑换的激活码无法作废，请直接停用对应订阅" }, 409);
  }
  if (existing.status === "unused") {
    await db
      .prepare("UPDATE sponsor_codes SET status = 'revoked', revoked_at = ? WHERE id = ? AND status = 'unused'")
      .bind(nowSeconds, codeID)
      .run();
    await writeAuditLog(db, {
      actor: guard.actor,
      action: "code_revoked",
      targetType: "code",
      targetId: codeID,
      detail: { code_last4: existing.code_last4 },
      nowSeconds,
    });
  }
  return jsonResponse({ ok: true, id: codeID, status: "revoked" });
}

async function handleAdminListSubscribers(request, env, url, nowSeconds) {
  const guard = await guardAdmin(request, env, nowSeconds, ["GET", "HEAD"]);
  if (!guard.ok) return guard.response;
  const db = guard.db;

  const status = (url.searchParams.get("status") || "all").trim();
  const q = sanitizeText(url.searchParams.get("q") || "", 80);
  const limit = parseIntParam(url.searchParams.get("limit"), 50, 1, 200);
  const offset = parseIntParam(url.searchParams.get("offset"), 0, 0, 100000);

  const clauses = [];
  const params = [];
  if (status === "active") {
    clauses.push("s.revoked = 0 AND s.expires_at > ?");
    params.push(nowSeconds);
  } else if (status === "expired") {
    clauses.push("s.revoked = 0 AND s.expires_at <= ?");
    params.push(nowSeconds);
  } else if (status === "revoked") {
    clauses.push("s.revoked = 1");
  } else if (status === "subscription" || status === "trial" || status === "legacy_grace") {
    clauses.push("s.plan_type = ?");
    params.push(status);
  }

  if (q) {
    const pattern = `%${escapeLikePattern(q)}%`;
    clauses.push(
      `(s.id LIKE ? ESCAPE '\\' OR s.note LIKE ? ESCAPE '\\' OR EXISTS (
        SELECT 1 FROM sponsor_devices d
        WHERE d.subscriber_id = s.id AND (d.device_id LIKE ? ESCAPE '\\' OR d.device_name LIKE ? ESCAPE '\\')
      ))`,
    );
    params.push(pattern, pattern, pattern, pattern);
  }

  const whereSql = clauses.length > 0 ? `WHERE ${clauses.join(" AND ")}` : "";
  const countRow = await db
    .prepare(`SELECT COUNT(*) AS total FROM sponsor_subscribers s ${whereSql}`)
    .bind(...params)
    .first();

  const { results } = await db
    .prepare(
      `SELECT s.id, s.plan_type, s.expires_at, s.max_devices_override, s.revoked, s.revoked_at,
              s.note, s.created_at, s.updated_at, s.last_redeemed_at
       FROM sponsor_subscribers s
       ${whereSql}
       ORDER BY s.updated_at DESC, s.created_at DESC
       LIMIT ? OFFSET ?`,
    )
    .bind(...params, limit, offset)
    .all();

  const configState = await loadSponsorConfig(db);
  const subRows = results || [];
  const devicesBySub = new Map();

  if (subRows.length > 0) {
    const placeholders = subRows.map(() => "?").join(",");
    const devRes = await db
      .prepare(
        `SELECT subscriber_id, device_id, device_name, os_version, app_version, bound_at, last_seen_at
         FROM sponsor_devices
         WHERE subscriber_id IN (${placeholders})
         ORDER BY last_seen_at DESC, bound_at DESC`,
      )
      .bind(...subRows.map((r) => r.id))
      .all();
    for (const dev of devRes?.results || []) {
      const list = devicesBySub.get(dev.subscriber_id) || [];
      list.push({
        device_id: dev.device_id,
        device_name: dev.device_name || "",
        os_version: dev.os_version || "",
        app_version: dev.app_version || "",
        bound_at: Number(dev.bound_at || 0),
        last_seen_at: Number(dev.last_seen_at || 0),
      });
      devicesBySub.set(dev.subscriber_id, list);
    }
  }

  const subscribers = subRows.map((row) => {
    const revoked = Number(row.revoked || 0) === 1;
    const expiresAt = Number(row.expires_at || 0);
    const maxDevicesOverride =
      row.max_devices_override === null || row.max_devices_override === undefined
        ? null
        : Number(row.max_devices_override);
    return {
      id: row.id,
      plan_type: row.plan_type,
      expires_at: expiresAt,
      status: revoked ? "revoked" : expiresAt > nowSeconds ? "active" : "expired",
      max_devices_override: maxDevicesOverride,
      max_devices: maxDevicesOverride || configState.config.default_max_devices,
      revoked,
      revoked_at: row.revoked_at === null ? null : Number(row.revoked_at),
      note: row.note || "",
      created_at: Number(row.created_at || 0),
      updated_at: Number(row.updated_at || 0),
      last_redeemed_at: row.last_redeemed_at === null ? null : Number(row.last_redeemed_at),
      devices: devicesBySub.get(row.id) || [],
    };
  });

  const res = jsonResponse({
    ok: true,
    total: Number(countRow?.total || 0),
    limit,
    offset,
    subscribers,
  });
  return request.method === "HEAD" ? new Response(null, res) : res;
}

async function handleAdminExtendSubscriber(request, env, subscriberID, nowSeconds) {
  const guard = await guardAdmin(request, env, nowSeconds, ["POST"]);
  if (!guard.ok) return guard.response;
  const db = guard.db;

  const existing = await db
    .prepare("SELECT id, expires_at, note FROM sponsor_subscribers WHERE id = ?")
    .bind(subscriberID)
    .first();
  if (!existing) {
    return jsonResponse({ ok: false, error: "订阅记录不存在" }, 404);
  }

  const bodyRes = await readJsonBody(request);
  if (!bodyRes.ok) {
    return jsonResponse({ ok: false, error: bodyRes.error }, bodyRes.status);
  }
  const body = bodyRes.value;

  let nextExpiresAt = null;
  if (body.add_days !== undefined) {
    if (typeof body.add_days !== "number" || !Number.isInteger(body.add_days) || body.add_days < 1 || body.add_days > 3650) {
      return jsonResponse({ ok: false, error: "add_days 必须是 1-3650 的整数" }, 400);
    }
    nextExpiresAt = Math.max(Number(existing.expires_at || 0), nowSeconds) + body.add_days * SECONDS_PER_DAY;
  } else if (body.expires_at !== undefined) {
    const parsed = parseUnixTimestamp(body.expires_at);
    if (!parsed) {
      return jsonResponse({ ok: false, error: "expires_at 必须是有效的 Unix 秒或 ISO 时间" }, 400);
    }
    nextExpiresAt = parsed;
  } else {
    return jsonResponse({ ok: false, error: "请提供 add_days 或 expires_at" }, 400);
  }

  const nextNote = typeof body.note === "string" ? sanitizeText(body.note, 200) : existing.note || "";
  await db
    .prepare("UPDATE sponsor_subscribers SET expires_at = ?, note = ?, updated_at = ? WHERE id = ?")
    .bind(nextExpiresAt, nextNote, nowSeconds, subscriberID)
    .run();

  await writeAuditLog(db, {
    actor: guard.actor,
    action: "subscriber_extended",
    targetType: "subscriber",
    targetId: subscriberID,
    detail: {
      previous_expires_at: Number(existing.expires_at || 0),
      expires_at: nextExpiresAt,
      add_days: body.add_days ?? null,
    },
    nowSeconds,
  });

  return jsonResponse({
    ok: true,
    id: subscriberID,
    expires_at: nextExpiresAt,
    note: nextNote,
  });
}

async function handleAdminUnbindDevice(request, env, subscriberID, nowSeconds) {
  const guard = await guardAdmin(request, env, nowSeconds, ["POST"]);
  if (!guard.ok) return guard.response;
  const db = guard.db;

  const existing = await db
    .prepare("SELECT id, max_devices_override FROM sponsor_subscribers WHERE id = ?")
    .bind(subscriberID)
    .first();
  if (!existing) {
    return jsonResponse({ ok: false, error: "订阅记录不存在" }, 404);
  }

  const bodyRes = await readJsonBody(request);
  if (!bodyRes.ok) {
    return jsonResponse({ ok: false, error: bodyRes.error }, bodyRes.status);
  }
  const body = bodyRes.value;
  const hasDeviceID = body.device_id !== undefined && body.device_id !== null && body.device_id !== "";
  const hasOverride = Object.prototype.hasOwnProperty.call(body, "max_devices_override");

  if (!hasDeviceID && !hasOverride) {
    return jsonResponse({ ok: false, error: "请提供 device_id 或 max_devices_override" }, 400);
  }

  let unboundDeviceID = null;
  if (hasDeviceID) {
    const clean = String(body.device_id).trim().toLowerCase();
    if (!DEVICE_ID_RE.test(clean)) {
      return jsonResponse({ ok: false, error: "device_id 格式无效" }, 400);
    }
    await db
      .prepare("DELETE FROM sponsor_devices WHERE subscriber_id = ? AND device_id = ?")
      .bind(subscriberID, clean)
      .run();
    unboundDeviceID = clean;
  }

  let nextOverride =
    existing.max_devices_override === null || existing.max_devices_override === undefined
      ? null
      : Number(existing.max_devices_override);

  if (hasOverride) {
    const rawOverride = body.max_devices_override;
    if (rawOverride === null || rawOverride === "") {
      nextOverride = null;
    } else if (typeof rawOverride === "number" && Number.isInteger(rawOverride) && rawOverride >= 1 && rawOverride <= 50) {
      nextOverride = rawOverride;
    } else {
      return jsonResponse({ ok: false, error: "max_devices_override 必须是 null 或 1-50 的整数" }, 400);
    }
    await db
      .prepare("UPDATE sponsor_subscribers SET max_devices_override = ?, updated_at = ? WHERE id = ?")
      .bind(nextOverride, nowSeconds, subscriberID)
      .run();
  }

  const configState = await loadSponsorConfig(db);
  const devices = await listSubscriberDevices(db, subscriberID);
  await writeAuditLog(db, {
    actor: guard.actor,
    action: "subscriber_devices_updated",
    targetType: "subscriber",
    targetId: subscriberID,
    detail: { unbound_device_id: unboundDeviceID, max_devices_override: nextOverride },
    nowSeconds,
  });

  return jsonResponse({
    ok: true,
    id: subscriberID,
    max_devices_override: nextOverride,
    max_devices: nextOverride || configState.config.default_max_devices,
    devices,
  });
}

async function handleAdminRevokeSubscriber(request, env, subscriberID, nowSeconds) {
  const guard = await guardAdmin(request, env, nowSeconds, ["POST"]);
  if (!guard.ok) return guard.response;
  const db = guard.db;

  const existing = await db
    .prepare("SELECT id, note FROM sponsor_subscribers WHERE id = ?")
    .bind(subscriberID)
    .first();
  if (!existing) {
    return jsonResponse({ ok: false, error: "订阅记录不存在" }, 404);
  }

  const bodyRes = await readJsonBody(request);
  if (!bodyRes.ok) {
    return jsonResponse({ ok: false, error: bodyRes.error }, bodyRes.status);
  }
  if (typeof bodyRes.value.revoked !== "boolean") {
    return jsonResponse({ ok: false, error: "revoked 必须是布尔值" }, 400);
  }
  const revoked = bodyRes.value.revoked;
  const nextNote = typeof bodyRes.value.note === "string" ? sanitizeText(bodyRes.value.note, 200) : existing.note || "";
  await db
    .prepare(
      `UPDATE sponsor_subscribers
       SET revoked = ?, revoked_at = ?, note = ?, updated_at = ?
       WHERE id = ?`,
    )
    .bind(revoked ? 1 : 0, revoked ? nowSeconds : null, nextNote, nowSeconds, subscriberID)
    .run();

  await writeAuditLog(db, {
    actor: guard.actor,
    action: revoked ? "subscriber_revoked" : "subscriber_restored",
    targetType: "subscriber",
    targetId: subscriberID,
    detail: { revoked },
    nowSeconds,
  });

  return jsonResponse({
    ok: true,
    id: subscriberID,
    revoked,
    revoked_at: revoked ? nowSeconds : null,
    note: nextNote,
  });
}

function safeDecodeSegment(raw) {
  try {
    return decodeURIComponent(raw);
  } catch {
    return null;
  }
}

export async function handleSponsorRequest(request, env = {}) {
  const url = new URL(request.url);
  const path = url.pathname;
  if (!path.startsWith("/v1/sponsor/") && !path.startsWith("/v1/admin/sponsor/")) {
    return null;
  }

  const nowSeconds = Math.floor(Date.now() / 1000);

  // Client routes
  if (path === "/v1/sponsor/config") return handleClientConfig(request, env, nowSeconds);
  if (path === "/v1/sponsor/redeem") return handleClientRedeem(request, env, nowSeconds);
  if (path === "/v1/sponsor/refresh") return handleClientRefresh(request, env, nowSeconds);
  if (path === "/v1/sponsor/trial/start") return handleClientTrialStart(request, env, nowSeconds);
  if (path === "/v1/sponsor/trial/legacy-grace") return handleClientLegacyGrace(request, env, nowSeconds);
  if (path === "/v1/sponsor/devices") return handleClientListDevices(request, env);
  if (path.startsWith("/v1/sponsor/devices/")) {
    const rest = path.slice("/v1/sponsor/devices/".length);
    if (rest && !rest.includes("/")) {
      const decoded = safeDecodeSegment(rest);
      if (!decoded) return jsonResponse({ ok: false, error_code: "invalid_device_id", error: "无效的设备标识" }, 400);
      return handleClientDeleteDevice(request, env, decoded);
    }
  }

  // Admin routes
  if (path === "/v1/admin/sponsor/overview") return handleAdminOverview(request, env, nowSeconds);
  if (path === "/v1/admin/sponsor/config") {
    if (request.method === "PUT") return handleAdminPutConfig(request, env, nowSeconds);
    return handleAdminGetConfig(request, env, nowSeconds);
  }
  if (path === "/v1/admin/sponsor/codes/generate") return handleAdminGenerateCodes(request, env, nowSeconds);
  if (path === "/v1/admin/sponsor/codes") return handleAdminListCodes(request, env, url, nowSeconds);
  const codeRevokeMatch = /^\/v1\/admin\/sponsor\/codes\/([^/]+)\/revoke$/.exec(path);
  if (codeRevokeMatch) {
    const decoded = safeDecodeSegment(codeRevokeMatch[1]);
    if (!decoded) return jsonResponse({ ok: false, error: "无效的激活码 ID" }, 400);
    return handleAdminRevokeCode(request, env, decoded, nowSeconds);
  }
  if (path === "/v1/admin/sponsor/subscribers") return handleAdminListSubscribers(request, env, url, nowSeconds);
  const subExtendMatch = /^\/v1\/admin\/sponsor\/subscribers\/([^/]+)\/extend$/.exec(path);
  if (subExtendMatch) {
    const decoded = safeDecodeSegment(subExtendMatch[1]);
    if (!decoded) return jsonResponse({ ok: false, error: "无效的订阅 ID" }, 400);
    return handleAdminExtendSubscriber(request, env, decoded, nowSeconds);
  }
  const subUnbindMatch = /^\/v1\/admin\/sponsor\/subscribers\/([^/]+)\/devices\/unbind$/.exec(path);
  if (subUnbindMatch) {
    const decoded = safeDecodeSegment(subUnbindMatch[1]);
    if (!decoded) return jsonResponse({ ok: false, error: "无效的订阅 ID" }, 400);
    return handleAdminUnbindDevice(request, env, decoded, nowSeconds);
  }
  const subRevokeMatch = /^\/v1\/admin\/sponsor\/subscribers\/([^/]+)\/revoke$/.exec(path);
  if (subRevokeMatch) {
    const decoded = safeDecodeSegment(subRevokeMatch[1]);
    if (!decoded) return jsonResponse({ ok: false, error: "无效的订阅 ID" }, 400);
    return handleAdminRevokeSubscriber(request, env, decoded, nowSeconds);
  }

  return jsonResponse({ ok: false, error: "接口不存在" }, 404);
}
