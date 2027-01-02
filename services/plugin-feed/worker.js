const UPSTREAM_URL = "https://coda-plugins-bot.2849846457.workers.dev/index.json";
const DEFAULT_PUBLIC_BASE_URL = "https://plugins.iodevo.com";

const MAX_REDIRECT_HOPS = 5;
const MAX_PACKAGE_BYTES = 20 * 1024 * 1024;
const PLUGIN_ID_RE = /^[A-Za-z0-9._-]{1,128}$/;
const SHA256_RE = /^[0-9a-f]{64}$/i;
const REDIRECT_STATUSES = new Set([301, 302, 303, 307, 308]);

export const DEFAULT_ALLOWED_UPSTREAM_HOSTS = Object.freeze([
  "raw.githubusercontent.com",
  "github.com",
  "objects.githubusercontent.com",
  "release-assets.githubusercontent.com",
  "codeload.github.com",
]);

const SPONSOR_CONFIG_KV_KEY = "goco:sponsor:config";
const SPONSOR_CONFIG_CACHE_MS = 30 * 1000;
const HEX_64_RE = /^[0-9a-f]{64}$/i;
const ED25519_SPKI_PREFIX = new Uint8Array([
  0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00,
]);
const VALID_PLANS = new Set(["subscription", "trial", "legacy_grace"]);
const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();
const sponsorConfigCacheByKv = new WeakMap();
const sponsorPubKeyCache = new Map();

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
    for (let i = 0; i < binary.length; i += 1) out[i] = binary.charCodeAt(i);
    return out;
  } catch {
    return null;
  }
}

function bytesToBase64Url(bytes) {
  const arr = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  let binary = "";
  for (let i = 0; i < arr.length; i += 1) binary += String.fromCharCode(arr[i]);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function base64UrlToBytes(input) {
  if (typeof input !== "string" || !input || !/^[A-Za-z0-9_-]+$/.test(input)) return null;
  if (input.length % 4 === 1) return null;
  const padded = input.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (input.length % 4)) % 4);
  try {
    const binary = atob(padded);
    const out = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i += 1) out[i] = binary.charCodeAt(i);
    if (bytesToBase64Url(out) !== input) return null;
    return out;
  } catch {
    return null;
  }
}

function hexToBytes(hex) {
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i += 1) {
    out[i] = Number.parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

function concatBytes(prefix, body) {
  const out = new Uint8Array(prefix.length + body.length);
  out.set(prefix, 0);
  out.set(body, prefix.length);
  return out;
}

async function importSponsorPublicKeyCached(rawKey) {
  const trimmed = typeof rawKey === "string" ? rawKey.trim() : "";
  if (!trimmed) return null;
  if (sponsorPubKeyCache.has(trimmed)) return sponsorPubKeyCache.get(trimmed);

  let spkiBytes = null;
  if (trimmed.includes("BEGIN PUBLIC KEY")) {
    const inner = trimmed
      .replace(/-----BEGIN PUBLIC KEY-----/g, "")
      .replace(/-----END PUBLIC KEY-----/g, "")
      .replace(/\\n/g, "");
    spkiBytes = decodeBase64Flexible(inner);
  } else if (HEX_64_RE.test(trimmed)) {
    spkiBytes = concatBytes(ED25519_SPKI_PREFIX, hexToBytes(trimmed));
  } else {
    const decoded = decodeBase64Flexible(trimmed);
    if (!decoded) return null;
    if (decoded.length === 32) spkiBytes = concatBytes(ED25519_SPKI_PREFIX, decoded);
    else if (decoded.length === 44) spkiBytes = decoded;
  }
  if (!spkiBytes) return null;

  try {
    const key = await crypto.subtle.importKey("spki", spkiBytes, { name: "Ed25519" }, false, ["verify"]);
    sponsorPubKeyCache.set(trimmed, key);
    return key;
  } catch {
    return null;
  }
}

async function shouldEnforceSponsorAuth(env) {
  const kv = env?.SPONSOR_CONFIG_KV;
  const fallback = String(env?.REQUIRE_SPONSOR_TOKEN || "").trim().toLowerCase() === "true";
  if (!kv || typeof kv.get !== "function") return fallback;

  const nowMs = Date.now();
  const cached = sponsorConfigCacheByKv.get(kv);
  if (cached && cached.expiresAt > nowMs) {
    return cached.enforced;
  }

  let enforced = fallback;
  try {
    const raw = await kv.get(SPONSOR_CONFIG_KV_KEY);
    if (raw) {
      const parsed = JSON.parse(raw);
      const cfg = parsed && typeof parsed.config === "object" ? parsed.config : parsed;
      if (cfg && typeof cfg === "object") {
        enforced =
          cfg.plugin_feed_require_token === true &&
          cfg.gate_enabled === true &&
          cfg.gate_plugins_enabled === true;
      }
    }
  } catch {
    enforced = fallback;
  }

  sponsorConfigCacheByKv.set(kv, { enforced, expiresAt: nowMs + SPONSOR_CONFIG_CACHE_MS });
  return enforced;
}

async function verifyLeaseRequest(request, env) {
  const keys = (
    await Promise.all([
      importSponsorPublicKeyCached(env?.SPONSOR_ED25519_PUBLIC_KEY),
      importSponsorPublicKeyCached(env?.SPONSOR_ED25519_PUBLIC_KEY_PREV),
    ])
  ).filter(Boolean);
  if (keys.length === 0) {
    return { ok: false, status: 503, error: "sponsor verification unconfigured" };
  }

  const authHeader = request.headers.get("Authorization") || "";
  const match = /^Bearer\s+(\S+)$/i.exec(authHeader.trim());
  if (!match) {
    return { ok: false, status: 401, error: "sponsor token required" };
  }
  const token = match[1];
  const parts = token.split(".");
  if (parts.length !== 2 || !parts[0] || !parts[1]) {
    return { ok: false, status: 401, error: "invalid sponsor token" };
  }
  const [payloadB64, sigB64] = parts;
  const sigBytes = base64UrlToBytes(sigB64);
  const payloadBytes = base64UrlToBytes(payloadB64);
  if (!sigBytes || sigBytes.length !== 64 || !payloadBytes) {
    return { ok: false, status: 401, error: "invalid sponsor token" };
  }

  const signedData = textEncoder.encode(payloadB64);
  let valid = false;
  for (const key of keys) {
    try {
      if (await crypto.subtle.verify({ name: "Ed25519" }, key, sigBytes, signedData)) {
        valid = true;
        break;
      }
    } catch {
      // try next key
    }
  }
  if (!valid) {
    return { ok: false, status: 401, error: "invalid sponsor token signature" };
  }

  let payload;
  try {
    payload = JSON.parse(textDecoder.decode(payloadBytes));
  } catch {
    return { ok: false, status: 401, error: "invalid sponsor token payload" };
  }

  if (
    !payload ||
    typeof payload !== "object" ||
    payload.ver !== 1 ||
    payload.kind !== "lease" ||
    typeof payload.sub !== "string" ||
    !payload.sub ||
    typeof payload.dev !== "string" ||
    !HEX_64_RE.test(payload.dev) ||
    !VALID_PLANS.has(payload.plan) ||
    typeof payload.iat !== "number" ||
    typeof payload.exp !== "number" ||
    typeof payload.lease_exp !== "number"
  ) {
    return { ok: false, status: 401, error: "invalid sponsor token claims" };
  }

  const nowSeconds = Math.floor(Date.now() / 1000);
  if (payload.exp <= nowSeconds || payload.lease_exp <= nowSeconds) {
    return { ok: false, status: 403, error: "sponsor token expired" };
  }

  return { ok: true, payload };
}

function withPrivateNoStore(response) {
  const headers = new Headers(response.headers);
  headers.set("cache-control", "private, no-store");
  headers.set("vary", "Authorization");
  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers,
  });
}

function isProtectedFeedPath(pathname) {
  return (
    pathname === "/index.json" ||
    pathname === "/mirror/index.json" ||
    pathname === "/custom/index.json" ||
    pathname === "/raw/index.json" ||
    pathname.startsWith("/pkg/")
  );
}

const PERSONAL_INDEX = {
  name: "GoCo插件源",
  plugins: [],
};

function getPublicBaseURL(env) {
  const raw = typeof env?.PUBLIC_BASE_URL === "string" ? env.PUBLIC_BASE_URL.trim() : "";
  const candidate = raw || DEFAULT_PUBLIC_BASE_URL;
  return candidate.replace(/\/+$/, "");
}

function normalizeHost(hostname) {
  return String(hostname || "").trim().toLowerCase().replace(/\.+$/, "");
}

function isDisallowedHost(host) {
  if (!host) return true;
  if (host === "localhost" || host.endsWith(".localhost") || host.endsWith(".local")) {
    return true;
  }
  // Reject IPv6 literals (URL.hostname wraps them in brackets or contains ':')
  if (host.startsWith("[") || host.includes(":")) {
    return true;
  }
  // Reject IPv4 literals (dotted quad and numeric/hex/octal single- or multi-label forms)
  if (/^(?:\d+|0x[0-9a-f]+)(?:\.(?:\d+|0x[0-9a-f]+))*$/i.test(host)) {
    return true;
  }
  return false;
}

function getAllowedUpstreamHosts(env) {
  const allowed = new Set(DEFAULT_ALLOWED_UPSTREAM_HOSTS);
  const extra = env?.ALLOWED_UPSTREAM_HOSTS;
  const items = Array.isArray(extra)
    ? extra
    : typeof extra === "string"
      ? extra.split(",")
      : [];
  for (const raw of items) {
    const host = normalizeHost(raw);
    if (!isDisallowedHost(host)) {
      allowed.add(host);
    }
  }
  return allowed;
}

function json(value, status = 200, cacheControl = "no-store") {
  return new Response(JSON.stringify(value, null, 2) + "\n", {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": cacheControl,
      "access-control-allow-origin": "*",
    },
  });
}

function bytesToHex(buffer) {
  const bytes = new Uint8Array(buffer);
  let out = "";
  for (let i = 0; i < bytes.length; i += 1) {
    out += bytes[i].toString(16).padStart(2, "0");
  }
  return out;
}

function parseSafeHttpsUrl(value) {
  if (typeof value !== "string" || !value.trim()) return null;
  let parsed;
  try {
    parsed = new URL(value.trim());
  } catch {
    return null;
  }
  if (parsed.protocol !== "https:") return null;
  if (parsed.username || parsed.password) return null;
  if (parsed.port !== "" && parsed.port !== "443") return null;
  const host = normalizeHost(parsed.hostname);
  if (isDisallowedHost(host)) return null;
  return { parsed, host };
}

export function isSafeHttpsUrl(value) {
  return parseSafeHttpsUrl(value) !== null;
}

export function isAllowedUpstreamPackageUrl(value, env = {}) {
  const result = parseSafeHttpsUrl(value);
  if (!result) return false;
  return getAllowedUpstreamHosts(env).has(result.host);
}

export function proxyPackageUrl(publicBase, plugin, env = {}) {
  if (!plugin || typeof plugin.id !== "string" || !PLUGIN_ID_RE.test(plugin.id.trim())) {
    return plugin?.url;
  }
  if (!isAllowedUpstreamPackageUrl(plugin.url, env)) return plugin.url;
  const base = String(publicBase || DEFAULT_PUBLIC_BASE_URL).replace(/\/+$/, "");
  const encodedID = encodeURIComponent(plugin.id.trim());
  const version = typeof plugin.version === "string" ? plugin.version.trim() : "";
  if (version) {
    return `${base}/pkg/${encodedID}/${encodeURIComponent(version)}.codaplugin`;
  }
  return `${base}/pkg/${encodedID}.codaplugin`;
}

export function rewritePlugins(plugins, publicBase, env = {}) {
  if (!Array.isArray(plugins)) return [];
  return plugins.map((plugin) => {
    if (!plugin || typeof plugin !== "object") return plugin;
    return {
      ...plugin,
      url: proxyPackageUrl(publicBase, plugin, env),
    };
  });
}

export function parsePackagePath(pathname) {
  if (!pathname.startsWith("/pkg/")) return null;
  const rest = pathname.slice("/pkg/".length);
  const segments = rest.split("/");
  if (segments.length === 1) {
    const file = segments[0];
    if (!file.endsWith(".codaplugin")) return null;
    const rawID = file.slice(0, -".codaplugin".length);
    if (!rawID) return null;
    try {
      const id = decodeURIComponent(rawID).trim();
      if (!id) return null;
      return { id, version: null };
    } catch {
      return { error: "invalid_encoding" };
    }
  }
  if (segments.length === 2) {
    const [rawID, file] = segments;
    if (!rawID || !file.endsWith(".codaplugin")) return null;
    const rawVersion = file.slice(0, -".codaplugin".length);
    if (!rawVersion) return null;
    try {
      const id = decodeURIComponent(rawID).trim();
      const version = decodeURIComponent(rawVersion).trim();
      if (!id || !version) return null;
      return { id, version };
    } catch {
      return { error: "invalid_encoding" };
    }
  }
  return null;
}

async function cancelBodySafely(response) {
  if (response?.body) {
    try {
      await response.body.cancel();
    } catch {
      // ignore cancel errors
    }
  }
}

async function readResponseWithLimit(response, maxBytes = MAX_PACKAGE_BYTES) {
  const contentLengthHeader = response.headers.get("content-length");
  if (contentLengthHeader !== null && /^\d+$/.test(contentLengthHeader.trim())) {
    const declared = Number.parseInt(contentLengthHeader.trim(), 10);
    if (declared > maxBytes) {
      await cancelBodySafely(response);
      return { ok: false, reason: "too_large" };
    }
  }

  if (!response.body) {
    return { ok: true, bytes: new Uint8Array(0) };
  }

  const reader = response.body.getReader();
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

async function fetchPackageWithRedirects(initialUrl, method, env) {
  let currentUrl = initialUrl.trim();
  for (let hop = 0; hop <= MAX_REDIRECT_HOPS; hop += 1) {
    if (!isAllowedUpstreamPackageUrl(currentUrl, env)) {
      return { ok: false, error: "upstream url not allowed" };
    }

    let response;
    try {
      response = await fetch(currentUrl, {
        method,
        redirect: "manual",
        cf: { cacheTtl: 3600, cacheEverything: true },
        headers: {
          "user-agent": "GoCo-Plugin-Feed/1.0",
        },
      });
    } catch {
      return { ok: false, error: "upstream download failed" };
    }

    if (REDIRECT_STATUSES.has(response.status)) {
      await cancelBodySafely(response);
      if (hop >= MAX_REDIRECT_HOPS) {
        return { ok: false, error: "too many upstream redirects" };
      }
      const location = response.headers.get("location");
      if (!location) {
        return { ok: false, error: "invalid upstream redirect" };
      }
      let nextUrl;
      try {
        nextUrl = new URL(location, currentUrl).toString();
      } catch {
        return { ok: false, error: "invalid upstream redirect" };
      }
      if (!isAllowedUpstreamPackageUrl(nextUrl, env)) {
        return { ok: false, error: "upstream redirect target not allowed" };
      }
      currentUrl = nextUrl;
      continue;
    }

    if (response.url && !isAllowedUpstreamPackageUrl(response.url, env)) {
      await cancelBodySafely(response);
      return { ok: false, error: "upstream redirect target not allowed" };
    }

    return { ok: true, response };
  }

  return { ok: false, error: "too many upstream redirects" };
}

async function upstreamIndex() {
  const response = await fetch(UPSTREAM_URL, {
    cf: { cacheTtl: 300, cacheEverything: true },
  });
  if (!response.ok) throw new Error(`upstream HTTP ${response.status}`);
  const document = await response.json();
  if (!Array.isArray(document.plugins)) throw new Error("upstream plugins is not an array");
  return document;
}

async function handlePackageProxy(request, pathname, env) {
  const parsed = parsePackagePath(pathname);
  if (!parsed) return json({ error: "not found" }, 404, "no-store");
  if (parsed.error === "invalid_encoding") {
    return json({ error: "invalid package path encoding" }, 400, "no-store");
  }
  if (!PLUGIN_ID_RE.test(parsed.id)) {
    return json({ error: "invalid plugin id" }, 400, "no-store");
  }

  let upstreamPlugins = [];
  try {
    const doc = await upstreamIndex();
    upstreamPlugins = doc.plugins;
  } catch {
    return json({ error: "failed to load plugin index" }, 502, "no-store");
  }

  const allPlugins = [...PERSONAL_INDEX.plugins, ...upstreamPlugins];
  const entry = allPlugins.find((item) => item && typeof item.id === "string" && item.id.trim() === parsed.id);
  if (!entry) {
    return json({ error: "plugin not found" }, 404, "no-store");
  }

  const entryID = typeof entry.id === "string" ? entry.id.trim() : "";
  if (!PLUGIN_ID_RE.test(entryID)) {
    return json({ error: "invalid plugin id" }, 502, "no-store");
  }

  if (!isAllowedUpstreamPackageUrl(entry.url, env)) {
    return json({ error: "plugin upstream url not allowed" }, 404, "no-store");
  }

  let expectedSha256 = null;
  if (entry.sha256 !== undefined && entry.sha256 !== null && entry.sha256 !== "") {
    if (typeof entry.sha256 !== "string" || !SHA256_RE.test(entry.sha256.trim())) {
      return json({ error: "invalid plugin digest metadata" }, 502, "no-store");
    }
    expectedSha256 = entry.sha256.trim().toLowerCase();
  }

  const entryVersion = typeof entry.version === "string" ? entry.version.trim() : "";
  if (parsed.version !== null && parsed.version !== entryVersion) {
    return json({ error: "plugin version outdated, please refresh index" }, 404, "no-store");
  }

  const isHead = request.method === "HEAD";
  const fetchResult = await fetchPackageWithRedirects(
    entry.url,
    isHead ? "HEAD" : "GET",
    env,
  );
  if (!fetchResult.ok) {
    return json({ error: fetchResult.error }, 502, "no-store");
  }
  const upstreamResponse = fetchResult.response;

  if (!upstreamResponse.ok) {
    await cancelBodySafely(upstreamResponse);
    return json({ error: `upstream HTTP ${upstreamResponse.status}` }, 502, "no-store");
  }

  const declaredLength = upstreamResponse.headers.get("content-length");
  if (declaredLength !== null && /^\d+$/.test(declaredLength.trim())) {
    const parsedLength = Number.parseInt(declaredLength.trim(), 10);
    if (parsedLength > MAX_PACKAGE_BYTES) {
      await cancelBodySafely(upstreamResponse);
      return json({ error: "upstream package exceeds maximum size" }, 502, "no-store");
    }
  }

  const headers = new Headers();
  headers.set("content-type", "application/octet-stream");
  headers.set("content-disposition", `attachment; filename="${entryID}.codaplugin"`);
  headers.set("x-content-type-options", "nosniff");
  headers.set("content-security-policy", "default-src 'none'; sandbox");
  headers.set("access-control-allow-origin", "*");
  headers.set("x-goco-plugin-id", entryID);
  headers.set(
    "cache-control",
    parsed.version !== null ? "public, max-age=604800, immutable" : "public, max-age=3600",
  );

  if (expectedSha256) {
    headers.set("etag", `"${expectedSha256}"`);
  } else {
    const upstreamEtag = upstreamResponse.headers.get("etag");
    if (upstreamEtag && !/[\r\n]/.test(upstreamEtag)) {
      headers.set("etag", upstreamEtag);
    }
  }

  if (isHead) {
    if (declaredLength !== null && /^\d+$/.test(declaredLength.trim())) {
      headers.set("content-length", declaredLength.trim());
    }
    return new Response(null, { status: 200, headers });
  }

  const bodyResult = await readResponseWithLimit(upstreamResponse, MAX_PACKAGE_BYTES);
  if (!bodyResult.ok) {
    return json({ error: "upstream package exceeds maximum size" }, 502, "no-store");
  }

  const pkgBytes = bodyResult.bytes;
  if (expectedSha256) {
    const actualSha256 = bytesToHex(await crypto.subtle.digest("SHA-256", pkgBytes));
    if (actualSha256 !== expectedSha256) {
      return json({ error: "plugin digest mismatch" }, 502, "no-store");
    }
  }

  headers.set("content-length", String(pkgBytes.byteLength));
  return new Response(pkgBytes, { status: 200, headers });
}

export default {
  async fetch(request, env = {}) {
    const url = new URL(request.url);
    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method Not Allowed", { status: 405 });
    }

    const publicBase = getPublicBaseURL(env);
    const protectedPath = isProtectedFeedPath(url.pathname);
    let authEnforced = false;

    if (protectedPath) {
      authEnforced = await shouldEnforceSponsorAuth(env);
      if (authEnforced) {
        const authResult = await verifyLeaseRequest(request, env);
        if (!authResult.ok) {
          return withPrivateNoStore(json({ error: authResult.error }, authResult.status, "private, no-store"));
        }
      }
    }

    const finalize = (res) => (authEnforced ? withPrivateNoStore(res) : res);

    if (url.pathname.startsWith("/pkg/")) {
      return finalize(await handlePackageProxy(request, url.pathname, env));
    }

    if (url.pathname === "/index.json" || url.pathname === "/mirror/index.json") {
      try {
        const document = await upstreamIndex();
        const response = json(
          {
            name: "GoCo插件源",
            plugins: rewritePlugins(document.plugins, publicBase, env),
          },
          200,
          authEnforced ? "private, no-store" : "public, max-age=300",
        );
        return finalize(request.method === "HEAD" ? new Response(null, response) : response);
      } catch {
        return finalize(json({ error: "failed to load plugin index" }, 502, "no-store"));
      }
    }

    if (url.pathname === "/raw/index.json") {
      try {
        const document = await upstreamIndex();
        const response = json(
          {
            name: "GoCo插件源",
            plugins: document.plugins,
          },
          200,
          authEnforced ? "private, no-store" : "public, max-age=300",
        );
        return finalize(request.method === "HEAD" ? new Response(null, response) : response);
      } catch {
        return finalize(json({ error: "failed to load plugin index" }, 502, "no-store"));
      }
    }

    if (url.pathname === "/custom/index.json") {
      const response = json(
        {
          name: PERSONAL_INDEX.name,
          plugins: rewritePlugins(PERSONAL_INDEX.plugins, publicBase, env),
        },
        200,
        authEnforced ? "private, no-store" : "public, max-age=60",
      );
      return finalize(request.method === "HEAD" ? new Response(null, response) : response);
    }

    if (url.pathname === "/health") {
      const res = json({ ok: true }, 200, "no-store");
      return request.method === "HEAD" ? new Response(null, res) : res;
    }

    return json(
      {
        name: "GoCo 插件源",
        endpoints: [
          "/index.json",
          "/mirror/index.json",
          "/raw/index.json",
          "/custom/index.json",
          "/pkg/:id/:version.codaplugin",
          "/pkg/:id.codaplugin",
        ],
      },
      200,
      "public, max-age=60",
    );
  },
};
