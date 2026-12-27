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
