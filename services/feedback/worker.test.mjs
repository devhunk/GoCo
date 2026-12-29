import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { describe, it, beforeEach, afterEach } from "node:test";
import worker, {
  FeedbackRateLimiter,
  buildIssueBody,
  escapeTableCell,
} from "./worker.js";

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

function createMemoryDOStorage() {
  const store = new Map();
  return {
    store,
    async get(key) {
      return store.has(key) ? store.get(key) : undefined;
    },
    async put(key, value) {
      store.set(key, value);
    },
    async delete(key) {
      store.delete(key);
    },
    async blockConcurrencyWhile(fn) {
      return fn();
    },
  };
}

function createMockSqlDOStorage() {
  const tables = {
    replay: new Map(),
    dedup: new Map(),
    counters: new Map(),
  };
  const cursor = (rows) => ({
    toArray: () => rows,
    [Symbol.iterator]: () => rows[Symbol.iterator](),
  });
  return {
    tables,
    sql: {
      exec(query, ...params) {
        const q = query.trim().replace(/\s+/g, " ");
        if (q.startsWith("CREATE TABLE IF NOT EXISTS")) return cursor([]);
        if (q === "DELETE FROM replay WHERE expires_at <= ?") {
          for (const [k, v] of tables.replay) if (v.expires_at <= params[0]) tables.replay.delete(k);
          return cursor([]);
        }
        if (q === "DELETE FROM dedup WHERE expires_at <= ?") {
          for (const [k, v] of tables.dedup) if (v.expires_at <= params[0]) tables.dedup.delete(k);
          return cursor([]);
        }
        if (q === "DELETE FROM counters WHERE expires_at <= ?") {
          for (const [k, v] of tables.counters) if (v.expires_at <= params[0]) tables.counters.delete(k);
          return cursor([]);
        }
        if (q === "SELECT expires_at FROM replay WHERE sig_hash = ?") {
          const row = tables.replay.get(params[0]);
          return cursor(row ? [row] : []);
        }
        if (q === "INSERT OR REPLACE INTO replay (sig_hash, expires_at) VALUES (?, ?)") {
          tables.replay.set(params[0], { sig_hash: params[0], expires_at: params[1] });
          return cursor([]);
        }
        if (q === "SELECT expires_at FROM dedup WHERE dedup_hash = ?") {
          const row = tables.dedup.get(params[0]);
          return cursor(row ? [row] : []);
        }
        if (q === "INSERT OR REPLACE INTO dedup (dedup_hash, expires_at) VALUES (?, ?)") {
          tables.dedup.set(params[0], { dedup_hash: params[0], expires_at: params[1] });
          return cursor([]);
        }
        if (q === "DELETE FROM dedup WHERE dedup_hash = ?") {
          tables.dedup.delete(params[0]);
          return cursor([]);
        }
        if (q === "SELECT count FROM counters WHERE key = ?" || q === "SELECT count, expires_at FROM counters WHERE key = ?") {
          const row = tables.counters.get(params[0]);
          return cursor(row ? [row] : []);
        }
        if (q === "INSERT OR REPLACE INTO counters (key, count, expires_at) VALUES (?, ?, ?)") {
          tables.counters.set(params[0], { key: params[0], count: params[1], expires_at: params[2] });
          return cursor([]);
        }
        if (q === "UPDATE counters SET count = ? WHERE key = ?") {
          const row = tables.counters.get(params[1]);
          if (row) row.count = params[0];
          return cursor([]);
        }
        if (q === "DELETE FROM counters WHERE key = ?") {
          tables.counters.delete(params[0]);
          return cursor([]);
        }
        throw new Error(`Unexpected SQL: ${q}`);
      },
    },
    async blockConcurrencyWhile(fn) {
      return fn();
    },
  };
}

function createRateLimiterNamespace(storage) {
  const instance = new FeedbackRateLimiter({ storage }, {});
  return {
    storage,
    idFromName(name) {
      return name;
    },
    get() {
      return {
        fetch(url, init) {
          return instance.fetch(new Request(url, init));
        },
      };
    },
  };
}

async function signPayload(bodyText, timestamp, secret) {
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign(
    "HMAC",
    key,
    encoder.encode(`${timestamp}.${bodyText}`),
  );
  const hex = Array.from(new Uint8Array(sig))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
  return `sha256=${hex}`;
}

async function signedRequest(path, body, secret, timestamp, extraHeaders = {}) {
  const bodyText = typeof body === "string" ? body : JSON.stringify(body);
  const sig = await signPayload(bodyText, timestamp, secret);
  return makeRequest(path, {
    body: bodyText,
    headers: {
      "X-GoCo-Timestamp": String(timestamp),
      "X-GoCo-Signature": sig,
      ...extraHeaders,
    },
  });
}

function makeValidPayload(overrides = {}) {
  return {
    category: "playback",
    categoryTitle: "播放异常",
    message: "切歌时偶尔没有声音\n第二行详情",
    contact: "user@example.com",
    clientID: "550e8400-e29b-41d4-a716-446655440000",
    diagnostics: {
      platform: "watchos",
      deviceModel: "Watch7,5",
      osVersion: "Version 11.2",
      appVersion: "1.4.0",
      appBuild: "42",
      gitCommit: "abc1234",
      verboseLoggingEnabled: true,
      extra: {
        audioRoute: "Bluetooth | AirPods\nPro",
      },
    },
    runLogExcerpt: "INFO start\n```json\n{\"ok\":true}\n```\nEND",
    runLogTruncated: true,
    submittedAt: "2026-12-25T11:00:00.000Z",
    ...overrides,
  };
}

function makeRequest(path, { method = "POST", body, headers = {} } = {}) {
  const url = `https://feedback.goco.iodevo.com${path}`;
  const init = {
    method,
    headers: new Headers(headers),
  };
  if (body !== undefined) {
    init.body = typeof body === "string" ? body : JSON.stringify(body);
    if (!init.headers.has("content-type")) {
      init.headers.set("content-type", "application/json; charset=utf-8");
    }
  }
  return new Request(url, init);
}

describe("GoCo Feedback Worker", () => {
  let originalFetch;
  let originalConsoleLog;
  let logs;

  beforeEach(() => {
    originalFetch = globalThis.fetch;
    originalConsoleLog = console.log;
    logs = [];
    console.log = (...args) => logs.push(args.join(" "));
  });

  afterEach(() => {
    globalThis.fetch = originalFetch;
    console.log = originalConsoleLog;
  });

  it("declares SQLite Durable Object RATE_LIMITER binding in wrangler.jsonc", () => {
    const raw = readFileSync(new URL("./wrangler.jsonc", import.meta.url), "utf8");
    const config = JSON.parse(raw);
    assert.equal(config.vars.GITHUB_REPO, "devhunk/GoCo");
    assert.deepEqual(config.durable_objects.bindings, [
      { name: "RATE_LIMITER", class_name: "FeedbackRateLimiter" },
    ]);
    assert.deepEqual(config.migrations, [
      { tag: "v1", new_sqlite_classes: ["FeedbackRateLimiter"] },
    ]);
  });

  it("returns minimal { ok: true } on /health and / without CORS headers", async () => {
    const res1 = await worker.fetch(
      makeRequest("/health", { method: "GET" }),
      { GITHUB_REPO: "devhunk/GoCo", GITHUB_TOKEN: "ghp_test" },
    );
    assert.equal(res1.status, 200);
    assert.equal(res1.headers.get("access-control-allow-origin"), null);
    assert.deepEqual(await res1.json(), { ok: true });

    const res2 = await worker.fetch(
      makeRequest("/", { method: "GET" }),
      { FEEDBACK_SIGNING_SECRET: "secret-123" },
    );
    assert.equal(res2.status, 200);
    assert.equal(res2.headers.get("access-control-allow-origin"), null);
    assert.deepEqual(await res2.json(), { ok: true });
  });

  it("does not handle OPTIONS CORS preflight and never emits ACAO header", async () => {
    const res = await worker.fetch(makeRequest("/v1/feedback", { method: "OPTIONS" }), {});
    assert.equal(res.status, 405);
    assert.equal(res.headers.get("access-control-allow-origin"), null);
    assert.equal(res.headers.get("allow"), "POST");

    const healthOptions = await worker.fetch(makeRequest("/health", { method: "OPTIONS" }), {});
    assert.equal(healthOptions.status, 405);
    assert.equal(healthOptions.headers.get("access-control-allow-origin"), null);
    assert.equal(healthOptions.headers.get("allow"), "GET, HEAD");
  });

  it("fails closed with 503 when FEEDBACK_SIGNING_SECRET is missing unless explicitly allowed", async () => {
    globalThis.fetch = async () =>
      new Response(JSON.stringify({ number: 1 }), { status: 201 });

    const resDefault = await worker.fetch(
      makeRequest("/v1/feedback", { body: makeValidPayload() }),
      { GITHUB_TOKEN: "ghp_test" },
    );
    assert.equal(resDefault.status, 503);
    assert.equal((await resDefault.json()).ok, false);

    const resFalse = await worker.fetch(
      makeRequest("/v1/feedback", { body: makeValidPayload() }),
      { GITHUB_TOKEN: "ghp_test", ALLOW_UNSIGNED_FEEDBACK: "false" },
    );
    assert.equal(resFalse.status, 503);

    const resAllowed = await worker.fetch(
      makeRequest("/v1/feedback", { body: makeValidPayload() }),
      { GITHUB_TOKEN: "ghp_test", ALLOW_UNSIGNED_FEEDBACK: "true" },
    );
    assert.equal(resAllowed.status, 201);
  });

  it("rejects validation errors with 400 and >128KB body with 413", async () => {
    const env = { GITHUB_TOKEN: "ghp_test", ALLOW_UNSIGNED_FEEDBACK: "true" };

    const missingMsg = await worker.fetch(
      makeRequest("/v1/feedback", { body: makeValidPayload({ message: "   " }) }),
      env,
    );
    assert.equal(missingMsg.status, 400);
    assert.equal((await missingMsg.json()).ok, false);

    const invalidCat = await worker.fetch(
      makeRequest("/v1/feedback", { body: makeValidPayload({ category: "unknown" }) }),
      env,
    );
    assert.equal(invalidCat.status, 400);

    const tooLongMsg = await worker.fetch(
      makeRequest("/v1/feedback", { body: makeValidPayload({ message: "a".repeat(2001) }) }),
      env,
    );
    assert.equal(tooLongMsg.status, 400);

    const invalidPlatform = await worker.fetch(
      makeRequest("/v1/feedback", {
        body: makeValidPayload({
          diagnostics: { ...makeValidPayload().diagnostics, platform: "android" },
        }),
      }),
      env,
    );
    assert.equal(invalidPlatform.status, 400);

    const oversized = "x".repeat(129 * 1024);
    const res413 = await worker.fetch(
      makeRequest("/v1/feedback", { body: oversized }),
      env,
    );
    assert.equal(res413.status, 413);
    assert.equal((await res413.json()).ok, false);
  });

  it("enforces streaming 128KB cap even without content-length header", async () => {
    let cancelled = false;
    const stream = new ReadableStream({
      pull(controller) {
        controller.enqueue(new Uint8Array(64 * 1024));
      },
      cancel() {
        cancelled = true;
      },
    });
    const req = new Request("https://feedback.goco.iodevo.com/v1/feedback", {
      method: "POST",
      body: stream,
      duplex: "half",
      headers: { "content-type": "application/json" },
    });
    const res = await worker.fetch(req, { GITHUB_TOKEN: "ghp_test", ALLOW_UNSIGNED_FEEDBACK: "true" });
    assert.equal(res.status, 413);
    assert.equal(cancelled, true);
  });

  it("returns 503 when GITHUB_TOKEN is missing", async () => {
    const res = await worker.fetch(
      makeRequest("/v1/feedback", { body: makeValidPayload() }),
      { ALLOW_UNSIGNED_FEEDBACK: "true" },
    );
    assert.equal(res.status, 503);
    const data = await res.json();
    assert.equal(data.ok, false);
    assert.match(data.error, /GitHub Token/);
  });

  it("verifies HMAC signing secret and rejects invalid headers", async () => {
    globalThis.fetch = async () =>
      new Response(JSON.stringify({ number: 7 }), { status: 201 });

    const secret = "top-secret-key";
    const env = { GITHUB_TOKEN: "ghp_test", FEEDBACK_SIGNING_SECRET: secret };
    const bodyText = JSON.stringify(makeValidPayload());
    const nowSec = Math.floor(Date.now() / 1000);

    // Missing headers -> 401
    const resMissing = await worker.fetch(
      makeRequest("/v1/feedback", { body: bodyText }),
      env,
    );
    assert.equal(resMissing.status, 401);

    // Expired timestamp -> 401
    const resExpired = await worker.fetch(
      await signedRequest("/v1/feedback", bodyText, secret, nowSec - 601),
      env,
    );
    assert.equal(resExpired.status, 401);

    // Wrong signature -> 401
    const resWrong = await worker.fetch(
      makeRequest("/v1/feedback", {
        body: bodyText,
        headers: {
          "X-GoCo-Timestamp": String(nowSec),
          "X-GoCo-Signature": "sha256=" + "0".repeat(64),
        },
      }),
      env,
    );
    assert.equal(resWrong.status, 401);

    // Valid signature -> 201
    const resValid = await worker.fetch(
      await signedRequest("/v1/feedback", bodyText, secret, nowSec),
      env,
    );
    assert.equal(resValid.status, 201);
    assert.equal((await resValid.json()).issueNumber, 7);
  });

  it("enforces atomic DO SQLite reservation, replay rejection, dedup, rate limit, and rollback", async () => {
    const storage = createMockSqlDOStorage();
    const rateLimiter = createRateLimiterNamespace(storage);
    const secret = "do-secret";
    const env = {
      GITHUB_TOKEN: "ghp_test",
      FEEDBACK_SIGNING_SECRET: secret,
      RATE_LIMITER: rateLimiter,
    };
    const nowSec = Math.floor(Date.now() / 1000);
    const headers = { "CF-Connecting-IP": "198.51.100.7" };

    // Verify reservation is committed BEFORE GitHub fetch runs
    let sawReservationBeforeFetch = false;
    globalThis.fetch = async () => {
      sawReservationBeforeFetch =
        storage.tables.replay.size === 1 &&
        storage.tables.dedup.size === 1 &&
        storage.tables.counters.size === 3;
      return new Response(JSON.stringify({ number: 11 }), { status: 201 });
    };

    const payload1 = makeValidPayload({ message: "DO feedback #1" });
    const req1 = await signedRequest("/v1/feedback", payload1, secret, nowSec, headers);
    const res1 = await worker.fetch(req1, env);
    assert.equal(res1.status, 201);
    assert.equal(sawReservationBeforeFetch, true);

    // Replaying exact same signed request -> 409
    const replayReq = await signedRequest("/v1/feedback", payload1, secret, nowSec, headers);
    const replayRes = await worker.fetch(replayReq, env);
    assert.equal(replayRes.status, 409);

    // Fresh signature with same message -> 429 dedup
    const dupReq = await signedRequest("/v1/feedback", payload1, secret, nowSec + 1, headers);
    const dupRes = await worker.fetch(dupReq, env);
    assert.equal(dupRes.status, 429);
    assert.ok(Number(dupRes.headers.get("retry-after")) > 0);

    // GitHub failure rolls back dedup & counters but keeps replay key consumed
    const payloadFail = makeValidPayload({ message: "DO failure retry" });
    globalThis.fetch = async () => new Response("upstream down", { status: 500 });
    const failRes = await worker.fetch(
      await signedRequest("/v1/feedback", payloadFail, secret, nowSec + 2, headers),
      env,
    );
    assert.equal(failRes.status, 502);

    // Replaying the failed request's signature must STILL return 409
    const replayFailRes = await worker.fetch(
      await signedRequest("/v1/feedback", payloadFail, secret, nowSec + 2, headers),
      env,
    );
    assert.equal(replayFailRes.status, 409);

    // Retrying same message with a NEW signature must succeed because dedup/RL rolled back
    let seq = 20;
    globalThis.fetch = async () => new Response(JSON.stringify({ number: seq++ }), { status: 201 });
    const retryRes = await worker.fetch(
      await signedRequest("/v1/feedback", payloadFail, secret, nowSec + 3, headers),
      env,
    );
    assert.equal(retryRes.status, 201);

    // 3 more unique submissions reach IP hourly limit (5 total)
    for (let i = 0; i < 3; i += 1) {
      const r = await worker.fetch(
        await signedRequest(
          "/v1/feedback",
          makeValidPayload({ message: `DO unique ${i}` }),
          secret,
          nowSec + 10 + i,
          headers,
        ),
        env,
      );
      assert.equal(r.status, 201);
    }

    const sixth = await worker.fetch(
      await signedRequest(
        "/v1/feedback",
        makeValidPayload({ message: "DO unique over limit" }),
        secret,
        nowSec + 20,
        headers,
      ),
      env,
    );
    assert.equal(sixth.status, 429);
    assert.ok(Number(sixth.headers.get("retry-after")) > 0);
  });

  it("supports FeedbackRateLimiter ctx.storage fallback when SQLite is absent", async () => {
    const storage = createMemoryDOStorage();
    const rateLimiter = createRateLimiterNamespace(storage);
    const secret = "do-kv-secret";
    const env = {
      GITHUB_TOKEN: "ghp_test",
      FEEDBACK_SIGNING_SECRET: secret,
      RATE_LIMITER: rateLimiter,
    };
    const nowSec = Math.floor(Date.now() / 1000);
    const headers = { "CF-Connecting-IP": "198.51.100.99" };

    // Simulate network failure -> rollback dedup & counters, keep replay key
    globalThis.fetch = async () => {
      throw new Error("network down");
    };
    const payload = makeValidPayload({ message: "DO fallback test" });
    const failRes = await worker.fetch(
      await signedRequest("/v1/feedback", payload, secret, nowSec, headers),
      env,
    );
    assert.equal(failRes.status, 503);

    const replayRes = await worker.fetch(
      await signedRequest("/v1/feedback", payload, secret, nowSec, headers),
      env,
    );
    assert.equal(replayRes.status, 409);

    globalThis.fetch = async () =>
      new Response(JSON.stringify({ number: 55 }), { status: 201 });
    const okRes = await worker.fetch(
      await signedRequest("/v1/feedback", payload, secret, nowSec + 1, headers),
      env,
    );
    assert.equal(okRes.status, 201);
  });

  it("enforces KV fallback reservation before GitHub fetch, replay rejection, and rollback", async () => {
    const kv = createMemoryKV();
    const secret = "kv-secret";
    const env = {
      GITHUB_TOKEN: "ghp_test",
      FEEDBACK_SIGNING_SECRET: secret,
      RATE_LIMIT_KV: kv,
    };
    const nowSec = Math.floor(Date.now() / 1000);
    const headers = { "CF-Connecting-IP": "203.0.113.10" };

    let sawKVBeforeFetch = false;
    let issueSeq = 100;
    globalThis.fetch = async () => {
      const keys = Array.from(kv.store.keys());
      sawKVBeforeFetch =
        keys.some((k) => k.startsWith("replay:")) &&
        keys.some((k) => k.startsWith("dedup:")) &&
        keys.some((k) => k.startsWith("rl:ip:h:"));
      return new Response(JSON.stringify({ number: issueSeq++ }), { status: 201 });
    };

    const payload1 = makeValidPayload({ message: "Unique feedback #1" });
    const first = await worker.fetch(
      await signedRequest("/v1/feedback", payload1, secret, nowSec, headers),
      env,
    );
    assert.equal(first.status, 201);
    assert.equal(sawKVBeforeFetch, true);

    // Raw IP must never appear in KV keys
    for (const key of kv.store.keys()) {
      assert.equal(key.includes("203.0.113.10"), false);
    }

    // Replayed signature -> 409
    const replay = await worker.fetch(
      await signedRequest("/v1/feedback", payload1, secret, nowSec, headers),
      env,
    );
    assert.equal(replay.status, 409);

    // Fresh signature, immediate duplicate -> 429 + Retry-After
    const dup = await worker.fetch(
      await signedRequest("/v1/feedback", payload1, secret, nowSec + 1, headers),
      env,
    );
    assert.equal(dup.status, 429);
    assert.ok(Number(dup.headers.get("retry-after")) > 0);
    assert.match((await dup.json()).error, /重复/);

    // Invalid JSON from GitHub triggers rollback (keeps replay key)
    const failPayload = makeValidPayload({ message: "KV rollback test" });
    globalThis.fetch = async () => new Response("not-json", { status: 201 });
    const invalidJsonRes = await worker.fetch(
      await signedRequest("/v1/feedback", failPayload, secret, nowSec + 2, headers),
      env,
    );
    assert.equal(invalidJsonRes.status, 502);

    const replayAfterRollback = await worker.fetch(
      await signedRequest("/v1/feedback", failPayload, secret, nowSec + 2, headers),
      env,
    );
    assert.equal(replayAfterRollback.status, 409);

    // Restore normal GitHub responses: retry + 3 more unique succeed, 6th returns 429
    globalThis.fetch = async () =>
      new Response(JSON.stringify({ number: issueSeq++ }), { status: 201 });

    const retry = await worker.fetch(
      await signedRequest("/v1/feedback", failPayload, secret, nowSec + 3, headers),
      env,
    );
    assert.equal(retry.status, 201);

    for (let i = 2; i <= 4; i += 1) {
      const res = await worker.fetch(
        await signedRequest(
          "/v1/feedback",
          makeValidPayload({ message: `Unique feedback #${i}` }),
          secret,
          nowSec + 10 + i,
          headers,
        ),
        env,
      );
      assert.equal(res.status, 201);
    }

    const sixth = await worker.fetch(
      await signedRequest(
        "/v1/feedback",
        makeValidPayload({ message: "Unique feedback #6" }),
        secret,
        nowSec + 20,
        headers,
      ),
      env,
    );
    assert.equal(sixth.status, 429);
    assert.ok(Number(sixth.headers.get("retry-after")) > 0);
  });

  it("escapes table cells and hardens issue body against markdown/HTML/mentions/commands", () => {
    assert.equal(
      escapeTableCell("a\\b|c`d<script>x</script>\r\n\u0007"),
      "a\\\\b\\|c\\`d&lt;script&gt;x&lt;/script&gt;",
    );

    const body = buildIssueBody(
      {
        categoryTitle: "播放异常",
        categoryLabel: "playback",
        message: [
          "## Fake heading",
          "<img src=x onerror=alert(1)>",
          "![track](https://evil.example/pixel.png)",
          "Ping @octocat please and email user@example.com",
          "Closes #123 and Fixes org/repo#45",
          "/close",
          "```js",
          "evil()",
          "```",
        ].join("\n"),
        contact: "@admin Closes #9 <script> ![img](https://evil.example/a.png) ok@example.com",
        submittedAt: "2026-12-25T11:00:00.000Z",
        runLogExcerpt: null,
        runLogTruncated: false,
        diagnostics: {
          platform: "ios",
          platformTag: "iOS",
          deviceModel: "iPhone16,1",
          osVersion: "18.0",
          appVersion: "1.0",
          appBuild: "1",
          gitCommit: "deadbeef",
          verboseLoggingEnabled: false,
          extra: {},
        },
      },
      "2026-12-25T11:00:01.000Z",
    );

    assert.equal(body.includes("<img"), false);
    assert.equal(body.includes("<script>"), false);
    assert.equal(body.includes("![track]"), false);
    assert.equal(body.includes("![img]"), false);
    assert.equal(body.includes("```js"), false);
    assert.equal(body.includes("\n## Fake heading"), false);
    assert.equal(body.includes("@octocat"), false);
    assert.equal(body.includes("@admin"), false);
    assert.equal(body.includes("user@example.com"), true);
    assert.equal(body.includes("ok@example.com"), true);
    assert.equal(/Closes #123/i.test(body), false);
    assert.equal(/Fixes org\/repo#45/i.test(body), false);
    assert.equal(/Closes #9/i.test(body), false);
    assert.equal(/\n\/close\b/.test(body), false);
  });

  it("caps diagnostic fields to <=128 chars and strips CR/LF/control chars", async () => {
    let capturedBody = null;
    globalThis.fetch = async (_url, init) => {
      capturedBody = JSON.parse(init.body).body;
      return new Response(JSON.stringify({ number: 88 }), { status: 201 });
    };

    const longVal = "A".repeat(150) + "\r\n\u0000injected";
    const res = await worker.fetch(
      makeRequest("/v1/feedback", {
        body: makeValidPayload({
          clientID: "cid\r\n" + "c".repeat(200),
          submittedAt: "2026\r\n" + "t".repeat(200),
          diagnostics: {
            platform: "watchos",
            deviceModel: longVal,
            osVersion: "os\n\u001f" + "v".repeat(200),
            appVersion: "1.0\r\n|table",
            appBuild: "b".repeat(160),
            gitCommit: "g".repeat(160),
            verboseLoggingEnabled: false,
          },
        }),
      }),
      { GITHUB_TOKEN: "ghp_test", ALLOW_UNSIGNED_FEEDBACK: "true" },
    );

    assert.equal(res.status, 201);
    assert.equal(capturedBody.includes("A".repeat(129)), false);
    assert.equal(capturedBody.includes("b".repeat(129)), false);
    assert.equal(capturedBody.includes("g".repeat(129)), false);
    assert.equal(capturedBody.includes("t".repeat(129)), false);
    assert.match(capturedBody, /\| 应用版本 \| 1\.0\\\|table \|/);
    assert.equal(capturedBody.includes("\r"), false);
  });

  it("creates GitHub Issue with expected URL, headers, labels, table, and downloadable JSON log attachment", async () => {
    let capturedUrl = null;
    let capturedInit = null;
    const kv = createMemoryKV();

    globalThis.fetch = async (url, init) => {
      capturedUrl = url;
      capturedInit = init;
      return new Response(JSON.stringify({ number: 42 }), { status: 201 });
    };

    const payload = makeValidPayload();
    const res = await worker.fetch(
      makeRequest("/v1/feedback", { body: payload }),
      {
        GITHUB_TOKEN: "ghp_secret_value",
        GITHUB_REPO: "devhunk/GoCo",
        ALLOW_UNSIGNED_FEEDBACK: "true",
        RATE_LIMIT_KV: kv,
      },
    );

    assert.equal(res.status, 201);
    const body = await res.json();
    assert.equal(body.ok, true);
    assert.equal(body.issueNumber, 42);
    assert.ok(typeof body.receivedAt === "string" && body.receivedAt.length > 0);

    assert.equal(capturedUrl, "https://api.github.com/repos/devhunk/GoCo/issues");
    assert.equal(capturedInit.method, "POST");
    assert.equal(capturedInit.headers.Authorization, "Bearer ghp_secret_value");
    assert.equal(capturedInit.headers.Accept, "application/vnd.github+json");
    assert.equal(capturedInit.headers["X-GitHub-Api-Version"], "2022-11-28");
    assert.equal(capturedInit.headers["User-Agent"], "GoCo-Feedback-Worker/1.0");

    const ghBody = JSON.parse(capturedInit.body);
    assert.equal(ghBody.title, "[watchOS][播放异常] 切歌时偶尔没有声音");
    assert.deepEqual(ghBody.labels, ["watchos", "playback", "in-app-feedback"]);
    assert.match(ghBody.body, /\| audioRoute \| Bluetooth \\\| AirPods Pro \|/);
    assert.doesNotMatch(ghBody.body, /<summary>运行日志/);
    const linkMatch = ghBody.body.match(/\]\((https:\/\/feedback\.goco\.iodevo\.com\/logs\/[0-9a-f]{32}\.json)\)/);
    assert.ok(linkMatch, `expected JSON log link in body: ${ghBody.body}`);

    const logRes = await worker.fetch(new Request(linkMatch[1]), {
      RATE_LIMIT_KV: kv,
    });
    assert.equal(logRes.status, 200);
    assert.match(logRes.headers.get("content-disposition"), /^attachment; filename="feedback-logs-.*\.json"$/);
    const logDoc = await logRes.json();
    assert.equal(logDoc.format, "goco-feedback-logs");
    assert.equal(logDoc.truncated, true);
    assert.ok(logDoc.logs.some((line) => line.includes("```json")));

    const missingRes = await worker.fetch(
      new Request(`https://feedback.goco.iodevo.com/logs/${"0".repeat(32)}.json`),
      { RATE_LIMIT_KV: kv },
    );
    assert.equal(missingRes.status, 404);

    // Ensure logs never leak token, message, contact, or raw IP
    const allLogs = logs.join("\n");
    assert.equal(allLogs.includes("ghp_secret_value"), false);
    assert.equal(allLogs.includes("切歌时偶尔没有声音"), false);
    assert.equal(allLogs.includes("user@example.com"), false);
    assert.match(allLogs, /"issueNumber":42/);
  });

  it("falls back to inline log fence when KV attachment storage fails", async () => {
    let capturedInit = null;
    globalThis.fetch = async (url, init) => {
      capturedInit = init;
      return new Response(JSON.stringify({ number: 43 }), { status: 201 });
    };

    const res = await worker.fetch(
      makeRequest("/v1/feedback", { body: makeValidPayload() }),
      {
        GITHUB_TOKEN: "ghp_secret_value",
        ALLOW_UNSIGNED_FEEDBACK: "true",
        RATE_LIMIT_KV: {
          async get() { return null; },
          async put(key) {
            if (String(key).startsWith("goco:feedback:log:")) throw new Error("kv down");
          },
        },
      },
    );
    assert.equal(res.status, 201);
    const ghBody = JSON.parse(capturedInit.body);
    assert.match(ghBody.body, /<summary>运行日志（已截断）<\/summary>/);
    assert.equal(ghBody.body.includes("'''json"), true);
    assert.equal(ghBody.body.includes("```json"), false);
  });

  it("handles GitHub API failure cleanly without leaking token", async () => {
    const kv = createMemoryKV();
    globalThis.fetch = async () =>
      new Response("Bad credentials", { status: 401 });

    const res = await worker.fetch(
      makeRequest("/v1/feedback", { body: makeValidPayload() }),
      { GITHUB_TOKEN: "ghp_secret_value", ALLOW_UNSIGNED_FEEDBACK: "true", RATE_LIMIT_KV: kv },
    );
    assert.equal(res.status, 502);
    const data = await res.json();
    assert.equal(data.ok, false);
    assert.equal(JSON.stringify(data).includes("ghp_secret_value"), false);
    assert.equal(JSON.stringify(data).includes("Bad credentials"), false);
    assert.deepEqual(
      Array.from(kv.store.keys()).filter((key) => key.startsWith("goco:feedback:log:")),
      [],
    );
  });
});
