import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, it } from "node:test";
import worker from "./worker.js";
import {
  normalizeReleaseVersion,
  sanitizeReleaseNotes,
  validateStoreURL,
} from "./app-updates.js";

function createMemoryKV() {
  const store = new Map();
  return {
    store,
    async get(key) {
      return store.has(key) ? store.get(key) : null;
    },
    async put(key, value, options) {
      store.set(key, String(value));
      return { key, options };
    },
    async delete(key) {
      store.delete(key);
    },
  };
}

function makeRequest(path, options = {}) {
  return new Request(`https://feedback.goco.iodevo.com${path}`, options);
}

describe("app updates helpers", () => {
  it("normalizes valid release versions and rejects invalid tags", () => {
    assert.equal(normalizeReleaseVersion("v1.2.3"), "1.2.3");
    assert.equal(normalizeReleaseVersion("V2.0"), "2.0");
    assert.equal(normalizeReleaseVersion(" 1.0.1-beta.2 "), "1.0.1-beta.2");
    assert.equal(normalizeReleaseVersion("v1"), null);
    assert.equal(normalizeReleaseVersion("release-2026"), null);
    assert.equal(normalizeReleaseVersion("1.2.3.4"), null);
    assert.equal(normalizeReleaseVersion(""), null);
    assert.equal(normalizeReleaseVersion(null), null);
  });

  it("validates App Store and TestFlight URLs strictly", () => {
    assert.equal(
      validateStoreURL("https://apps.apple.com/cn/app/goco/id1234567890", "app_store"),
      "https://apps.apple.com/cn/app/goco/id1234567890",
    );
    assert.equal(
      validateStoreURL("https://itunes.apple.com/app/id1234567890", "app_store"),
      "https://itunes.apple.com/app/id1234567890",
    );
    assert.equal(
      validateStoreURL("https://testflight.apple.com/join/AbCdEfGh", "testflight"),
      "https://testflight.apple.com/join/AbCdEfGh",
    );
    assert.equal(validateStoreURL("http://apps.apple.com/app/id1", "app_store"), null);
    assert.equal(validateStoreURL("https://user:pass@apps.apple.com/app/id1", "app_store"), null);
    assert.equal(validateStoreURL("https://evil.example.com/app/id1", "app_store"), null);
    assert.equal(validateStoreURL("https://apps.apple.com/app/id1", "testflight"), null);
    assert.equal(validateStoreURL("https://testflight.apple.com/join/x", "app_store"), null);
    assert.equal(validateStoreURL("", "app_store"), null);
  });

  it("sanitizes control characters and truncates release notes", () => {
    assert.equal(sanitizeReleaseNotes("  line1\r\nline2\u0007\tEnd  "), "line1\nline2\tEnd");
    assert.equal(sanitizeReleaseNotes("   \r\n  "), null);
    const longNotes = "a".repeat(4100);
    const cleaned = sanitizeReleaseNotes(longNotes);
    assert.equal(Array.from(cleaned).length, 4000);
    assert.ok(cleaned.endsWith("…"));
  });
});

describe("GET/HEAD /v1/updates/latest", () => {
  let originalFetch;

  beforeEach(() => {
    originalFetch = globalThis.fetch;
  });

  afterEach(() => {
    globalThis.fetch = originalFetch;
  });

  it("rejects non-GET/HEAD methods including OPTIONS with 405 and no CORS headers", async () => {
    for (const method of ["POST", "PUT", "DELETE", "OPTIONS"]) {
      const res = await worker.fetch(makeRequest("/v1/updates/latest", { method }), {});
      assert.equal(res.status, 405);
      assert.equal(res.headers.get("allow"), "GET, HEAD");
      assert.equal(res.headers.get("access-control-allow-origin"), null);
      const body = await res.json();
      assert.deepEqual(body, { ok: false, error: "不支持的请求方法" });
    }
  });

  it("fetches latest release, caches in KV, supports HEAD, and omits CORS", async () => {
    const kv = createMemoryKV();
    let fetchCount = 0;
    globalThis.fetch = async (url, init) => {
      fetchCount += 1;
      assert.equal(url, "https://api.github.com/repos/devhunk/GoCo/releases/latest");
      assert.equal(init.headers.Authorization, "Bearer ghp_test_token");
      return new Response(
        JSON.stringify({
          tag_name: "v1.2.0",
          name: "GoCo 1.2.0",
          body: "新增更新检测\r\n修复若干问题",
          published_at: "2026-12-29T10:00:00Z",
          draft: false,
          prerelease: false,
        }),
        { status: 200, headers: { "content-type": "application/json" } },
      );
    };

    const env = {
      GITHUB_REPO: "devhunk/GoCo",
      GITHUB_TOKEN: "ghp_test_token",
      RATE_LIMIT_KV: kv,
      APP_STORE_URL: "https://apps.apple.com/cn/app/id123456",
      TESTFLIGHT_URL: "https://testflight.apple.com/join/demo1234",
      UPDATE_CACHE_TTL_SECONDS: "300",
    };

    const res1 = await worker.fetch(makeRequest("/v1/updates/latest"), env);
    assert.equal(res1.status, 200);
    assert.equal(res1.headers.get("x-goco-cache"), "MISS");
    assert.equal(res1.headers.get("cache-control"), "public, max-age=300");
    assert.equal(res1.headers.get("access-control-allow-origin"), null);
    const body1 = await res1.json();
    assert.equal(body1.ok, true);
    assert.equal(body1.has_release, true);
    assert.equal(body1.repository, "devhunk/GoCo");
    assert.equal(body1.version, "1.2.0");
    assert.equal(body1.tag_name, "v1.2.0");
    assert.equal(body1.title, "GoCo 1.2.0");
    assert.equal(body1.notes, "新增更新检测\n修复若干问题");
    assert.equal(body1.published_at, "2026-12-29T10:00:00Z");
    assert.equal(body1.app_store_url, "https://apps.apple.com/cn/app/id123456");
    assert.equal(body1.testflight_url, "https://testflight.apple.com/join/demo1234");
    assert.equal(fetchCount, 1);

    // KV HIT reflects updated store URLs immediately without calling GitHub again.
    const updatedEnv = {
      ...env,
      APP_STORE_URL: "https://evil.example.com/bad",
      TESTFLIGHT_URL: "https://testflight.apple.com/join/newlink",
    };
    const res2 = await worker.fetch(makeRequest("/v1/updates/latest"), updatedEnv);
    assert.equal(res2.status, 200);
    assert.equal(res2.headers.get("x-goco-cache"), "HIT");
    assert.equal(res2.headers.get("access-control-allow-origin"), null);
    const body2 = await res2.json();
    assert.equal(body2.version, "1.2.0");
    assert.equal(body2.app_store_url, null);
    assert.equal(body2.testflight_url, "https://testflight.apple.com/join/newlink");
    assert.equal(fetchCount, 1);

    const headRes = await worker.fetch(
      makeRequest("/v1/updates/latest", { method: "HEAD" }),
      updatedEnv,
    );
    assert.equal(headRes.status, 200);
    assert.equal(headRes.headers.get("x-goco-cache"), "HIT");
    assert.equal(await headRes.text(), "");
    assert.equal(fetchCount, 1);
  });

  it("refreshes expired KV cache entry", async () => {
    const kv = createMemoryKV();
    await kv.put(
      "goco:updates:latest:devhunk/GoCo",
      JSON.stringify({
        cached_at: Date.now() - 400 * 1000,
        has_release: true,
        release: {
          version: "1.0.0",
          tag_name: "v1.0.0",
          title: "Old",
          notes: "Old notes",
          published_at: "2026-12-01T00:00:00Z",
        },
      }),
    );

    globalThis.fetch = async () =>
      new Response(
        JSON.stringify({
          tag_name: "v1.3.0",
          name: "New",
          body: "Fresh notes",
          published_at: "2026-12-29T12:00:00Z",
          draft: false,
          prerelease: false,
        }),
        { status: 200 },
      );

    const res = await worker.fetch(makeRequest("/v1/updates/latest"), {
      GITHUB_REPO: "devhunk/GoCo",
      RATE_LIMIT_KV: kv,
    });
    assert.equal(res.status, 200);
    assert.equal(res.headers.get("x-goco-cache"), "MISS");
    const body = await res.json();
    assert.equal(body.version, "1.3.0");
  });

  it("retries without Authorization when GitHub token gets 401 or 403", async () => {
    for (const deniedStatus of [401, 403]) {
      const authHeaders = [];
      globalThis.fetch = async (_url, init) => {
        authHeaders.push(init.headers.Authorization ?? null);
        if (authHeaders.length === 1) {
          return new Response("denied", { status: deniedStatus });
        }
        return new Response(
          JSON.stringify({
            tag_name: "v1.1.0",
            name: "Fallback OK",
            body: "notes",
            published_at: "2026-12-29T00:00:00Z",
          }),
          { status: 200 },
        );
      };

      const res = await worker.fetch(makeRequest("/v1/updates/latest"), {
        GITHUB_REPO: "devhunk/GoCo",
        GITHUB_TOKEN: "bad-token",
      });
      assert.equal(res.status, 200);
      assert.deepEqual(authHeaders, ["Bearer bad-token", null]);
      const body = await res.json();
      assert.equal(body.version, "1.1.0");
    }
  });

  it("falls back to STALE cache on upstream failure and returns 502/503 without cache", async () => {
    const kv = createMemoryKV();
    await kv.put(
      "goco:updates:latest:devhunk/GoCo",
      JSON.stringify({
        cached_at: Date.now() - 600 * 1000,
        has_release: true,
        release: {
          version: "1.0.5",
          tag_name: "v1.0.5",
          title: "Cached",
          notes: "Still works",
          published_at: "2026-12-20T00:00:00Z",
        },
      }),
    );

    globalThis.fetch = async () => new Response("boom", { status: 500 });
    const staleRes = await worker.fetch(makeRequest("/v1/updates/latest"), {
      GITHUB_REPO: "devhunk/GoCo",
      RATE_LIMIT_KV: kv,
      TESTFLIGHT_URL: "https://testflight.apple.com/join/stale1",
    });
    assert.equal(staleRes.status, 200);
    assert.equal(staleRes.headers.get("x-goco-cache"), "STALE");
    assert.equal(staleRes.headers.get("cache-control"), "public, max-age=60");
    const staleBody = await staleRes.json();
    assert.equal(staleBody.version, "1.0.5");
    assert.equal(staleBody.testflight_url, "https://testflight.apple.com/join/stale1");

    const badGatewayRes = await worker.fetch(makeRequest("/v1/updates/latest"), {
      GITHUB_REPO: "devhunk/GoCo",
    });
    assert.equal(badGatewayRes.status, 502);
    assert.equal(badGatewayRes.headers.get("cache-control"), "no-store");

    globalThis.fetch = async () => {
      throw new Error("network down");
    };
    const unavailableRes = await worker.fetch(makeRequest("/v1/updates/latest"), {
      GITHUB_REPO: "devhunk/GoCo",
    });
    assert.equal(unavailableRes.status, 503);
    assert.equal(unavailableRes.headers.get("cache-control"), "no-store");
  });

  it("handles GitHub 404 as has_release: false and rejects draft, prerelease, or invalid tags", async () => {
    const kv = createMemoryKV();
    globalThis.fetch = async () => new Response("not found", { status: 404 });

    const res404 = await worker.fetch(makeRequest("/v1/updates/latest"), {
      GITHUB_REPO: "devhunk/GoCo",
      RATE_LIMIT_KV: kv,
      APP_STORE_URL: "https://apps.apple.com/app/id123",
    });
    assert.equal(res404.status, 200);
    assert.equal(res404.headers.get("x-goco-cache"), "MISS");
    assert.equal(res404.headers.get("cache-control"), "public, max-age=60");
    const body404 = await res404.json();
    assert.equal(body404.ok, true);
    assert.equal(body404.has_release, false);
    assert.equal(body404.version, null);
    assert.equal(body404.app_store_url, "https://apps.apple.com/app/id123");

    const invalidPayloads = [
      { tag_name: "v2.0.0", draft: true, prerelease: false },
      { tag_name: "v2.0.0-beta.1", draft: false, prerelease: true },
      { tag_name: "nightly", draft: false, prerelease: false },
    ];
    for (const payload of invalidPayloads) {
      globalThis.fetch = async () => new Response(JSON.stringify(payload), { status: 200 });
      const res = await worker.fetch(makeRequest("/v1/updates/latest"), {
        GITHUB_REPO: "devhunk/GoCo",
      });
      assert.equal(res.status, 502);
    }
  });
});
