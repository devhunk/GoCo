import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { describe, it, beforeEach } from "node:test";
import { DatabaseSync } from "node:sqlite";
import worker, { FeedbackRateLimiter } from "./worker.js";
import {
  TELEMETRY_RATE_LIMIT_INSTALL_HOURLY,
  TELEMETRY_RATE_LIMIT_IP_DAILY,
  TELEMETRY_RATE_LIMIT_IP_HOURLY,
} from "./telemetry.js";
import { escapeHtml } from "./telemetry-dashboard.js";

const MIGRATION_SQL = readFileSync(new URL("./migrations/0001_telemetry.sql", import.meta.url), "utf8");
const textEncoder = new TextEncoder();

function createD1Mock() {
  const sqlite = new DatabaseSync(":memory:");
  sqlite.exec(MIGRATION_SQL);

  function makePrepared(sql, bound = []) {
    return {
      bind(...args) {
        return makePrepared(sql, args);
      },
      async all() {
        const stmt = sqlite.prepare(sql);
        const results = stmt.all(...bound);
        return { success: true, results, meta: { changes: 0 } };
      },
      async first(colName) {
        const stmt = sqlite.prepare(sql);
        const row = stmt.get(...bound);
        if (!row) return null;
        return colName ? row[colName] : row;
      },
      async run() {
        const stmt = sqlite.prepare(sql);
        const info = stmt.run(...bound);
        return {
          success: true,
          meta: {
            changes: Number(info.changes || 0),
            last_row_id: Number(info.lastInsertRowid || 0),
          },
        };
      },
      _execSync() {
        const stmt = sqlite.prepare(sql);
        const info = stmt.run(...bound);
        return {
          success: true,
          meta: {
            changes: Number(info.changes || 0),
            last_row_id: Number(info.lastInsertRowid || 0),
          },
        };
      },
    };
  }

  return {
    sqlite,
    prepare(sql) {
      return makePrepared(sql);
    },
    async batch(statements) {
      sqlite.exec("BEGIN");
      try {
        const results = [];
        for (const stmt of statements) {
          results.push(stmt._execSync());
        }
        sqlite.exec("COMMIT");
        return results;
      } catch (err) {
        sqlite.exec("ROLLBACK");
        throw err;
      }
    },
  };
}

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

function createSqliteDOStorage() {
  const sqlite = new DatabaseSync(":memory:");
  return {
    sqlite,
    sql: {
      exec(query, ...params) {
        const trimmed = query.trim();
        const stmt = sqlite.prepare(trimmed);
        if (/^SELECT/i.test(trimmed)) {
          const rows = stmt.all(...params);
          return {
            toArray: () => rows,
            [Symbol.iterator]: () => rows[Symbol.iterator](),
          };
        }
        stmt.run(...params);
        return {
          toArray: () => [],
          [Symbol.iterator]: () => [][Symbol.iterator](),
        };
      },
    },
    async blockConcurrencyWhile(fn) {
      return fn();
    },
  };
}

function createRateLimiterNamespace(storage) {
  const limiter = new FeedbackRateLimiter({ storage }, {});
  return {
    limiter,
    idFromName(name) {
      return name;
    },
    get() {
      return {
        fetch(url, init) {
          return limiter.fetch(new Request(url, init));
        },
      };
    },
  };
}

async function signTelemetryBody(rawBody, secret, timestamp = Math.floor(Date.now() / 1000)) {
  const key = await crypto.subtle.importKey(
    "raw",
    textEncoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign("HMAC", key, textEncoder.encode(`${timestamp}.${rawBody}`));
  const hex = Array.from(new Uint8Array(sig))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
  return {
    "X-GoCo-Timestamp": String(timestamp),
    "X-GoCo-Signature": `sha256=${hex}`,
  };
}

function makeInstallId(char = "a") {
  return char.repeat(64);
}

function makeEventId(n) {
  return n.toString(16).padStart(32, "0");
}

function makeBatchPayload({
  installId = makeInstallId("a"),
  platform = "ios",
  channel = "testflight",
  appVersion = "1.2.3",
  appBuild = "45",
  events,
} = {}) {
  const defaultEvents = [
    {
      event_id: makeEventId(1),
      session_id: makeEventId(100),
      name: "app_launch",
      occurred_at: new Date().toISOString(),
      properties: {
        cold_start: true,
        watch_paired: true,
        watch_app_installed: true,
        icloud_sync_enabled: false,
        connected_platforms: ["netease", "qq"],
        installed_plugin_count: 3,
        official_plugin_count: 2,
        custom_plugin_count: 1,
      },
    },
  ];
  return {
    schema_version: 1,
    install_id: installId,
    environment: {
      platform,
      app_version: appVersion,
      app_build: appBuild,
      git_commit: "abc1234",
      distribution_channel: channel,
      os_version: "iOS 18.2",
      device_model: "iPhone17,1",
      locale: "zh_CN",
      timezone: "Asia/Shanghai",
    },
    events: events || defaultEvents,
  };
}

async function makeSignedPost(bodyObj, {
  secret = "tl-secret",
  ip = "203.0.113.10",
  cf = { country: "CN", region: "Guangdong", city: "Shenzhen", asn: 4134, asOrganization: "Chinanet" },
  timestamp,
  extraHeaders = {},
  url = "https://feedback.goco.iodevo.com/v1/telemetry/events",
} = {}) {
  const rawBody = typeof bodyObj === "string" ? bodyObj : JSON.stringify(bodyObj);
  const sigHeaders = secret ? await signTelemetryBody(rawBody, secret, timestamp) : {};
  const req = new Request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "CF-Connecting-IP": ip,
      ...sigHeaders,
      ...extraHeaders,
    },
    body: rawBody,
  });
  Object.defineProperty(req, "cf", { value: cf, configurable: true });
  return req;
}

describe("GoCo telemetry config and ingestion", () => {
  let db;
  let kv;
  let doStorage;
  let env;

  beforeEach(() => {
    db = createD1Mock();
    kv = createMemoryKV();
    doStorage = createSqliteDOStorage();
    env = {
      TELEMETRY_DB: db,
      TELEMETRY_SIGNING_SECRET: "tl-secret",
      TELEMETRY_ADMIN_TOKEN: "admin-secret",
      RATE_LIMITER: createRateLimiterNamespace(doStorage),
      RATE_LIMIT_KV: kv,
    };
  });

  it("declares TELEMETRY_DB D1 binding in strict JSON wrangler.jsonc", () => {
    const raw = readFileSync(new URL("./wrangler.jsonc", import.meta.url), "utf8");
    const cfg = JSON.parse(raw);
    assert.deepEqual(cfg.d1_databases, [
      {
        binding: "TELEMETRY_DB",
        database_name: "goco-telemetry",
        database_id: "78add125-f11c-4a27-9234-484c3bbaa562",
        migrations_dir: "migrations",
      },
    ]);
  });

  it("rejects non-POST methods with 405 and never emits CORS headers", async () => {
    for (const method of ["GET", "OPTIONS", "PUT", "DELETE"]) {
      const res = await worker.fetch(
        new Request("https://feedback.goco.iodevo.com/v1/telemetry/events", { method }),
        env,
      );
      assert.equal(res.status, 405);
      assert.equal(res.headers.get("allow"), "POST");
      assert.equal(res.headers.get("access-control-allow-origin"), null);
    }
  });

  it("enforces HMAC auth, timestamp tolerance, secret override, 503 fail-closed, and unsigned opt-in", async () => {
    const body = makeBatchPayload();

    // Missing both secrets -> 503
    const res503 = await worker.fetch(
      await makeSignedPost(body, { secret: null }),
      { TELEMETRY_DB: db },
    );
    assert.equal(res503.status, 503);

    // ALLOW_UNSIGNED_TELEMETRY=true allows missing secret
    const resUnsigned = await worker.fetch(
      await makeSignedPost(body, { secret: null }),
      { TELEMETRY_DB: db, ALLOW_UNSIGNED_TELEMETRY: "true" },
    );
    assert.equal(resUnsigned.status, 202);
    assert.deepEqual(await resUnsigned.json(), { ok: true, accepted: 1, deduplicated: 0 });

    // Falls back to FEEDBACK_SIGNING_SECRET when TELEMETRY_SIGNING_SECRET unset
    const resFallback = await worker.fetch(
      await makeSignedPost(makeBatchPayload({ events: [{ ...body.events[0], event_id: makeEventId(2) }] }), {
        secret: "fb-secret",
      }),
      { TELEMETRY_DB: db, FEEDBACK_SIGNING_SECRET: "fb-secret" },
    );
    assert.equal(resFallback.status, 202);

    // TELEMETRY_SIGNING_SECRET overrides FEEDBACK_SIGNING_SECRET
    const resWrongOverride = await worker.fetch(
      await makeSignedPost(body, { secret: "fb-secret" }),
      { TELEMETRY_DB: db, TELEMETRY_SIGNING_SECRET: "tl-secret", FEEDBACK_SIGNING_SECRET: "fb-secret" },
    );
    assert.equal(resWrongOverride.status, 401);

    // Expired timestamp (>600s)
    const oldTs = Math.floor(Date.now() / 1000) - 601;
    const resExpired = await worker.fetch(await makeSignedPost(body, { timestamp: oldTs }), env);
    assert.equal(resExpired.status, 401);

    // Bad signature
    const resBadSig = await worker.fetch(
      await makeSignedPost(body, { extraHeaders: { "X-GoCo-Signature": `sha256=${"0".repeat(64)}` } }),
      env,
    );
    assert.equal(resBadSig.status, 401);

    // Valid signature with missing TELEMETRY_DB -> 503
    const resNoDb = await worker.fetch(
      await makeSignedPost(body),
      { TELEMETRY_SIGNING_SECRET: "tl-secret" },
    );
    assert.equal(resNoDb.status, 503);
  });

  it("enforces 128KB streaming body limit and 50-event batch cap", async () => {
    const oversized = JSON.stringify({ pad: "x".repeat(129 * 1024) });
    const stream = new ReadableStream({
      start(controller) {
        controller.enqueue(textEncoder.encode(oversized.slice(0, 70000)));
        controller.enqueue(textEncoder.encode(oversized.slice(70000)));
        controller.close();
      },
    });
    const sig = await signTelemetryBody(oversized, "tl-secret");
    const req = new Request("https://feedback.goco.iodevo.com/v1/telemetry/events", {
      method: "POST",
      headers: { "content-type": "application/json", ...sig },
      body: stream,
      duplex: "half",
    });
    const res413 = await worker.fetch(req, env);
    assert.equal(res413.status, 413);

    const tooMany = Array.from({ length: 51 }, (_, i) => ({
      event_id: makeEventId(i + 1),
      session_id: makeEventId(500),
      name: "session_end",
      occurred_at: new Date().toISOString(),
      properties: { duration_ms: 1000 },
    }));
    const res51 = await worker.fetch(await makeSignedPost(makeBatchPayload({ events: tooMany })), env);
    assert.equal(res51.status, 400);
  });

  it("accepts all 12 allowlisted events and rejects forbidden keys, unknown events/keys, bad types, and >128 chars", async () => {
    const now = new Date().toISOString();
    const all12 = [
      {
        event_id: makeEventId(10), session_id: makeEventId(900), name: "app_launch", occurred_at: now,
        properties: { cold_start: true, watch_paired: true, watch_app_installed: false, icloud_sync_enabled: true, connected_platforms: ["netease"], installed_plugin_count: 2, official_plugin_count: 1, custom_plugin_count: 1 },
      },
      {
        event_id: makeEventId(11), session_id: makeEventId(900), name: "session_end", occurred_at: now,
        properties: { duration_ms: 12000, duration_bucket: "10s_60s", tracks_started: 3, playback_errors: 1 },
      },
      {
        event_id: makeEventId(12), session_id: makeEventId(900), name: "playback_start", occurred_at: now,
        properties: { source_platform: "qq", delivery_mode: "stream_plugin_proxy", unblock_source: "none", plugin_id: "pl-1", plugin_origin: "custom", requested_quality: "flac", served_quality: "320k", is_trial: false, watch_route: "local", audio_output: "bluetooth_external" },
      },
      {
        event_id: makeEventId(13), session_id: makeEventId(900), name: "playback_complete", occurred_at: now,
        properties: { source_platform: "qq", delivery_mode: "stream_plugin_proxy", served_quality: "320k", completed: true, duration_bucket: "3m_5m", auto_upgraded: true },
      },
      {
        event_id: makeEventId(14), session_id: makeEventId(900), name: "playback_error", occurred_at: now,
        properties: { source_platform: "netease", delivery_mode: "stream_official", unblock_source: "", plugin_id: "", plugin_origin: "none", error_category: "timeout", is_terminal: true, retry_count: 2, watch_route: "remote_iphone" },
      },
      {
        event_id: makeEventId(15), session_id: makeEventId(900), name: "watch_transfer_result", occurred_at: now,
        properties: { outcome: "failed", channel: "watch_connectivity", source_platform: "netease", encoding: "aac", size_bucket: "5mb_10mb", duration_bucket: "3m_5m", failure_reason: "insufficient_space" },
      },
      {
        event_id: makeEventId(16), session_id: makeEventId(900), name: "sync_result", occurred_at: now,
        properties: { sync_type: "watch_playlists", direction: "bidirectional", outcome: "queued", error_category: "none", item_count_bucket: "10_50" },
      },
      {
        event_id: makeEventId(17), session_id: makeEventId(900), name: "plugin_action", occurred_at: now,
        properties: { action: "update", plugin_id: "pl-1", plugin_version: "2.0.0", previous_version: "1.9.0", plugin_origin: "official", plugin_state: "enabled", outcome: "success", error_category: "none" },
      },
      {
        event_id: makeEventId(18), session_id: makeEventId(900), name: "search_executed", occurred_at: now,
        properties: { scope: "all", target_platform: "all", search_tab: "songs", result_status: "hit", failed_provider_count: 0, latency_bucket: "200_500ms" },
      },
      {
        event_id: makeEventId(19), session_id: makeEventId(900), name: "lyrics_loaded", occurred_at: now,
        properties: { track_platform: "netease", requested_source: "amll", resolved_source: "amll", outcome: "hit", cache_hit: false, word_timed: true, has_translation: true, user_initiated: false, latency_bucket: "lt_200ms" },
      },
      {
        event_id: makeEventId(20), session_id: makeEventId(900), name: "update_prompt", occurred_at: now,
        properties: { action: "clicked_update", target_version: "1.3.0", update_channel: "testflight", outcome: "opened" },
      },
      {
        event_id: makeEventId(21), session_id: makeEventId(900), name: "feedback_funnel", occurred_at: now,
        properties: { action: "submitted", category: "playback", include_run_log: true, error_category: "none" },
      },
    ];

    const resOk = await worker.fetch(await makeSignedPost(makeBatchPayload({ events: all12 })), env);
    assert.equal(resOk.status, 202);
    assert.deepEqual(await resOk.json(), { ok: true, accepted: 12, deduplicated: 0 });

    const badCases = [
      // Forbidden key (uppercase variant)
      { event_id: makeEventId(30), session_id: makeEventId(900), name: "search_executed", occurred_at: now, properties: { Query: "secret song" } },
      // Forbidden key nested
      { event_id: makeEventId(31), session_id: makeEventId(900), name: "playback_start", occurred_at: now, properties: { source_platform: "qq", extra: { download_url: "https://x" } } },
      // Forbidden keys token / artist / cookie / uid
      { event_id: makeEventId(32), session_id: makeEventId(900), name: "playback_start", occurred_at: now, properties: { artist: "someone" } },
      { event_id: makeEventId(33), session_id: makeEventId(900), name: "playback_start", occurred_at: now, properties: { token: "abc" } },
      // Unknown event
      { event_id: makeEventId(34), session_id: makeEventId(900), name: "unknown_event", occurred_at: now, properties: {} },
      // Unknown property key
      { event_id: makeEventId(35), session_id: makeEventId(900), name: "session_end", occurred_at: now, properties: { extra_field: 1 } },
      // Wrong value type (float instead of int, string instead of bool)
      { event_id: makeEventId(36), session_id: makeEventId(900), name: "session_end", occurred_at: now, properties: { duration_ms: 1.5 } },
      { event_id: makeEventId(37), session_id: makeEventId(900), name: "app_launch", occurred_at: now, properties: { cold_start: "yes" } },
      // Invalid enum
      { event_id: makeEventId(38), session_id: makeEventId(900), name: "playback_error", occurred_at: now, properties: { error_category: "made_up" } },
      // Oversized string > 128 chars
      { event_id: makeEventId(39), session_id: makeEventId(900), name: "playback_start", occurred_at: now, properties: { source_platform: "a".repeat(129) } },
      // connected_platforms > 16 items
      { event_id: makeEventId(40), session_id: makeEventId(900), name: "app_launch", occurred_at: now, properties: { connected_platforms: Array.from({ length: 17 }, (_, i) => `p${i}`) } },
    ];

    for (const badEvent of badCases) {
      const res = await worker.fetch(await makeSignedPost(makeBatchPayload({ events: [badEvent] })), env);
      assert.equal(res.status, 400, `Expected 400 for ${JSON.stringify(badEvent)}`);
    }
  });

  it("deduplicates event_ids within and across batches and preserves accurate counts and raw IP/geo", async () => {
    const now = new Date().toISOString();
    const e1 = { event_id: "550e8400-e29b-41d4-a716-446655440000", session_id: makeEventId(10), name: "app_launch", occurred_at: now, properties: { cold_start: true, watch_paired: true, watch_app_installed: true, connected_platforms: ["netease"], installed_plugin_count: 4 } };
    const e2 = { event_id: makeEventId(2), session_id: makeEventId(10), name: "playback_start", occurred_at: now, properties: { source_platform: "netease", delivery_mode: "stream_official" } };

    // Duplicate inside the same batch
    const res1 = await worker.fetch(
      await makeSignedPost(makeBatchPayload({ events: [e1, e1, e2] }), {
        ip: "198.51.100.42",
        cf: { country: "JP", region: "Tokyo", city: "Shibuya", asn: 17676, asOrganization: "SoftBank" },
      }),
      env,
    );
    assert.equal(res1.status, 202);
    assert.deepEqual(await res1.json(), { ok: true, accepted: 2, deduplicated: 1 });

    // Retry same batch + 1 new event in a new session (non-launch event must not wipe app_launch snapshot)
    const e3 = { event_id: makeEventId(3), session_id: makeEventId(11), name: "playback_complete", occurred_at: now, properties: { source_platform: "netease", completed: true } };
    const res2 = await worker.fetch(
      await makeSignedPost(makeBatchPayload({ events: [e1, e2, e3] }), {
        ip: "198.51.100.42",
        cf: { country: "JP", region: "Tokyo", city: "Shibuya", asn: 17676, asOrganization: "SoftBank" },
      }),
      env,
    );
    assert.equal(res2.status, 202);
    assert.deepEqual(await res2.json(), { ok: true, accepted: 1, deduplicated: 2 });

    // Replaying pure duplicates must not increment counters
    const res3 = await worker.fetch(await makeSignedPost(makeBatchPayload({ events: [e1, e2] })), env);
    assert.equal(res3.status, 202);
    assert.deepEqual(await res3.json(), { ok: true, accepted: 0, deduplicated: 2 });

    const install = db.sqlite.prepare("SELECT * FROM telemetry_installs WHERE install_id = ?").get(makeInstallId("a"));
    assert.equal(install.event_count, 3);
    assert.equal(install.watch_paired, 1);
    assert.equal(install.watch_app_installed, 1);
    assert.equal(install.installed_plugin_count, 4);
    assert.equal(install.last_ip, "198.51.100.42");
    assert.equal(install.last_country, "JP");
    assert.equal(install.last_region, "Tokyo");
    assert.equal(install.last_city, "Shibuya");
    assert.equal(install.last_asn, 17676);
    assert.equal(install.last_as_org, "SoftBank");

    const da = db.sqlite.prepare("SELECT * FROM telemetry_daily_active WHERE install_id = ?").get(makeInstallId("a"));
    assert.equal(da.events_count, 3);
    assert.equal(da.sessions_count, 2);
  });

  it("enforces telemetry rate limits via DO SQLite, DO storage fallback, and KV fallback without affecting feedback quotas", async () => {
    const nowSeconds = Math.floor(Date.now() / 1000);

    // Pre-consume feedback quota inside the same DO to ensure namespaces stay isolated.
    const fbRes = await env.RATE_LIMITER.get("global").fetch("https://rate-limiter/reserve", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        ipHash: "ip-hash-1",
        cidHash: "cid-hash-1",
        dedupHash: "dedup-1",
        sigHash: "sig-1",
        nowSeconds,
      }),
    });
    assert.equal(fbRes.status, 200);

    // Hit per-install limit (60/hr) via SQLite DO
    const stub = env.RATE_LIMITER.get("global");
    for (let i = 0; i < TELEMETRY_RATE_LIMIT_INSTALL_HOURLY; i += 1) {
      const r = await stub.fetch("https://rate-limiter/telemetry-check", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ ipHash: "ip-hash-1", installHash: "ins-a", nowSeconds }),
      });
      assert.equal(r.status, 200);
    }
    const blockedInstall = await stub.fetch("https://rate-limiter/telemetry-check", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ ipHash: "ip-hash-1", installHash: "ins-a", nowSeconds }),
    });
    assert.equal(blockedInstall.status, 429);

    // Feedback quota is still unaffected (can reserve 4 more up to IP hourly=5)
    const fbRes2 = await env.RATE_LIMITER.get("global").fetch("https://rate-limiter/reserve", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        ipHash: "ip-hash-1",
        cidHash: "cid-hash-1",
        dedupHash: "dedup-2",
        sigHash: "sig-2",
        nowSeconds,
      }),
    });
    assert.equal(fbRes2.status, 200);

    // Hit per-IP hourly limit (240/hr) across distinct installs using ctx.storage fallback
    const memDo = createRateLimiterNamespace(createMemoryDOStorage());
    const memStub = memDo.get("global");
    for (let i = 0; i < TELEMETRY_RATE_LIMIT_IP_HOURLY; i += 1) {
      const r = await memStub.fetch("https://rate-limiter/telemetry-check", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ ipHash: "ip-flood", installHash: `ins-${i}`, nowSeconds }),
      });
      assert.equal(r.status, 200);
    }
    const blockedIpHour = await memStub.fetch("https://rate-limiter/telemetry-check", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ ipHash: "ip-flood", installHash: "ins-overflow", nowSeconds }),
    });
    assert.equal(blockedIpHour.status, 429);

    // Verify daily IP limit (1000/day) across hours in SQLite DO
    const dayDo = createRateLimiterNamespace(createSqliteDOStorage());
    const dayStub = dayDo.get("global");
    const dayStart = Math.floor(nowSeconds / 86400) * 86400;
    for (let i = 0; i < TELEMETRY_RATE_LIMIT_IP_DAILY; i += 1) {
      const hourOffset = Math.floor(i / 50) * 3600;
      const r = await dayStub.fetch("https://rate-limiter/telemetry-check", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ ipHash: "ip-day", installHash: `ins-d-${i}`, nowSeconds: dayStart + hourOffset }),
      });
      assert.equal(r.status, 200);
    }
    const blockedDay = await dayStub.fetch("https://rate-limiter/telemetry-check", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ ipHash: "ip-day", installHash: "ins-d-over", nowSeconds: dayStart + 21 * 3600 }),
    });
    assert.equal(blockedDay.status, 429);

    // KV fallback when RATE_LIMITER is absent
    const kvEnv = {
      TELEMETRY_DB: db,
      TELEMETRY_SIGNING_SECRET: "tl-secret",
      RATE_LIMIT_KV: createMemoryKV(),
    };
    const kvOk = await worker.fetch(await makeSignedPost(makeBatchPayload()), kvEnv);
    assert.equal(kvOk.status, 202);
    assert.ok([...kvEnv.RATE_LIMIT_KV.store.keys()].every((k) => k.startsWith("tl:")));

    // Confirm KV fallback blocks at 60/hr for same install
    for (let i = 1; i < TELEMETRY_RATE_LIMIT_INSTALL_HOURLY; i += 1) {
      const r = await worker.fetch(
        await makeSignedPost(makeBatchPayload({ events: [{ ...makeBatchPayload().events[0], event_id: makeEventId(1000 + i) }] })),
        kvEnv,
      );
      assert.equal(r.status, 202);
    }
    const kvBlocked = await worker.fetch(await makeSignedPost(makeBatchPayload()), kvEnv);
    assert.equal(kvBlocked.status, 429);
  });
});

describe("GoCo telemetry admin auth, analytics APIs, and dashboard", () => {
  let db;
  let env;

  function utcDay(deltaDays = 0) {
    const dt = new Date();
    dt.setUTCHours(0, 0, 0, 0);
    dt.setUTCDate(dt.getUTCDate() + deltaDays);
    return dt.toISOString().slice(0, 10);
  }

  beforeEach(() => {
    db = createD1Mock();
    env = {
      TELEMETRY_DB: db,
      TELEMETRY_SIGNING_SECRET: "tl-secret",
      TELEMETRY_ADMIN_TOKEN: "admin-secret",
    };
  });

  it("handles admin auth: 503 unconfigured, login cookie with Secure on https, header auth, override, tamper rejection, logout", async () => {
    // 503 when neither token configured
    const res503 = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/overview"),
      { TELEMETRY_DB: db },
    );
    assert.equal(res503.status, 503);

    // Unauthenticated -> 401
    const res401 = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/overview"),
      env,
    );
    assert.equal(res401.status, 401);

    // TELEMETRY_ADMIN_TOKEN overrides FEEDBACK_ADMIN_TOKEN
    const overrideEnv = { ...env, FEEDBACK_ADMIN_TOKEN: "legacy-admin" };
    const resLegacyDenied = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/overview", {
        headers: { "X-GoCo-Admin-Token": "legacy-admin" },
      }),
      overrideEnv,
    );
    assert.equal(resLegacyDenied.status, 401);

    // Valid header auth -> 200
    const resHeaderOk = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/overview", {
        headers: { "X-GoCo-Admin-Token": "admin-secret" },
      }),
      overrideEnv,
    );
    assert.equal(resHeaderOk.status, 200);

    // Wrong login -> 401
    const resBadLogin = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ token: "wrong" }),
      }),
      env,
    );
    assert.equal(resBadLogin.status, 401);

    // HTTPS login sets Secure HttpOnly SameSite=Strict cookie
    const resHttpsLogin = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ token: "admin-secret" }),
      }),
      env,
    );
    assert.equal(resHttpsLogin.status, 200);
    const httpsCookie = resHttpsLogin.headers.get("set-cookie");
    assert.match(httpsCookie, /goco_telemetry_session=v1\./);
    assert.match(httpsCookie, /HttpOnly/);
    assert.match(httpsCookie, /SameSite=Strict/);
    assert.match(httpsCookie, /Path=\//);
    assert.match(httpsCookie, /Max-Age=43200/);
    assert.match(httpsCookie, /Secure/);

    const cookiePair = httpsCookie.split(";")[0];

    // Cookie authenticates admin endpoints
    const resCookieOk = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/overview", {
        headers: { cookie: cookiePair },
      }),
      env,
    );
    assert.equal(resCookieOk.status, 200);

    // Tampered cookie rejected
    const resTampered = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/overview", {
        headers: { cookie: `${cookiePair.slice(0, -1)}${cookiePair.endsWith("0") ? "1" : "0"}` },
      }),
      env,
    );
    assert.equal(resTampered.status, 401);

    // HTTP login omits Secure attribute
    const resHttpLogin = await worker.fetch(
      new Request("http://127.0.0.1:8787/v1/admin/telemetry/login", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ token: "admin-secret" }),
      }),
      env,
    );
    assert.equal(resHttpLogin.status, 200);
    const httpCookie = resHttpLogin.headers.get("set-cookie");
    assert.doesNotMatch(httpCookie, /;\s*Secure\b/);

    // Logout clears cookie
    const resLogout = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/logout", {
        method: "POST",
      }),
      env,
    );
    assert.equal(resLogout.status, 200);
    assert.match(resLogout.headers.get("set-cookie"), /Max-Age=0/);
  });

  it("supports isolated TELEMETRY_DASHBOARD_PASSWORD login and KV brute-force throttling", async () => {
    const kv = createMemoryKV();
    const pwdEnv = {
      TELEMETRY_DB: db,
      TELEMETRY_SIGNING_SECRET: "tl-secret",
      TELEMETRY_DASHBOARD_PASSWORD: "dash-password-strong",
      FEEDBACK_ADMIN_TOKEN: "feedback-only-token",
      RATE_LIMIT_KV: kv,
    };

    // Logging in with FEEDBACK_ADMIN_TOKEN fails when TELEMETRY_DASHBOARD_PASSWORD is set
    const resIsolated = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
        method: "POST",
        headers: { "content-type": "application/json", "CF-Connecting-IP": "203.0.113.10" },
        body: JSON.stringify({ password: "feedback-only-token" }),
      }),
      pwdEnv,
    );
    assert.equal(resIsolated.status, 401);

    // Password login succeeds and sets cookie accepted by admin API
    const resPwdLogin = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
        method: "POST",
        headers: { "content-type": "application/json", "CF-Connecting-IP": "203.0.113.10" },
        body: JSON.stringify({ password: "dash-password-strong" }),
      }),
      pwdEnv,
    );
    assert.equal(resPwdLogin.status, 200);
    const cookieHeader = resPwdLogin.headers.get("set-cookie");
    assert.match(cookieHeader, /HttpOnly/);
    assert.match(cookieHeader, /SameSite=Strict/);
    assert.match(cookieHeader, /Path=\//);
    assert.match(cookieHeader, /Max-Age=43200/);
    assert.match(cookieHeader, /Secure/);

    const cookiePair = cookieHeader.split(";")[0];
    const resOverview = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/overview", {
        headers: { cookie: cookiePair },
      }),
      pwdEnv,
    );
    assert.equal(resOverview.status, 200);

    // 10 consecutive failures trigger 429 on the 11th attempt (same IP)
    for (let i = 0; i < 10; i += 1) {
      const failRes = await worker.fetch(
        new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
          method: "POST",
          headers: { "content-type": "application/json", "CF-Connecting-IP": "198.51.100.77" },
          body: JSON.stringify({ password: "wrong" }),
        }),
        pwdEnv,
      );
      assert.equal(failRes.status, 401);
    }
    const throttledRes = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
        method: "POST",
        headers: { "content-type": "application/json", "CF-Connecting-IP": "198.51.100.77" },
        body: JSON.stringify({ password: "dash-password-strong" }),
      }),
      pwdEnv,
    );
    assert.equal(throttledRes.status, 429);
    assert.equal(throttledRes.headers.get("retry-after"), "900");

    // Different IP still succeeds
    const otherIpOk = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
        method: "POST",
        headers: { "content-type": "application/json", "CF-Connecting-IP": "198.51.100.88" },
        body: JSON.stringify({ password: "dash-password-strong" }),
      }),
      pwdEnv,
    );
    assert.equal(otherIpOk.status, 200);

    // Successful login clears prior failure counter for that IP
    await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
        method: "POST",
        headers: { "content-type": "application/json", "CF-Connecting-IP": "198.51.100.99" },
        body: JSON.stringify({ password: "wrong" }),
      }),
      pwdEnv,
    );
    const resetOk = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
        method: "POST",
        headers: { "content-type": "application/json", "CF-Connecting-IP": "198.51.100.99" },
        body: JSON.stringify({ password: "dash-password-strong" }),
      }),
      pwdEnv,
    );
    assert.equal(resetOk.status, 200);
    assert.equal(kv.store.size, 1); // only 198.51.100.77 remains locked
  });

  it("enforces atomic RATE_LIMITER DO brute-force protection for admin login", async () => {
    const isolatedKV = createMemoryKV();
    const doEnv = {
      TELEMETRY_DB: db,
      TELEMETRY_SIGNING_SECRET: "tl-secret",
      TELEMETRY_DASHBOARD_PASSWORD: "dash-password-strong",
      RATE_LIMITER: createRateLimiterNamespace(createSqliteDOStorage()),
      RATE_LIMIT_KV: isolatedKV,
    };

    const attempts = await Promise.all(
      Array.from({ length: 20 }, () =>
        worker.fetch(
          new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
            method: "POST",
            headers: { "content-type": "application/json", "CF-Connecting-IP": "198.51.100.200" },
            body: JSON.stringify({ password: "wrong" }),
          }),
          doEnv,
        ),
      ),
    );
    const statuses = attempts.map((r) => r.status);
    assert.equal(statuses.filter((s) => s === 401).length, 10);
    assert.equal(statuses.filter((s) => s === 429).length, 10);
    assert.equal(isolatedKV.store.size, 0);

    // Same IP is locked out even with the valid password
    const lockedOk = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
        method: "POST",
        headers: { "content-type": "application/json", "CF-Connecting-IP": "198.51.100.200" },
        body: JSON.stringify({ password: "dash-password-strong" }),
      }),
      doEnv,
    );
    assert.equal(lockedOk.status, 429);
    assert.ok(Number(lockedOk.headers.get("retry-after")) >= 1);

    // Different IP still succeeds and rolls back its reserved slot
    const otherOk = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
        method: "POST",
        headers: { "content-type": "application/json", "CF-Connecting-IP": "198.51.100.201" },
        body: JSON.stringify({ password: "dash-password-strong" }),
      }),
      doEnv,
    );
    assert.equal(otherOk.status, 200);

    // DO failure fails closed with 503
    const brokenDoEnv = {
      ...doEnv,
      RATE_LIMITER: {
        idFromName: (name) => name,
        get: () => ({ fetch: async () => { throw new Error("do down"); } }),
      },
    };
    const failClosed = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
        method: "POST",
        headers: { "content-type": "application/json", "CF-Connecting-IP": "198.51.100.202" },
        body: JSON.stringify({ password: "dash-password-strong" }),
      }),
      brokenDoEnv,
    );
    assert.equal(failClosed.status, 503);
  });

  it("computes overview/retention/features/events/ips accurately and excludes debug under channel=prod", async () => {
    const today = utcDay(0);
    const d1Ago = utcDay(-1);
    const d7Ago = utcDay(-7);
    const d30Ago = utcDay(-30);
    const d29Ago = utcDay(-29);
    const d23Ago = utcDay(-23);

    // Seed historical installs & daily active for D1, D7, D30 cohort retention
    const insertInst = db.sqlite.prepare(
      `INSERT INTO telemetry_installs (
        install_id, platform, first_seen_at, last_seen_at, first_seen_day,
        last_app_version, last_app_build, last_distribution_channel,
        last_os_version, last_device_model, last_locale, last_timezone,
        last_ip, last_country, last_region, last_city, last_asn, last_as_org,
        event_count
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    );
    const insertDA = db.sqlite.prepare(
      `INSERT INTO telemetry_daily_active (
        day, install_id, platform, app_version, distribution_channel, country, ip,
        sessions_count, events_count, first_seen_at, last_seen_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    );

    const idRet = makeInstallId("1");
    const idDebug = makeInstallId("d");
    const idWatch = makeInstallId("2");

    // idRet installed 30 days ago (appstore) and returned on D+1, D+7, D+30 (today)
    insertInst.run(idRet, "ios", `${d30Ago}T01:00:00Z`, `${today}T01:00:00Z`, d30Ago, "1.2.0", "20", "appstore", "iOS 18.2", "iPhone16,1", "zh_CN", "Asia/Shanghai", "203.0.113.1", "CN", "Shanghai", "Shanghai", 4812, "China Telecom", 4);
    insertDA.run(d30Ago, idRet, "ios", "1.2.0", "appstore", "CN", "203.0.113.1", 1, 1, `${d30Ago}T01:00:00Z`, `${d30Ago}T01:00:00Z`);
    insertDA.run(d29Ago, idRet, "ios", "1.2.0", "appstore", "CN", "203.0.113.1", 1, 1, `${d29Ago}T01:00:00Z`, `${d29Ago}T01:00:00Z`);
    insertDA.run(d23Ago, idRet, "ios", "1.2.0", "appstore", "CN", "203.0.113.1", 1, 1, `${d23Ago}T01:00:00Z`, `${d23Ago}T01:00:00Z`);
    insertDA.run(today, idRet, "ios", "1.2.0", "appstore", "CN", "203.0.113.1", 1, 1, `${today}T01:00:00Z`, `${today}T01:00:00Z`);

    // idWatch installed 7 days ago (testflight), NOT retained on today
    insertInst.run(idWatch, "watchos", `${d7Ago}T01:00:00Z`, `${d7Ago}T01:00:00Z`, d7Ago, "1.2.0", "20", "testflight", "watchOS 11", "Watch7,5", "zh_CN", "Asia/Shanghai", "203.0.113.2", "US", "CA", "SF", 13335, "Cloudflare", 1);
    insertDA.run(d7Ago, idWatch, "watchos", "1.2.0", "testflight", "US", "203.0.113.2", 1, 1, `${d7Ago}T01:00:00Z`, `${d7Ago}T01:00:00Z`);

    // Ingest live events: prod (idRet) + debug (idDebug)
    const now = new Date().toISOString();
    await worker.fetch(
      await makeSignedPost(
        makeBatchPayload({
          installId: idRet,
          platform: "ios",
          channel: "appstore",
          appVersion: "1.2.0",
          events: [
            { event_id: makeEventId(50), session_id: makeEventId(1), name: "playback_start", occurred_at: now, properties: { source_platform: "netease", delivery_mode: "stream_official", served_quality: "flac" } },
            { event_id: makeEventId(51), session_id: makeEventId(1), name: "playback_start", occurred_at: now, properties: { source_platform: "qq", delivery_mode: "stream_unblock", served_quality: "320k" } },
            { event_id: makeEventId(52), session_id: makeEventId(1), name: "playback_complete", occurred_at: now, properties: { source_platform: "netease", completed: true } },
            { event_id: makeEventId(53), session_id: makeEventId(1), name: "playback_error", occurred_at: now, properties: { source_platform: "qq", error_category: "timeout", is_terminal: true } },
            { event_id: makeEventId(54), session_id: makeEventId(1), name: "watch_transfer_result", occurred_at: now, properties: { outcome: "stored", channel: "watch_connectivity" } },
            { event_id: makeEventId(55), session_id: makeEventId(1), name: "watch_transfer_result", occurred_at: now, properties: { outcome: "failed", channel: "watch_direct_download", failure_reason: "network" } },
            { event_id: makeEventId(56), session_id: makeEventId(1), name: "sync_result", occurred_at: now, properties: { sync_type: "icloud_config", direction: "push", outcome: "success" } },
            { event_id: makeEventId(57), session_id: makeEventId(1), name: "plugin_action", occurred_at: now, properties: { action: "install", plugin_id: "p-qq", plugin_version: "1.0.0", plugin_origin: "official", outcome: "success" } },
            { event_id: makeEventId(58), session_id: makeEventId(1), name: "search_executed", occurred_at: now, properties: { scope: "all", result_status: "hit", latency_bucket: "lt_200ms" } },
            { event_id: makeEventId(59), session_id: makeEventId(1), name: "lyrics_loaded", occurred_at: now, properties: { resolved_source: "amll", outcome: "hit" } },
            { event_id: makeEventId(60), session_id: makeEventId(1), name: "update_prompt", occurred_at: now, properties: { action: "shown", update_channel: "appstore", outcome: "shown" } },
            { event_id: makeEventId(61), session_id: makeEventId(1), name: "feedback_funnel", occurred_at: now, properties: { action: "center_opened", category: "playback" } },
          ],
        }),
        { ip: "203.0.113.1", cf: { country: "CN", region: "Shanghai", city: "Shanghai", asn: 4812, asOrganization: "China Telecom" } },
      ),
      env,
    );

    await worker.fetch(
      await makeSignedPost(
        makeBatchPayload({
          installId: idDebug,
          platform: "ios",
          channel: "debug",
          events: [
            { event_id: makeEventId(90), session_id: makeEventId(9), name: "playback_error", occurred_at: now, properties: { source_platform: "qq", error_category: "decode_or_codec" } },
          ],
        }),
        { ip: "198.51.100.99", cf: { country: "DE", region: "HE", city: "Frankfurt", asn: 24940, asOrganization: "Hetzner" } },
      ),
      env,
    );

    const authHeaders = { "X-GoCo-Admin-Token": "admin-secret" };

    // Overview default channel=prod excludes debug
    const overviewProd = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/overview?days=30", { headers: authHeaders }), env)
    ).json();
    assert.equal(overviewProd.ok, true);
    assert.equal(overviewProd.filters.channel, "prod");
    assert.equal(overviewProd.kpis.total_installs, 2);
    assert.equal(overviewProd.kpis.dau, 1);
    assert.equal(overviewProd.kpis.wau, 1);
    assert.equal(overviewProd.kpis.mau, 2);
    assert.equal(overviewProd.kpis.total_events, 12);
    assert.equal(overviewProd.daily_trend.length, 30);
    assert.deepEqual(overviewProd.retention.d1, { eligible: 2, retained: 1, rate: 0.5 });
    assert.deepEqual(overviewProd.retention.d7, { eligible: 2, retained: 1, rate: 0.5 });
    assert.deepEqual(overviewProd.retention.d30, { eligible: 1, retained: 1, rate: 1 });
    assert.ok(!overviewProd.distributions.channel.some((r) => r.key === "debug"));

    // Overview channel=all includes debug
    const overviewAll = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/overview?days=30&channel=all", { headers: authHeaders }), env)
    ).json();
    assert.equal(overviewAll.kpis.total_installs, 3);
    assert.equal(overviewAll.kpis.dau, 2);
    assert.equal(overviewAll.kpis.total_events, 13);

    // Features (prod)
    const features = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/features?days=30&channel=prod", { headers: authHeaders }), env)
    ).json();
    assert.equal(features.playback.starts, 2);
    assert.equal(features.playback.completes, 1);
    assert.equal(features.playback.errors, 1);
    assert.equal(features.playback.error_rate, 0.5);
    assert.equal(features.playback.top_error_categories[0].key, "timeout");
    assert.equal(features.watch_transfer.total, 2);
    assert.equal(features.watch_transfer.stored, 1);
    assert.equal(features.watch_transfer.failed, 1);
    assert.equal(features.watch_transfer.success_rate, 0.5);
    assert.equal(features.watch_transfer.by_failure_reason[0].key, "network");
    assert.equal(features.sync.total, 1);
    assert.equal(features.plugins.top_plugins[0].plugin_id, "p-qq");
    assert.equal(features.search.total, 1);
    assert.equal(features.lyrics.by_resolved_source[0].key, "amll");
    assert.equal(features.update_prompt.total, 1);
    assert.equal(features.feedback_funnel.total, 1);

    // Events pagination & filtering
    const evRes = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/events?days=30&limit=999&offset=0&ip=203.0.113.1", { headers: authHeaders }), env)
    ).json();
    assert.equal(evRes.limit, 200);
    assert.equal(evRes.total, 12);
    assert.equal(evRes.events.length, 12);
    assert.ok(evRes.events.every((e) => e.distribution_channel !== "debug"));

    // IPs aggregation (prod excludes debug IP)
    const ipsProd = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/ips?days=30", { headers: authHeaders }), env)
    ).json();
    assert.equal(ipsProd.total, 1);
    assert.equal(ipsProd.ips[0].ip, "203.0.113.1");
    assert.equal(ipsProd.ips[0].country, "CN");
    assert.equal(ipsProd.ips[0].asn, 4812);
    assert.equal(ipsProd.ips[0].as_org, "China Telecom");
    assert.equal(ipsProd.ips[0].unique_installs, 1);
    assert.equal(ipsProd.ips[0].event_count, 12);
    assert.equal(ipsProd.ips[0].error_count, 2); // playback_error + watch_transfer_result failed

    const ipsDebug = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/ips?days=30&channel=debug", { headers: authHeaders }), env)
    ).json();
    assert.equal(ipsDebug.total, 1);
    assert.equal(ipsDebug.ips[0].ip, "198.51.100.99");

    // Verify unused vars lint doesn't complain
    assert.ok(d1Ago);
  });

  it("serves hardened single-page dashboard HTML without external CDNs and escapes HTML", async () => {
    const res = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/admin/telemetry", { method: "GET" }),
      env,
    );
    assert.equal(res.status, 200);
    assert.match(res.headers.get("content-type"), /^text\/html/);
    assert.equal(res.headers.get("x-frame-options"), "DENY");
    assert.equal(res.headers.get("x-content-type-options"), "nosniff");
    assert.equal(res.headers.get("cache-control"), "no-store");
    assert.equal(res.headers.get("x-robots-tag"), "noindex, nofollow");
    assert.equal(res.headers.get("access-control-allow-origin"), null);

    const csp = res.headers.get("content-security-policy") || "";
    assert.match(csp, /default-src 'none'/);
    assert.match(csp, /script-src 'nonce-[0-9a-f]{32}'/);
    assert.match(csp, /frame-ancestors 'none'/);

    const html = await res.text();
    assert.doesNotMatch(html, /<script[^>]+src=/i);
    assert.doesNotMatch(html, /<link[^>]+href=/i);
    assert.doesNotMatch(html, /cdn\.|googleapis|unpkg|jsdelivr/i);
    assert.doesNotMatch(html, /\.innerHTML\b|document\.write\b/i);
    assert.match(html, /id="admin-password-input"/);
    assert.match(html, /管理密码/);
    assert.match(html, /authenticated:\s*false/);
    assert.match(html, /id="health-banner"/);
    assert.match(html, /id="tab-stability"/);
    assert.match(html, /id="tab-users"/);
    assert.match(html, /id="tab-inspect"/);
    assert.match(html, /id="trend-metric-switch"/);
    assert.doesNotMatch(html, /\son(?:click|change|submit|input)=/i);
    assert.doesNotMatch(html, /\beval\s*\(/);

    // Authenticated dashboard renders authenticated: true
    const loginRes = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/login", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ token: "admin-secret" }),
      }),
      env,
    );
    const cookie = loginRes.headers.get("set-cookie").split(";")[0];
    const authPage = await (
      await worker.fetch(
        new Request("https://feedback.goco.iodevo.com/admin/telemetry", { headers: { cookie } }),
        env,
      )
    ).text();
    assert.match(authPage, /authenticated:\s*true/);

    // Escape helper check
    assert.equal(
      escapeHtml(`<script>alert("x" & 'y')</script>`),
      "&lt;script&gt;alert(&quot;x&quot; &amp; &#39;y&#39;)&lt;/script&gt;",
    );

    // New modular dashboard checks: sidebar, theme switcher, releases, china heatmap, inspector drawer
    assert.match(html, /id="tab-releases"/);
    assert.match(html, /id="filter-version"/);
    assert.match(html, /id="theme-switch"/);
    assert.match(html, /id="china-map-stage"/);
    assert.match(html, /id="inspector-drawer"/);
    assert.match(html, /id="subview-installs"/);
    assert.match(html, /window\.__GOCO_CHINA_MAP__/);

    // Verify embedded inline script compiles cleanly with zero syntax errors
    const scriptMatch = /<script nonce="[0-9a-f]{32}">([\s\S]*?)<\/script>/.exec(html);
    assert.ok(scriptMatch, "inline script must exist");
    assert.doesNotThrow(() => new Function(scriptMatch[1]));
    assert.match(scriptMatch[1], /"code":"HK"/);
    assert.match(scriptMatch[1], /"code":"MO"/);
    assert.match(scriptMatch[1], /"code":"TW"/);
    assert.match(scriptMatch[1], /"code":"BJ"/);
    assert.match(scriptMatch[1], /"code":"GD"/);
  });

  it("supports version filtering, overview deltas/ecosystem/geo_summary, releases, geo heatmap, and installs drilldown", async () => {
    const today = utcDay(0);
    const d1Ago = utcDay(-1);
    const d3Ago = utcDay(-3);
    const d7Ago = utcDay(-7);
    const prevDay = utcDay(-8); // Inside previous 7-day window [today-13 .. today-7]
    const now = new Date().toISOString();

    const insertInst = db.sqlite.prepare(
      `INSERT INTO telemetry_installs (
        install_id, platform, first_seen_at, last_seen_at, first_seen_day,
        last_app_version, last_app_build, last_distribution_channel,
        last_os_version, last_device_model, last_locale, last_timezone,
        last_ip, last_country, last_region, last_city, last_asn, last_as_org,
        watch_paired, watch_app_installed, connected_platforms_json, installed_plugin_count,
        event_count
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    );
    const insertDA = db.sqlite.prepare(
      `INSERT INTO telemetry_daily_active (
        day, install_id, platform, app_version, distribution_channel, country, ip,
        sessions_count, events_count, first_seen_at, last_seen_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    );

    const idA = makeInstallId("a");
    const idB = makeInstallId("b");
    const idHK = makeInstallId("c");
    const idTW = makeInstallId("e");
    const idUS = makeInstallId("f");
    const idMO = makeInstallId("9");

    // Seed installs across versions, China provinces (incl. English/Chinese/SAR/TW) and overseas
    insertInst.run(idA, "ios", `${d7Ago}T01:00:00Z`, `${today}T01:00:00Z`, d7Ago, "2.0.0", "200", "appstore", "iOS 18.2", "iPhone16,2", "zh_CN", "Asia/Shanghai", "203.0.113.10", "CN", "Guangdong Province", "Shenzhen", 4134, "China Telecom", 1, 1, JSON.stringify(["netease", "qq"]), 2, 0);
    insertInst.run(idB, "ios", `${prevDay}T01:00:00Z`, `${d1Ago}T01:00:00Z`, prevDay, "1.9.0", "190", "appstore", "iOS 17.6", "iPhone15,2", "zh_CN", "Asia/Shanghai", "203.0.113.11", "CN", "北京市", "Beijing", 4808, "China Unicom", 0, 0, JSON.stringify(["qq"]), 0, 0);
    insertInst.run(idHK, "ios", `${d3Ago}T01:00:00Z`, `${today}T01:00:00Z`, d3Ago, "2.0.0", "200", "testflight", "iOS 18.1", "iPhone16,1", "zh_HK", "Asia/Hong_Kong", "203.0.113.12", "HK", "", "Hong Kong", 4515, "HKT", 1, 0, JSON.stringify(["qishui"]), 4, 0);
    insertInst.run(idTW, "ios", `${d3Ago}T01:00:00Z`, `${d3Ago}T01:00:00Z`, d3Ago, "2.0.0", "200", "appstore", "iOS 18.0", "iPhone14,2", "zh_TW", "Asia/Taipei", "203.0.113.13", "TW", "Taipei", "Taipei", 3462, "Chunghwa Telecom", null, null, null, null, 0);
    insertInst.run(idMO, "ios", `${d3Ago}T01:00:00Z`, `${d3Ago}T01:00:00Z`, d3Ago, "1.9.0", "190", "appstore", "iOS 18.0", "iPhone14,3", "zh_MO", "Asia/Macau", "203.0.113.14", "MO", "", "Macau", 4609, "CTM", null, null, null, 1, 0);
    insertInst.run(idUS, "ios", `${d3Ago}T01:00:00Z`, `${d3Ago}T01:00:00Z`, d3Ago, "2.0.0", "200", "appstore", "iOS 18.2", "iPhone16,1", "en_US", "America/Los_Angeles", "198.51.100.5", "US", "CA", "San Francisco", 13335, "Cloudflare", 0, 0, null, 0, 0);

    // Seed previous-period daily active for delta checks (7d window ends today; prev is today-13..today-7)
    insertDA.run(prevDay, idB, "ios", "1.9.0", "appstore", "CN", "203.0.113.11", 1, 3, `${prevDay}T01:00:00Z`, `${prevDay}T01:00:00Z`);
    insertDA.run(d7Ago, idA, "ios", "2.0.0", "appstore", "CN", "203.0.113.10", 1, 1, `${d7Ago}T01:00:00Z`, `${d7Ago}T01:00:00Z`);
    insertDA.run(d1Ago, idB, "ios", "1.9.0", "appstore", "CN", "203.0.113.11", 1, 2, `${d1Ago}T01:00:00Z`, `${d1Ago}T01:00:00Z`);

    // Ingest events for v2.0.0 (idA) and v1.9.0 (idB)
    await worker.fetch(
      await makeSignedPost(
        makeBatchPayload({
          installId: idA,
          platform: "ios",
          channel: "appstore",
          appVersion: "2.0.0",
          events: [
            { event_id: makeEventId(101), session_id: makeEventId(201), name: "app_launch", occurred_at: now, properties: { cold_start: true, icloud_sync_enabled: true, watch_paired: true, watch_app_installed: true, connected_platforms: ["netease", "qq"], installed_plugin_count: 2 } },
            { event_id: makeEventId(102), session_id: makeEventId(201), name: "playback_start", occurred_at: now, properties: { source_platform: "netease", delivery_mode: "stream_official", audio_output: "bluetooth_external" } },
            { event_id: makeEventId(103), session_id: makeEventId(201), name: "playback_error", occurred_at: now, properties: { source_platform: "netease", error_category: "network" } },
            { event_id: makeEventId(104), session_id: makeEventId(202), name: "watch_transfer_result", occurred_at: now, properties: { outcome: "stored", channel: "watch_connectivity" } },
          ],
        }),
        { ip: "203.0.113.10", cf: { country: "CN", region: "Guangdong Province", city: "Shenzhen", asn: 4134, asOrganization: "China Telecom" } },
      ),
      env,
    );

    await worker.fetch(
      await makeSignedPost(
        makeBatchPayload({
          installId: idB,
          platform: "ios",
          channel: "appstore",
          appVersion: "1.9.0",
          events: [
            { event_id: makeEventId(111), session_id: makeEventId(211), name: "app_launch", occurred_at: now, properties: { cold_start: true, icloud_sync_enabled: false, watch_paired: false, watch_app_installed: false, connected_platforms: ["qq"], installed_plugin_count: 0 } },
            { event_id: makeEventId(112), session_id: makeEventId(211), name: "playback_start", occurred_at: now, properties: { source_platform: "qq", delivery_mode: "stream_official", audio_output: "speaker_longform" } },
          ],
        }),
        { ip: "203.0.113.11", cf: { country: "CN", region: "北京市", city: "Beijing", asn: 4808, asOrganization: "China Unicom" } },
      ),
      env,
    );

    const authHeaders = { "X-GoCo-Admin-Token": "admin-secret" };

    // 1. Overview enrichments (available_versions, deltas, ecosystem, geo_summary)
    const ov = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/overview?days=7&channel=prod", { headers: authHeaders }), env)
    ).json();
    assert.equal(ov.ok, true);
    assert.equal(ov.available_versions.length, 2);
    assert.equal(ov.available_versions[0].version, "2.0.0");
    assert.equal(ov.kpis.error_events_in_range, 1);
    assert.equal(ov.deltas.events.previous, 4); // prevDay (3) + d7Ago (1) in [today-13 .. today-7]
    assert.equal(ov.ecosystem.watch_paired.paired, 2);
    assert.equal(ov.ecosystem.watch_paired.unpaired, 2);
    assert.equal(ov.ecosystem.watch_app_installed.installed, 1);
    assert.equal(ov.ecosystem.icloud_sync_enabled.enabled, 1);
    assert.equal(ov.ecosystem.icloud_sync_enabled.disabled, 1);
    assert.equal(ov.ecosystem.connected_platforms.find((p) => p.key === "qq").count, 2);
    assert.equal(ov.ecosystem.audio_output.length, 2);
    assert.equal(ov.geo_summary.china_total, 5);
    assert.equal(ov.geo_summary.overseas_total, 1);
    assert.ok(ov.daily_trend.some((d) => d.error_events === 1 && d.playback_starts === 2 && d.playback_errors === 1));

    // 2. Global version filtering
    const ovV2 = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/overview?days=7&version=2.0.0", { headers: authHeaders }), env)
    ).json();
    assert.equal(ovV2.filters.version, "2.0.0");
    assert.equal(ovV2.kpis.total_installs, 4);
    assert.equal(ovV2.kpis.total_events, 4);
    assert.equal(ovV2.available_versions.length, 2); // version list stays complete

    const evV19 = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/events?days=7&version=1.9.0", { headers: authHeaders }), env)
    ).json();
    assert.equal(evV19.total, 2);
    assert.ok(evV19.events.every((e) => e.app_version === "1.9.0"));

    // 3. Releases endpoint
    const relRes = await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/releases?days=14&channel=prod", { headers: authHeaders }), env);
    assert.equal(relRes.status, 200);
    const rel = await relRes.json();
    assert.equal(rel.versions.length, 2);
    const v2 = rel.versions.find((v) => v.version === "2.0.0");
    assert.equal(v2.playback_starts, 1);
    assert.equal(v2.playback_errors, 1);
    assert.equal(v2.playback_error_rate, 1);
    assert.equal(v2.watch_transfer_stored, 1);
    assert.equal(rel.daily_adoption.days.length, 14);
    assert.ok(rel.cohorts.length >= 2);
    const cohortD7 = rel.cohorts.find((c) => c.cohort_date === d7Ago);
    assert.ok(cohortD7 && cohortD7.d7 !== null);

    // 4. Geo endpoint (installs mode + active mode + province drilldown)
    const geoInst = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/geo?days=7&mode=installs", { headers: authHeaders }), env)
    ).json();
    assert.equal(geoInst.provinces.length, 34);
    assert.equal(geoInst.totals.china_total, 5);
    assert.equal(geoInst.totals.overseas_total, 1);
    assert.equal(geoInst.provinces.find((p) => p.code === "GD").count, 1);
    assert.equal(geoInst.provinces.find((p) => p.code === "BJ").count, 1);
    assert.equal(geoInst.provinces.find((p) => p.code === "HK").count, 1);
    assert.equal(geoInst.provinces.find((p) => p.code === "TW").count, 1);
    assert.equal(geoInst.provinces.find((p) => p.code === "MO").count, 1);
    assert.equal(geoInst.overseas_countries[0].code, "US");
    assert.equal(geoInst.overseas_countries[0].name, "美国");

    const geoGD = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/geo?days=7&mode=installs&province=GD", { headers: authHeaders }), env)
    ).json();
    assert.equal(geoGD.province, "GD");
    assert.equal(geoGD.totals.selected_total, 1);
    assert.equal(geoGD.cities[0].city, "Shenzhen");
    assert.equal(geoGD.as_orgs[0].key, "China Telecom");

    const geoActive = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/geo?days=7&mode=active", { headers: authHeaders }), env)
    ).json();
    assert.equal(geoActive.mode, "active");
    assert.equal(geoActive.totals.china_total, 2); // idA + idB emitted events

    // 5. Installs list (with LIKE escaping) & install detail
    const instList = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/installs?q=Shenzhen&sort=event_count", { headers: authHeaders }), env)
    ).json();
    assert.equal(instList.total, 1);
    assert.equal(instList.installs[0].install_id, idA);
    assert.equal(instList.installs[0].province_code, "GD");

    const instWildcard = await (
      await worker.fetch(new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/installs?q=%25", { headers: authHeaders }), env)
    ).json();
    assert.equal(instWildcard.total, 0);

    const detailRes = await (
      await worker.fetch(new Request(`https://feedback.goco.iodevo.com/v1/admin/telemetry/install?install_id=${idA}`, { headers: authHeaders }), env)
    ).json();
    assert.equal(detailRes.ok, true);
    assert.equal(detailRes.install.install_id, idA);
    assert.equal(detailRes.events.length, 4);

    const missingRes = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/install?install_id=nonexistent", { headers: authHeaders }),
      env,
    );
    assert.equal(missingRes.status, 404);

    const badMethodRes = await worker.fetch(
      new Request("https://feedback.goco.iodevo.com/v1/admin/telemetry/geo", { method: "POST", headers: authHeaders }),
      env,
    );
    assert.equal(badMethodRes.status, 405);
  });
});
