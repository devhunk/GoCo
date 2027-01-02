import assert from "node:assert/strict";
import { afterEach, describe, it } from "node:test";
import worker, {
  isAllowedUpstreamPackageUrl,
  isSafeHttpsUrl,
  parsePackagePath,
  proxyPackageUrl,
  rewritePlugins,
} from "./worker.js";

const originalFetch = globalThis.fetch;

const SAMPLE_PKG_BYTES = new Uint8Array([0x50, 0x4b, 0x03, 0x04, 0x01, 0x02]);
const SAMPLE_PKG_SHA256 = Array.from(
  new Uint8Array(await crypto.subtle.digest("SHA-256", SAMPLE_PKG_BYTES)),
)
  .map((b) => b.toString(16).padStart(2, "0"))
  .join("");
const OTHER_SHA256 = "0".repeat(64);
const INDEX_URL = "https://coda-plugins-bot.2849846457.workers.dev/index.json";

const SAMPLE_INDEX = {
  name: "upstream",
  plugins: [
    {
      id: "demo-plugin",
      name: "Demo",
      version: "1.2.3",
      description: "desc",
      author: "tester",
      url: "https://raw.githubusercontent.com/example/repo/main/demo-plugin.codaplugin",
      sha256: SAMPLE_PKG_SHA256,
      channel: "stable",
      tag: "正式版",
    },
    {
      id: "no-ver-plugin",
      name: "NoVersion",
      version: "",
      url: "https://raw.githubusercontent.com/example/repo/main/nover.codaplugin",
      sha256: OTHER_SHA256,
    },
  ],
};

function mockFetch(handlers) {
  globalThis.fetch = async (input, init) => {
    const url = typeof input === "string" ? input : input.url;
    for (const [match, fn] of handlers) {
      if (url === match) {
        return fn(url, init);
      }
    }
    throw new Error(`Unexpected fetch URL: ${url}`);
  };
}

function makeIndexResponse(doc = SAMPLE_INDEX, status = 200) {
  return new Response(JSON.stringify(doc), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

afterEach(() => {
  globalThis.fetch = originalFetch;
});

describe("goco-plugin-feed worker", () => {
  it("validates HTTPS URLs and enforces upstream host allowlist", () => {
    assert.equal(isSafeHttpsUrl("https://example.com/a.codaplugin"), true);
    assert.equal(isSafeHttpsUrl("https://example.com:443/a.codaplugin"), true);
    assert.equal(isSafeHttpsUrl("http://example.com/a.codaplugin"), false);
    assert.equal(isSafeHttpsUrl("javascript:alert(1)"), false);
    assert.equal(isSafeHttpsUrl("https://user:pass@example.com/a.codaplugin"), false);
    assert.equal(isSafeHttpsUrl("https://example.com:8443/a.codaplugin"), false);
    assert.equal(isSafeHttpsUrl("https://127.0.0.1/a.codaplugin"), false);
    assert.equal(isSafeHttpsUrl("https://169.254.169.254/latest/meta-data"), false);
    assert.equal(isSafeHttpsUrl("https://[::1]/a.codaplugin"), false);
    assert.equal(isSafeHttpsUrl("https://2130706433/a.codaplugin"), false);
    assert.equal(isSafeHttpsUrl("https://localhost/a.codaplugin"), false);
    assert.equal(isSafeHttpsUrl("https://sub.localhost/a.codaplugin"), false);
    assert.equal(isSafeHttpsUrl("https://printer.local/a.codaplugin"), false);

    assert.equal(
      isAllowedUpstreamPackageUrl("https://raw.githubusercontent.com/org/repo/main/a.codaplugin"),
      true,
    );
    assert.equal(
      isAllowedUpstreamPackageUrl("https://release-assets.githubusercontent.com/a.codaplugin"),
      true,
    );
    assert.equal(
      isAllowedUpstreamPackageUrl("https://objects.githubusercontent.com/a.codaplugin"),
      true,
    );
    assert.equal(
      isAllowedUpstreamPackageUrl("https://github.com/org/repo/releases/download/v1/a.codaplugin"),
      true,
    );
    assert.equal(
      isAllowedUpstreamPackageUrl("https://codeload.github.com/org/repo/zip/main"),
      true,
    );
    assert.equal(
      isAllowedUpstreamPackageUrl("https://evil.example.com/a.codaplugin"),
      false,
    );
    assert.equal(
      isAllowedUpstreamPackageUrl("https://cdn.example.com/a.codaplugin", {
        ALLOWED_UPSTREAM_HOSTS: "cdn.example.com, localhost, 127.0.0.1",
      }),
      true,
    );
    assert.equal(
      isAllowedUpstreamPackageUrl("https://127.0.0.1/a.codaplugin", {
        ALLOWED_UPSTREAM_HOSTS: "127.0.0.1",
      }),
      false,
    );

    assert.equal(
      proxyPackageUrl("https://plugins.iodevo.com/", SAMPLE_INDEX.plugins[0]),
      "https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin",
    );
    assert.equal(
      proxyPackageUrl("https://plugins.iodevo.com", SAMPLE_INDEX.plugins[1]),
      "https://plugins.iodevo.com/pkg/no-ver-plugin.codaplugin",
    );

    const rewritten = rewritePlugins(SAMPLE_INDEX.plugins, "https://plugins.iodevo.com");
    assert.equal(rewritten[0].sha256, SAMPLE_PKG_SHA256);
    assert.equal(rewritten[0].author, "tester");
    assert.equal(rewritten[0].channel, "stable");
    assert.equal(rewritten[0].tag, "正式版");
    assert.equal(rewritten[0].url, "https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin");
  });

  it("parses package proxy paths safely", () => {
    assert.deepEqual(parsePackagePath("/pkg/demo-plugin/1.2.3.codaplugin"), {
      id: "demo-plugin",
      version: "1.2.3",
    });
    assert.deepEqual(parsePackagePath("/pkg/demo-plugin.codaplugin"), {
      id: "demo-plugin",
      version: null,
    });
    assert.deepEqual(parsePackagePath("/pkg/%E0%A4%A/1.0.0.codaplugin"), {
      error: "invalid_encoding",
    });
    assert.equal(parsePackagePath("/pkg/demo-plugin/1.2.3.zip"), null);
    assert.equal(parsePackagePath("/pkg/a/b/c.codaplugin"), null);
  });

  it("serves rewritten /index.json and raw /raw/index.json", async () => {
    mockFetch([[INDEX_URL, () => makeIndexResponse()]]);

    const res = await worker.fetch(new Request("https://plugins.iodevo.com/index.json"));
    assert.equal(res.status, 200);
    assert.equal(res.headers.get("cache-control"), "public, max-age=300");
    const body = await res.json();
    assert.equal(body.name, "GoCo插件源");
    assert.equal(body.plugins[0].url, "https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin");
    assert.equal(body.plugins[0].sha256, SAMPLE_PKG_SHA256);

    const rawRes = await worker.fetch(new Request("https://plugins.iodevo.com/raw/index.json"));
    assert.equal(rawRes.status, 200);
    const rawBody = await rawRes.json();
    assert.equal(rawBody.plugins[0].url, SAMPLE_INDEX.plugins[0].url);
  });

  it("returns 502 with generic message on upstream index failures", async () => {
    mockFetch([
      [
        INDEX_URL,
        () => {
          throw new Error("secret internal stack details");
        },
      ],
    ]);

    for (const path of ["/index.json", "/mirror/index.json", "/raw/index.json"]) {
      const res = await worker.fetch(new Request(`https://plugins.iodevo.com${path}`));
      assert.equal(res.status, 502);
      assert.equal(res.headers.get("cache-control"), "no-store");
      const text = await res.text();
      assert.equal(text.includes("secret internal stack details"), false);
      assert.deepEqual(JSON.parse(text), { error: "failed to load plugin index" });
    }
  });

  it("proxies allowlisted plugin package with forced safe headers, immutable cache, and verified SHA-256", async () => {
    let seenRedirectMode = null;
    mockFetch([
      [INDEX_URL, () => makeIndexResponse()],
      [
        SAMPLE_INDEX.plugins[0].url,
        (_url, init) => {
          seenRedirectMode = init?.redirect;
          return new Response(SAMPLE_PKG_BYTES, {
            status: 200,
            headers: {
              // Deliberately malicious upstream content-type must never be reflected
              "content-type": "text/html; charset=utf-8",
              "content-length": String(SAMPLE_PKG_BYTES.byteLength),
            },
          });
        },
      ],
    ]);

    const res = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin"),
    );
    assert.equal(seenRedirectMode, "manual");
    assert.equal(res.status, 200);
    assert.equal(res.headers.get("content-type"), "application/octet-stream");
    assert.equal(res.headers.get("content-disposition"), 'attachment; filename="demo-plugin.codaplugin"');
    assert.equal(res.headers.get("x-content-type-options"), "nosniff");
    assert.equal(res.headers.get("content-security-policy"), "default-src 'none'; sandbox");
    assert.equal(res.headers.get("etag"), `"${SAMPLE_PKG_SHA256}"`);
    assert.equal(res.headers.get("cache-control"), "public, max-age=604800, immutable");
    assert.equal(res.headers.get("content-length"), String(SAMPLE_PKG_BYTES.byteLength));
    assert.equal(res.headers.get("x-goco-plugin-id"), "demo-plugin");
    const out = new Uint8Array(await res.arrayBuffer());
    assert.deepEqual(out, SAMPLE_PKG_BYTES);

    const headRes = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin", {
        method: "HEAD",
      }),
    );
    assert.equal(headRes.status, 200);
    assert.equal(headRes.headers.get("content-type"), "application/octet-stream");
    assert.equal(await headRes.text(), "");
  });

  it("follows allowlisted redirects manually and rejects disallowed or excessive hops", async () => {
    const hop1 = "https://github.com/example/repo/releases/download/v1.2.3/demo.codaplugin";
    const hop2 = "https://release-assets.githubusercontent.com/demo.codaplugin";
    const doc = {
      name: "upstream",
      plugins: [
        {
          id: "demo-plugin",
          version: "1.2.3",
          url: hop1,
          sha256: SAMPLE_PKG_SHA256,
        },
      ],
    };

    mockFetch([
      [INDEX_URL, () => makeIndexResponse(doc)],
      [hop1, () => new Response(null, { status: 302, headers: { location: hop2 } })],
      [hop2, () => new Response(SAMPLE_PKG_BYTES, { status: 200 })],
    ]);

    const okRes = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin"),
    );
    assert.equal(okRes.status, 200);
    assert.deepEqual(new Uint8Array(await okRes.arrayBuffer()), SAMPLE_PKG_BYTES);

    // Redirect to disallowed host -> 502
    mockFetch([
      [INDEX_URL, () => makeIndexResponse(doc)],
      [
        hop1,
        () =>
          new Response(null, {
            status: 302,
            headers: { location: "https://169.254.169.254/latest/meta-data" },
          }),
      ],
    ]);
    const badTarget = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin"),
    );
    assert.equal(badTarget.status, 502);
    assert.equal(badTarget.headers.get("cache-control"), "no-store");

    // Redirect loop (>5 hops) -> 502
    mockFetch([
      [INDEX_URL, () => makeIndexResponse(doc)],
      [hop1, () => new Response(null, { status: 302, headers: { location: hop1 } })],
    ]);
    const tooMany = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin"),
    );
    assert.equal(tooMany.status, 502);
    assert.equal(tooMany.headers.get("cache-control"), "no-store");
  });

  it("rejects invalid plugin id, malformed sha256, digest mismatch, and oversized packages", async () => {
    // Invalid plugin id in path
    const badPathId = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/bad%20id%22quote/1.0.0.codaplugin"),
    );
    assert.equal(badPathId.status, 400);

    // Malformed sha256 in index
    const badShaIndex = {
      name: "upstream",
      plugins: [
        {
          id: "demo-plugin",
          version: "1.2.3",
          url: SAMPLE_INDEX.plugins[0].url,
          sha256: "abcdef0123456789",
        },
      ],
    };
    mockFetch([[INDEX_URL, () => makeIndexResponse(badShaIndex)]]);
    const badShaRes = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin"),
    );
    assert.equal(badShaRes.status, 502);
    assert.equal(badShaRes.headers.get("cache-control"), "no-store");

    // SHA-256 mismatch on GET
    mockFetch([
      [INDEX_URL, () => makeIndexResponse()],
      [
        SAMPLE_INDEX.plugins[0].url,
        () => new Response(new Uint8Array([1, 2, 3, 4]), { status: 200 }),
      ],
    ]);
    const mismatchRes = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin"),
    );
    assert.equal(mismatchRes.status, 502);
    assert.equal(mismatchRes.headers.get("cache-control"), "no-store");

    // Oversized Content-Length -> 502
    mockFetch([
      [INDEX_URL, () => makeIndexResponse()],
      [
        SAMPLE_INDEX.plugins[0].url,
        () =>
          new Response(new Uint8Array([1]), {
            status: 200,
            headers: { "content-length": String(20 * 1024 * 1024 + 1) },
          }),
      ],
    ]);
    const tooBigHeader = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin"),
    );
    assert.equal(tooBigHeader.status, 502);
    assert.equal(tooBigHeader.headers.get("cache-control"), "no-store");

    // Streaming body > 20 MiB without Content-Length -> cancelled + 502
    let cancelled = false;
    let emitted = 0;
    const bigStream = new ReadableStream({
      pull(controller) {
        if (emitted > 21 * 1024 * 1024) {
          controller.close();
          return;
        }
        const chunk = new Uint8Array(1024 * 1024);
        emitted += chunk.byteLength;
        controller.enqueue(chunk);
      },
      cancel() {
        cancelled = true;
      },
    });
    mockFetch([
      [INDEX_URL, () => makeIndexResponse()],
      [SAMPLE_INDEX.plugins[0].url, () => new Response(bigStream, { status: 200 })],
    ]);
    const tooBigStream = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin"),
    );
    assert.equal(tooBigStream.status, 502);
    assert.equal(tooBigStream.headers.get("cache-control"), "no-store");
    assert.equal(cancelled, true);
  });

  it("rejects unknown plugins, outdated versions, bad encoding, and upstream errors", async () => {
    mockFetch([
      [INDEX_URL, () => makeIndexResponse()],
      [SAMPLE_INDEX.plugins[0].url, () => new Response("boom", { status: 503 })],
    ]);

    const unknown = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/not-listed/1.0.0.codaplugin"),
    );
    assert.equal(unknown.status, 404);
    assert.equal(unknown.headers.get("cache-control"), "no-store");

    const outdated = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/demo-plugin/1.0.0.codaplugin"),
    );
    assert.equal(outdated.status, 404);
    assert.match((await outdated.json()).error, /outdated/i);

    const badEncoding = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/%E0%A4%A/1.0.0.codaplugin"),
    );
    assert.equal(badEncoding.status, 400);

    const upstreamFail = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin"),
    );
    assert.equal(upstreamFail.status, 502);
    assert.equal(upstreamFail.headers.get("cache-control"), "no-store");
  });

  it("rejects non-GET/HEAD methods with 405", async () => {
    const res = await worker.fetch(
      new Request("https://plugins.iodevo.com/index.json", { method: "POST" }),
    );
    assert.equal(res.status, 405);
  });
});

// Ed25519 sponsor lease token enforcement tests (uses RFC 8032 TV1 seed matching sponsor.test.mjs)
const SPONSOR_SEED_HEX = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60";
const SPONSOR_PUB_B64URL = "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo";

async function importTestPrivateKey(seedHex = SPONSOR_SEED_HEX) {
  const prefix = new Uint8Array([
    0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20,
  ]);
  const seed = new Uint8Array(seedHex.match(/../g).map((h) => Number.parseInt(h, 16)));
  const der = new Uint8Array(prefix.length + seed.length);
  der.set(prefix, 0);
  der.set(seed, prefix.length);
  return crypto.subtle.importKey("pkcs8", der, { name: "Ed25519" }, false, ["sign"]);
}

function toB64Url(bytes) {
  let bin = "";
  for (let i = 0; i < bytes.length; i += 1) bin += String.fromCharCode(bytes[i]);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function signTestLease(overrides = {}, privKey = null) {
  const key = privKey || (await importTestPrivateKey());
  const now = Math.floor(Date.now() / 1000);
  const payload = {
    ver: 1,
    kind: "lease",
    sub: "GC-8F3K2A",
    dev: "a".repeat(64),
    plan: "subscription",
    iat: now - 10,
    exp: now + 86400,
    lease_exp: now + 3600,
    ...overrides,
  };
  const payloadB64 = toB64Url(new TextEncoder().encode(JSON.stringify(payload)));
  const sig = new Uint8Array(
    await crypto.subtle.sign({ name: "Ed25519" }, key, new TextEncoder().encode(payloadB64)),
  );
  return `${payloadB64}.${toB64Url(sig)}`;
}

function makeSponsorKV(configObj) {
  let getCount = 0;
  return {
    getCount: () => getCount,
    async get(key) {
      getCount += 1;
      if (key !== "goco:sponsor:config") return null;
      return configObj ? JSON.stringify({ version: 2, config: configObj }) : null;
    },
  };
}

describe("goco-plugin-feed sponsor lease auth", () => {
  it("enforces Bearer Ed25519 lease on all protected routes and sets Cache-Control: private, no-store", async () => {
    mockFetch([
      [INDEX_URL, () => makeIndexResponse()],
      [SAMPLE_INDEX.plugins[0].url, () => new Response(SAMPLE_PKG_BYTES, { status: 200 })],
    ]);

    const kv = makeSponsorKV({
      gate_enabled: true,
      gate_plugins_enabled: true,
      plugin_feed_require_token: true,
    });
    const env = {
      SPONSOR_CONFIG_KV: kv,
      SPONSOR_ED25519_PUBLIC_KEY: SPONSOR_PUB_B64URL,
    };

    const protectedPaths = [
      "/index.json",
      "/mirror/index.json",
      "/custom/index.json",
      "/raw/index.json",
      "/pkg/demo-plugin/1.2.3.codaplugin",
    ];

    // Missing token -> 401
    for (const path of protectedPaths) {
      const res = await worker.fetch(new Request(`https://plugins.iodevo.com${path}`), env);
      assert.equal(res.status, 401, path);
      assert.equal(res.headers.get("cache-control"), "private, no-store");
    }

    // KV was read once and cached for 30s across subsequent calls
    assert.equal(kv.getCount(), 1);

    // Health and root remain open
    const health = await worker.fetch(new Request("https://plugins.iodevo.com/health"), env);
    assert.equal(health.status, 200);
    const root = await worker.fetch(new Request("https://plugins.iodevo.com/"), env);
    assert.equal(root.status, 200);

    // Invalid signature -> 401
    const validLease = await signTestLease();
    const tampered = `${validLease.slice(0, -1)}${validLease.endsWith("A") ? "B" : "A"}`;
    const badSig = await worker.fetch(
      new Request("https://plugins.iodevo.com/index.json", {
        headers: { Authorization: `Bearer ${tampered}` },
      }),
      env,
    );
    assert.equal(badSig.status, 401);
    assert.equal(badSig.headers.get("cache-control"), "private, no-store");

    // Non-canonical trailing padding bits on 86-char Ed25519 signature -> 401
    const b64UrlAlphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    const lastSigIdx = b64UrlAlphabet.indexOf(validLease.slice(-1));
    assert.equal(lastSigIdx & 0x0f, 0);
    const nonCanonicalLease = `${validLease.slice(0, -1)}${b64UrlAlphabet[lastSigIdx | 0x01]}`;
    const nonCanonicalRes = await worker.fetch(
      new Request("https://plugins.iodevo.com/index.json", {
        headers: { Authorization: `Bearer ${nonCanonicalLease}` },
      }),
      env,
    );
    assert.equal(nonCanonicalRes.status, 401);
    assert.equal(nonCanonicalRes.headers.get("cache-control"), "private, no-store");

    // Expired lease -> 403
    const expired = await signTestLease({ lease_exp: Math.floor(Date.now() / 1000) - 60 });
    const expRes = await worker.fetch(
      new Request("https://plugins.iodevo.com/index.json", {
        headers: { Authorization: `Bearer ${expired}` },
      }),
      env,
    );
    assert.equal(expRes.status, 403);
    assert.equal(expRes.headers.get("cache-control"), "private, no-store");

    // Valid lease succeeds with private, no-store on both index and immutable pkg path
    for (const path of protectedPaths) {
      const ok = await worker.fetch(
        new Request(`https://plugins.iodevo.com${path}`, {
          headers: { Authorization: `Bearer ${validLease}` },
        }),
        env,
      );
      assert.equal(ok.status, 200, path);
      assert.equal(ok.headers.get("cache-control"), "private, no-store", path);
      assert.equal(ok.headers.get("vary"), "Authorization", path);
    }
  });

  it("supports env fallback REQUIRE_SPONSOR_TOKEN, gate overrides, key rotation, and fail-closed 503", async () => {
    mockFetch([[INDEX_URL, () => makeIndexResponse()]]);

    // Gate disabled in KV overrides plugin_feed_require_token
    const openKv = makeSponsorKV({
      gate_enabled: false,
      gate_plugins_enabled: true,
      plugin_feed_require_token: true,
    });
    const openRes = await worker.fetch(new Request("https://plugins.iodevo.com/index.json"), {
      SPONSOR_CONFIG_KV: openKv,
      REQUIRE_SPONSOR_TOKEN: "true",
    });
    assert.equal(openRes.status, 200);
    assert.equal(openRes.headers.get("cache-control"), "public, max-age=300");

    // Fallback env when KV missing
    const fallbackRes = await worker.fetch(new Request("https://plugins.iodevo.com/index.json"), {
      REQUIRE_SPONSOR_TOKEN: "true",
      SPONSOR_ED25519_PUBLIC_KEY: SPONSOR_PUB_B64URL,
    });
    assert.equal(fallbackRes.status, 401);

    // Fail-closed 503 when auth required but no pubkey configured
    const unconf = await worker.fetch(
      new Request("https://plugins.iodevo.com/index.json", {
        headers: { Authorization: "Bearer a.b" },
      }),
      { REQUIRE_SPONSOR_TOKEN: "true" },
    );
    assert.equal(unconf.status, 503);

    // Key rotation via SPONSOR_ED25519_PUBLIC_KEY_PREV
    const rotatedPair = await crypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"]);
    const newSpkiRaw = new Uint8Array(await crypto.subtle.exportKey("raw", rotatedPair.publicKey));
    const oldLease = await signTestLease();
    const rotRes = await worker.fetch(
      new Request("https://plugins.iodevo.com/index.json", {
        headers: { Authorization: `Bearer ${oldLease}` },
      }),
      {
        REQUIRE_SPONSOR_TOKEN: "true",
        SPONSOR_ED25519_PUBLIC_KEY: toB64Url(newSpkiRaw),
        SPONSOR_ED25519_PUBLIC_KEY_PREV: SPONSOR_PUB_B64URL,
      },
    );
    assert.equal(rotRes.status, 200);
    assert.equal(rotRes.headers.get("cache-control"), "private, no-store");
  });
});
