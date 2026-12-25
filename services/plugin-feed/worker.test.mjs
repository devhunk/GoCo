import assert from "node:assert/strict";
import { afterEach, describe, it } from "node:test";
import worker, {
  isSafeHttpsUrl,
  parsePackagePath,
  proxyPackageUrl,
  rewritePlugins,
} from "./worker.js";

const originalFetch = globalThis.fetch;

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
      sha256: "abcdef0123456789",
      channel: "stable",
      tag: "正式版",
    },
    {
      id: "no-ver-plugin",
      name: "NoVersion",
      version: "",
      url: "https://raw.githubusercontent.com/example/repo/main/nover.codaplugin",
      sha256: "11223344",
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
  it("validates HTTPS URLs and rewrites plugin URLs while preserving fields", () => {
    assert.equal(isSafeHttpsUrl("https://example.com/a.codaplugin"), true);
    assert.equal(isSafeHttpsUrl("http://example.com/a.codaplugin"), false);
    assert.equal(isSafeHttpsUrl("javascript:alert(1)"), false);

    assert.equal(
      proxyPackageUrl("https://plugins.iodevo.com/", SAMPLE_INDEX.plugins[0]),
      "https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin",
    );
    assert.equal(
      proxyPackageUrl("https://plugins.iodevo.com", SAMPLE_INDEX.plugins[1]),
      "https://plugins.iodevo.com/pkg/no-ver-plugin.codaplugin",
    );

    const rewritten = rewritePlugins(SAMPLE_INDEX.plugins, "https://plugins.iodevo.com");
    assert.equal(rewritten[0].sha256, "abcdef0123456789");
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
    mockFetch([
      ["https://coda-plugins-bot.2849846457.workers.dev/index.json", () => makeIndexResponse()],
    ]);

    const res = await worker.fetch(new Request("https://plugins.iodevo.com/index.json"));
    assert.equal(res.status, 200);
    assert.equal(res.headers.get("cache-control"), "public, max-age=300");
    const body = await res.json();
    assert.equal(body.name, "GoCo插件源");
    assert.equal(body.plugins[0].url, "https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin");
    assert.equal(body.plugins[0].sha256, "abcdef0123456789");

    const rawRes = await worker.fetch(new Request("https://plugins.iodevo.com/raw/index.json"));
    assert.equal(rawRes.status, 200);
    const rawBody = await rawRes.json();
    assert.equal(rawBody.plugins[0].url, SAMPLE_INDEX.plugins[0].url);
  });

  it("proxies allowlisted plugin package with immutable cache and ETag", async () => {
    const pkgBytes = new Uint8Array([0x50, 0x4b, 0x03, 0x04, 0x01, 0x02]);
    mockFetch([
      ["https://coda-plugins-bot.2849846457.workers.dev/index.json", () => makeIndexResponse()],
      [
        SAMPLE_INDEX.plugins[0].url,
        () =>
          new Response(pkgBytes, {
            status: 200,
            headers: {
              "content-type": "application/octet-stream",
              "content-length": String(pkgBytes.byteLength),
            },
          }),
      ],
    ]);

    const res = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin"),
    );
    assert.equal(res.status, 200);
    assert.equal(res.headers.get("etag"), '"abcdef0123456789"');
    assert.equal(res.headers.get("cache-control"), "public, max-age=604800, immutable");
    assert.equal(res.headers.get("content-length"), "6");
    assert.equal(res.headers.get("x-goco-plugin-id"), "demo-plugin");
    const out = new Uint8Array(await res.arrayBuffer());
    assert.deepEqual(out, pkgBytes);

    const headRes = await worker.fetch(
      new Request("https://plugins.iodevo.com/pkg/demo-plugin/1.2.3.codaplugin", {
        method: "HEAD",
      }),
    );
    assert.equal(headRes.status, 200);
    assert.equal(await headRes.text(), "");
  });

  it("rejects unknown plugins, outdated versions, bad encoding, and upstream errors", async () => {
    mockFetch([
      ["https://coda-plugins-bot.2849846457.workers.dev/index.json", () => makeIndexResponse()],
      [
        SAMPLE_INDEX.plugins[0].url,
        () => new Response("boom", { status: 503 }),
      ],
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
