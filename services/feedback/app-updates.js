const DEFAULT_GITHUB_REPO = "devhunk/GoCo";
const DEFAULT_CACHE_TTL_SECONDS = 300;
const MIN_CACHE_TTL_SECONDS = 60;
const MAX_CACHE_TTL_SECONDS = 3600;
const NO_RELEASE_CACHE_TTL_SECONDS = 300;
const NO_RELEASE_FRESH_TTL_SECONDS = 60;
const RELEASE_KV_EXPIRATION_TTL_SECONDS = 86400;
const STALE_RESPONSE_MAX_AGE_SECONDS = 60;
const GITHUB_REQUEST_TIMEOUT_MS = 10000;
const MAX_TITLE_LENGTH = 160;
const MAX_NOTES_LENGTH = 4000;
const UPDATE_PATH = "/v1/updates/latest";
const CACHE_KEY_PREFIX = "goco:updates:latest:";
const SEMVER_PATTERN = /^\d+\.\d+(?:\.\d+)?(?:-[0-9A-Za-z.-]+)?$/;

const STORE_ALLOWED_HOSTS = Object.freeze({
  app_store: Object.freeze(["apps.apple.com", "itunes.apple.com"]),
  testflight: Object.freeze(["testflight.apple.com"]),
});

function getRepo(env) {
  const value = typeof env?.GITHUB_REPO === "string" ? env.GITHUB_REPO.trim() : "";
  return value || DEFAULT_GITHUB_REPO;
}

function getSecret(value) {
  return typeof value === "string" ? value.trim() : "";
}

function getCacheTtlSeconds(env) {
  const raw = env?.UPDATE_CACHE_TTL_SECONDS;
  if (raw === undefined || raw === null || raw === "") {
    return DEFAULT_CACHE_TTL_SECONDS;
  }
  const parsed = Number.parseInt(String(raw).trim(), 10);
  if (!Number.isFinite(parsed)) {
    return DEFAULT_CACHE_TTL_SECONDS;
  }
  return Math.min(MAX_CACHE_TTL_SECONDS, Math.max(MIN_CACHE_TTL_SECONDS, parsed));
}

function truncateChars(value, maxChars) {
  const chars = Array.from(value);
  if (chars.length <= maxChars) return value;
  if (maxChars <= 1) return chars.slice(0, maxChars).join("");
  return `${chars.slice(0, maxChars - 1).join("")}…`;
}

function sanitizeTitle(value) {
  if (typeof value !== "string") return null;
  const cleaned = value.replace(/[\u0000-\u001F\u007F]/g, " ").replace(/\s+/g, " ").trim();
  if (!cleaned) return null;
  return truncateChars(cleaned, MAX_TITLE_LENGTH);
}

export function normalizeReleaseVersion(tagName) {
  if (typeof tagName !== "string") return null;
  const trimmed = tagName.trim();
  if (!trimmed) return null;
  const normalized = trimmed.replace(/^[vV]/, "");
  if (!SEMVER_PATTERN.test(normalized)) return null;
  return normalized;
}

export function validateStoreURL(raw, kind) {
  const allowedHosts = STORE_ALLOWED_HOSTS[kind];
  if (!allowedHosts || typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;
  let parsed;
  try {
    parsed = new URL(trimmed);
  } catch {
    return null;
  }
  if (parsed.protocol !== "https:") return null;
  if (parsed.username || parsed.password) return null;
  const hostname = parsed.hostname.toLowerCase();
  if (!allowedHosts.includes(hostname)) return null;
  return parsed.toString();
}

export function sanitizeReleaseNotes(raw) {
  if (typeof raw !== "string") return null;
  const normalized = raw
    .replace(/\r\n?/g, "\n")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "")
    .trim();
  if (!normalized) return null;
  return truncateChars(normalized, MAX_NOTES_LENGTH);
}

function buildUpdateResponse({
  repo,
  hasRelease,
  release,
  env,
  checkedAtIso,
  cacheControl,
  cacheStatus,
  isHead,
}) {
  const payload = {
    ok: true,
    has_release: hasRelease,
    repository: repo,
    version: hasRelease && release ? release.version : null,
    tag_name: hasRelease && release ? release.tag_name : null,
    title: hasRelease && release ? release.title : null,
    notes: hasRelease && release ? release.notes : null,
    published_at: hasRelease && release ? release.published_at : null,
    app_store_url: validateStoreURL(env?.APP_STORE_URL, "app_store"),
    testflight_url: validateStoreURL(env?.TESTFLIGHT_URL, "testflight"),
    checked_at: checkedAtIso,
  };
  const headers = {
    "content-type": "application/json; charset=utf-8",
    "cache-control": cacheControl,
    "x-goco-cache": cacheStatus,
  };
  const response = new Response(JSON.stringify(payload), { status: 200, headers });
  return isHead ? new Response(null, response) : response;
}

function errorResponse(status, isHead) {
  const response = new Response(
    JSON.stringify({ ok: false, error: "更新服务暂时不可用，请稍后再试" }),
    {
      status,
      headers: {
        "content-type": "application/json; charset=utf-8",
        "cache-control": "no-store",
      },
    },
  );
  return isHead ? new Response(null, response) : response;
}

function parseCachedEntry(raw) {
  if (!raw || typeof raw !== "string") return null;
  try {
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object") return null;
    if (typeof parsed.cached_at !== "number" || !Number.isFinite(parsed.cached_at)) {
      return null;
    }
    if (typeof parsed.has_release !== "boolean") return null;
    if (parsed.has_release) {
      const release = parsed.release;
      if (
        !release ||
        typeof release !== "object" ||
        typeof release.version !== "string" ||
        !normalizeReleaseVersion(release.version) ||
        typeof release.tag_name !== "string"
      ) {
        return null;
      }
      return {
        cached_at: parsed.cached_at,
        has_release: true,
        release: {
          version: release.version,
          tag_name: release.tag_name,
          title: typeof release.title === "string" ? release.title : null,
          notes: typeof release.notes === "string" ? release.notes : null,
          published_at: typeof release.published_at === "string" ? release.published_at : null,
        },
      };
    }
    return {
      cached_at: parsed.cached_at,
      has_release: false,
      release: null,
    };
  } catch {
    return null;
  }
}

async function readCache(kv, cacheKey) {
  if (!kv || typeof kv.get !== "function") return null;
  try {
    return parseCachedEntry(await kv.get(cacheKey));
  } catch {
    return null;
  }
}

async function writeCache(kv, cacheKey, entry, expirationTtl) {
  if (!kv || typeof kv.put !== "function") return;
  try {
    await kv.put(cacheKey, JSON.stringify(entry), { expirationTtl });
  } catch {
    // Best effort cache write; keep serving the response.
  }
}

async function fetchGitHubLatestRelease(repo, githubToken) {
  const apiUrl = `https://api.github.com/repos/${repo}/releases/latest`;
  const buildHeaders = (withAuth) => {
    const headers = {
      Accept: "application/vnd.github+json",
      "X-GitHub-Api-Version": "2022-11-28",
      "User-Agent": "GoCo-Feedback-Worker/1.0",
    };
    if (withAuth && githubToken) {
      headers.Authorization = `Bearer ${githubToken}`;
    }
    return headers;
  };

  let response;
  try {
    response = await fetch(apiUrl, {
      method: "GET",
      headers: buildHeaders(Boolean(githubToken)),
      signal: AbortSignal.timeout(GITHUB_REQUEST_TIMEOUT_MS),
    });
  } catch {
    return { kind: "network_error" };
  }

  if (githubToken && (response.status === 401 || response.status === 403)) {
    try {
      await response.body?.cancel();
    } catch {
      // ignore body cancellation errors
    }
    try {
      response = await fetch(apiUrl, {
        method: "GET",
        headers: buildHeaders(false),
        signal: AbortSignal.timeout(GITHUB_REQUEST_TIMEOUT_MS),
      });
    } catch {
      return { kind: "network_error" };
    }
  }

  if (response.status === 404) {
    return { kind: "no_release" };
  }

  if (!response.ok) {
    return { kind: "upstream_error" };
  }

  let data;
  try {
    data = await response.json();
  } catch {
    return { kind: "upstream_error" };
  }

  if (!data || typeof data !== "object") {
    return { kind: "upstream_error" };
  }
  if (data.draft === true || data.prerelease === true) {
    return { kind: "upstream_error" };
  }

  const tagName = typeof data.tag_name === "string" ? data.tag_name.trim() : "";
  const version = normalizeReleaseVersion(tagName);
  if (!version) {
    return { kind: "upstream_error" };
  }

  const publishedAt = typeof data.published_at === "string" && data.published_at.trim()
    ? data.published_at.trim()
    : null;

  return {
    kind: "release",
    release: {
      version,
      tag_name: tagName,
      title: sanitizeTitle(data.name) ?? tagName,
      notes: sanitizeReleaseNotes(data.body),
      published_at: publishedAt,
    },
  };
}

export async function handleAppUpdateRequest(request, env = {}) {
  const url = new URL(request.url);
  if (url.pathname !== UPDATE_PATH) {
    return null;
  }

  const isHead = request.method === "HEAD";
  if (request.method !== "GET" && !isHead) {
    return new Response(
      JSON.stringify({ ok: false, error: "不支持的请求方法" }),
      {
        status: 405,
        headers: {
          "content-type": "application/json; charset=utf-8",
          "cache-control": "no-store",
          allow: "GET, HEAD",
        },
      },
    );
  }

  const repo = getRepo(env);
  const ttlSeconds = getCacheTtlSeconds(env);
  const cacheKey = `${CACHE_KEY_PREFIX}${repo}`;
  const kv = env?.RATE_LIMIT_KV;
  const nowMs = Date.now();
  const checkedAtIso = new Date(nowMs).toISOString();

  const cached = await readCache(kv, cacheKey);
  if (cached) {
    const freshTtlSeconds = cached.has_release ? ttlSeconds : NO_RELEASE_FRESH_TTL_SECONDS;
    const freshTtlMs = freshTtlSeconds * 1000;
    const elapsedMs = nowMs - cached.cached_at;
    if (elapsedMs >= 0 && elapsedMs < freshTtlMs) {
      const remainingSeconds = Math.max(1, Math.ceil((freshTtlMs - elapsedMs) / 1000));
      return buildUpdateResponse({
        repo,
        hasRelease: cached.has_release,
        release: cached.release,
        env,
        checkedAtIso: new Date(cached.cached_at).toISOString(),
        cacheControl: `public, max-age=${remainingSeconds}`,
        cacheStatus: "HIT",
        isHead,
      });
    }
  }

  const githubToken = getSecret(env?.GITHUB_TOKEN);
  const fetched = await fetchGitHubLatestRelease(repo, githubToken);

  if (fetched.kind === "no_release") {
    const entry = {
      cached_at: nowMs,
      has_release: false,
      release: null,
    };
    await writeCache(kv, cacheKey, entry, NO_RELEASE_CACHE_TTL_SECONDS);
    return buildUpdateResponse({
      repo,
      hasRelease: false,
      release: null,
      env,
      checkedAtIso,
      cacheControl: `public, max-age=${NO_RELEASE_FRESH_TTL_SECONDS}`,
      cacheStatus: "MISS",
      isHead,
    });
  }

  if (fetched.kind === "release") {
    const entry = {
      cached_at: nowMs,
      has_release: true,
      release: fetched.release,
    };
    await writeCache(kv, cacheKey, entry, RELEASE_KV_EXPIRATION_TTL_SECONDS);
    return buildUpdateResponse({
      repo,
      hasRelease: true,
      release: fetched.release,
      env,
      checkedAtIso,
      cacheControl: `public, max-age=${ttlSeconds}`,
      cacheStatus: "MISS",
      isHead,
    });
  }

  if (cached) {
    return buildUpdateResponse({
      repo,
      hasRelease: cached.has_release,
      release: cached.release,
      env,
      checkedAtIso: new Date(cached.cached_at).toISOString(),
      cacheControl: `public, max-age=${STALE_RESPONSE_MAX_AGE_SECONDS}`,
      cacheStatus: "STALE",
      isHead,
    });
  }

  return errorResponse(fetched.kind === "network_error" ? 503 : 502, isHead);
}
