import assert from "node:assert/strict";
import { describe, it, beforeEach, afterEach } from "node:test";
import worker from "./worker.js";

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

  it("handles GET /health and GET /", async () => {
    const res1 = await worker.fetch(
      makeRequest("/health", { method: "GET" }),
      { GITHUB_REPO: "devhunk/GoCo-feedback", GITHUB_TOKEN: "ghp_test" },
    );
    assert.equal(res1.status, 200);
    const body1 = await res1.json();
    assert.deepEqual(body1, {
      ok: true,
      service: "goco-feedback",
      repo: "devhunk/GoCo-feedback",
      configured: true,
      signingRequired: false,
    });

    const res2 = await worker.fetch(
      makeRequest("/", { method: "GET" }),
      { FEEDBACK_SIGNING_SECRET: "secret-123" },
    );
    assert.equal(res2.status, 200);
    const body2 = await res2.json();
    assert.equal(body2.ok, true);
    assert.equal(body2.configured, false);
    assert.equal(body2.signingRequired, true);
  });

  it("handles OPTIONS CORS preflight", async () => {
    const res = await worker.fetch(makeRequest("/v1/feedback", { method: "OPTIONS" }), {});
    assert.equal(res.status, 204);
    assert.equal(res.headers.get("access-control-allow-origin"), "*");
    assert.match(res.headers.get("access-control-allow-methods") || "", /POST/);
  });

  it("rejects validation errors with 400 and >64KB body with 413", async () => {
    const env = { GITHUB_TOKEN: "ghp_test" };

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

    const oversized = "x".repeat(65 * 1024);
    const res413 = await worker.fetch(
      makeRequest("/v1/feedback", { body: oversized }),
      env,
    );
    assert.equal(res413.status, 413);
    assert.equal((await res413.json()).ok, false);
  });

  it("enforces streaming 64KB cap even without content-length header", async () => {
    let cancelled = false;
    const stream = new ReadableStream({
      pull(controller) {
        controller.enqueue(new Uint8Array(32 * 1024));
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
    const res = await worker.fetch(req, { GITHUB_TOKEN: "ghp_test" });
    assert.equal(res.status, 413);
    assert.equal(cancelled, true);
  });

  it("returns 503 when GITHUB_TOKEN is missing", async () => {
    const res = await worker.fetch(
      makeRequest("/v1/feedback", { body: makeValidPayload() }),
      {},
    );
    assert.equal(res.status, 503);
    const data = await res.json();
    assert.equal(data.ok, false);
    assert.match(data.error, /GitHub Token/);
  });

  it("verifies optional HMAC signing secret", async () => {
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
    const oldTs = nowSec - 601;
    const oldSig = await signPayload(bodyText, oldTs, secret);
    const resExpired = await worker.fetch(
      makeRequest("/v1/feedback", {
        body: bodyText,
        headers: {
          "X-GoCo-Timestamp": String(oldTs),
          "X-GoCo-Signature": oldSig,
        },
      }),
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
    const validSig = await signPayload(bodyText, nowSec, secret);
    const resValid = await worker.fetch(
      makeRequest("/v1/feedback", {
        body: bodyText,
        headers: {
          "X-GoCo-Timestamp": String(nowSec),
          "X-GoCo-Signature": validSig,
        },
      }),
      env,
    );
    assert.equal(resValid.status, 201);
    assert.equal((await resValid.json()).issueNumber, 7);
  });

  it("enforces KV rate limit (5/hr) and 5-minute duplicate suppression", async () => {
    let issueSeq = 100;
    globalThis.fetch = async () =>
      new Response(JSON.stringify({ number: issueSeq++ }), { status: 201 });

    const kv = createMemoryKV();
    const env = { GITHUB_TOKEN: "ghp_test", RATE_LIMIT_KV: kv };
    const headers = { "CF-Connecting-IP": "203.0.113.10" };

    // Submit 1st unique feedback
    const first = await worker.fetch(
      makeRequest("/v1/feedback", {
        body: makeValidPayload({ message: "Unique feedback #1" }),
        headers,
      }),
      env,
    );
    assert.equal(first.status, 201);

    // Raw IP must never appear in KV keys
    for (const key of kv.store.keys()) {
      assert.equal(key.includes("203.0.113.10"), false);
    }

    // Immediate duplicate -> 429 + Retry-After
    const dup = await worker.fetch(
      makeRequest("/v1/feedback", {
        body: makeValidPayload({ message: "Unique feedback #1" }),
        headers,
      }),
      env,
    );
    assert.equal(dup.status, 429);
    assert.ok(Number(dup.headers.get("retry-after")) > 0);
    assert.match((await dup.json()).error, /重复/);

    // Submit 4 more unique messages (total 5)
    for (let i = 2; i <= 5; i += 1) {
      const res = await worker.fetch(
        makeRequest("/v1/feedback", {
          body: makeValidPayload({ message: `Unique feedback #${i}` }),
          headers,
        }),
        env,
      );
      assert.equal(res.status, 201);
    }

    // 6th request within the hour -> 429 + Retry-After
    const sixth = await worker.fetch(
      makeRequest("/v1/feedback", {
        body: makeValidPayload({ message: "Unique feedback #6" }),
        headers,
      }),
      env,
    );
    assert.equal(sixth.status, 429);
    assert.ok(Number(sixth.headers.get("retry-after")) > 0);
  });

  it("creates GitHub Issue with expected URL, headers, labels, table, and escaped log fence", async () => {
    let capturedUrl = null;
    let capturedInit = null;

    globalThis.fetch = async (url, init) => {
      capturedUrl = url;
      capturedInit = init;
      return new Response(JSON.stringify({ number: 42 }), { status: 201 });
    };

    const payload = makeValidPayload();
    const res = await worker.fetch(
      makeRequest("/v1/feedback", { body: payload }),
      { GITHUB_TOKEN: "ghp_secret_value", GITHUB_REPO: "devhunk/GoCo-feedback" },
    );

    assert.equal(res.status, 201);
    const body = await res.json();
    assert.equal(body.ok, true);
    assert.equal(body.issueNumber, 42);
    assert.ok(typeof body.receivedAt === "string" && body.receivedAt.length > 0);

    assert.equal(capturedUrl, "https://api.github.com/repos/devhunk/GoCo-feedback/issues");
    assert.equal(capturedInit.method, "POST");
    assert.equal(capturedInit.headers.Authorization, "Bearer ghp_secret_value");
    assert.equal(capturedInit.headers.Accept, "application/vnd.github+json");
    assert.equal(capturedInit.headers["X-GitHub-Api-Version"], "2022-11-28");
    assert.equal(capturedInit.headers["User-Agent"], "GoCo-Feedback-Worker/1.0");

    const ghBody = JSON.parse(capturedInit.body);
    assert.equal(ghBody.title, "[watchOS][播放异常] 切歌时偶尔没有声音");
    assert.deepEqual(ghBody.labels, ["watchos", "playback", "in-app-feedback"]);
    assert.match(ghBody.body, /\| audioRoute \| Bluetooth \\\| AirPods Pro \|/);
    assert.match(ghBody.body, /<details>\n<summary>运行日志（脱敏，尾部摘录）（已截断）<\/summary>/);
    assert.equal(ghBody.body.includes("'''json"), true);
    assert.equal(ghBody.body.includes("```json"), false);

    // Ensure logs never leak token, message, contact, or raw IP
    const allLogs = logs.join("\n");
    assert.equal(allLogs.includes("ghp_secret_value"), false);
    assert.equal(allLogs.includes("切歌时偶尔没有声音"), false);
    assert.equal(allLogs.includes("user@example.com"), false);
    assert.match(allLogs, /"issueNumber":42/);
  });

  it("handles GitHub API failure cleanly without leaking token", async () => {
    globalThis.fetch = async () =>
      new Response("Bad credentials", { status: 401 });

    const res = await worker.fetch(
      makeRequest("/v1/feedback", { body: makeValidPayload() }),
      { GITHUB_TOKEN: "ghp_secret_value" },
    );
    assert.equal(res.status, 502);
    const data = await res.json();
    assert.equal(data.ok, false);
    assert.equal(JSON.stringify(data).includes("ghp_secret_value"), false);
    assert.equal(JSON.stringify(data).includes("Bad credentials"), false);
  });
});
