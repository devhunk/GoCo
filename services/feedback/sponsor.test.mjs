import assert from "node:assert/strict";
import crypto from "node:crypto";
import { readFileSync } from "node:fs";
import { describe, it, beforeEach } from "node:test";
import { DatabaseSync } from "node:sqlite";
import worker from "./worker.js";
import {
  DEFAULT_SPONSOR_CONFIG,
  SPONSOR_CONFIG_KV_KEY,
  base64UrlToBytes,
  bytesToBase64Url,
  generateRedeemCode,
  importSponsorPrivateKey,
  importSponsorPublicKey,
  normalizeRedeemCode,
  signSponsorToken,
  verifySponsorToken,
} from "./sponsor.js";

const MIGRATION_0001 = readFileSync(new URL("./migrations/0001_telemetry.sql", import.meta.url), "utf8");
const MIGRATION_0002 = readFileSync(new URL("./migrations/0002_sponsor.sql", import.meta.url), "utf8");

// Fixed deterministic Ed25519 test vector (RFC 8032 TV1 seed) for cross-language verification with Swift CryptoKit.
export const FIXED_ED25519_VECTOR = Object.freeze({
  seedHex: "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
  pubHex: "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
  pubB64Url: "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo",
  leaseToken:
    "eyJ2ZXIiOjEsImtpbmQiOiJsZWFzZSIsInN1YiI6IkdDLThGM0syQSIsImRldiI6ImFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWEiLCJwbGFuIjoic3Vic2NyaXB0aW9uIiwiaWF0IjoxNzY3MjI1NjAwLCJleHAiOjE3NzUwMDE2MDAsImxlYXNlX2V4cCI6MTc2NzgzMDQwMH0.BfZFbQ493gZyEJ7SJG8zt1243P0q2_MCdQ5yis3RwMsgXGG0W8Y-bA3l72hhgKmW8TTIejeZ031iQ8pKqTO2Aw",
  configToken:
    "eyJ2ZXIiOjEsImtpbmQiOiJjb25maWciLCJjb25maWdfdmVyc2lvbiI6MiwiaWF0IjoxNzY3MjI1NjAwLCJjb25maWciOnsiZ2F0ZV9lbmFibGVkIjp0cnVlLCJnYXRlX3BsdWdpbnNfZW5hYmxlZCI6dHJ1ZSwiZ2F0ZV9pY2xvdWRfc3luY19lbmFibGVkIjp0cnVlLCJnYXRlX2Rvd25sb2FkZWRfdHJhY2tzX2VuYWJsZWQiOnRydWUsImdhdGVfd2F0Y2hfYWNjb3VudF9zeW5jX2VuYWJsZWQiOnRydWUsImdhdGVfd2F0Y2hfbG9jYWxfdHJhbnNmZXJfZW5hYmxlZCI6ZmFsc2UsIm5ld191c2VyX3RyaWFsX2VuYWJsZWQiOnRydWUsIm5ld191c2VyX3RyaWFsX2RheXMiOjMsIm5ld191c2VyX3RyaWFsX2F1dG9fc3RhcnQiOmZhbHNlLCJsZWdhY3lfZ3JhY2VfZW5hYmxlZCI6dHJ1ZSwibGVnYWN5X2dyYWNlX2RheXMiOjcsImxlZ2FjeV9ncmFjZV9jdXRvZmZfYXQiOm51bGwsImRlZmF1bHRfbWF4X2RldmljZXMiOjMsIm9mZmxpbmVfZ3JhY2VfZGF5cyI6NywibGVhc2VfcmVmcmVzaF9pbnRlcnZhbF9ob3VycyI6NiwiZXhwaXJ5X3JlbWluZGVyX2RheXMiOjMsInNob3dfYWJvdXRfc3BvbnNvcl9lbnRyeSI6ZmFsc2UsInNob3dfdW5sb2NrX2NvbW11bml0eV9oaW50Ijp0cnVlLCJjb21tdW5pdHlfcXFfZ3JvdXAiOiIxMTM2MTg3MzUxIiwidW5sb2NrX25vdGljZV90aXRsZSI6IiIsInVubG9ja19ub3RpY2VfYm9keSI6IiIsImRlZmF1bHRfZnJlZV90YWJfbGlicmFyeSI6dHJ1ZSwicGx1Z2luX2ZlZWRfcmVxdWlyZV90b2tlbiI6ZmFsc2V9fQ.xynmHCUu6X4osGc4004iwa1Vfzy7rjP_cBmJfHhAgPtMHEunM2bkkkDnONRo7kI8v1Rsnxstj-WpNa2FKKgZBw",
});

function createD1Mock() {
  const sqlite = new DatabaseSync(":memory:");
  sqlite.exec("PRAGMA foreign_keys = ON;");
  sqlite.exec(MIGRATION_0001);
  sqlite.exec(MIGRATION_0002);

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

const ADMIN_TOKEN = "sponsor-admin-secret";
const DEV_1 = "1".repeat(64);
const DEV_2 = "2".repeat(64);
const DEV_3 = "3".repeat(64);
const DEV_4 = "4".repeat(64);

function makeEnv(db, kv, overrides = {}) {
  return {
    TELEMETRY_DB: db,
    RATE_LIMIT_KV: kv,
    TELEMETRY_ADMIN_TOKEN: ADMIN_TOKEN,
    SPONSOR_ED25519_PRIVATE_KEY: FIXED_ED25519_VECTOR.seedHex,
    SPONSOR_ED25519_PUBLIC_KEY: FIXED_ED25519_VECTOR.pubB64Url,
    ...overrides,
  };
}

function req(path, { method = "GET", body, headers = {}, ip = "203.0.113.10" } = {}) {
  const h = new Headers({
    "cf-connecting-ip": ip,
    ...headers,
  });
  let rawBody;
  if (body !== undefined) {
    h.set("content-type", "application/json");
    rawBody = JSON.stringify(body);
  }
  return new Request(`https://feedback.goco.iodevo.com${path}`, {
    method,
    headers: h,
    body: rawBody,
  });
}

describe("GoCo sponsor Ed25519 crypto & fixed vectors", () => {
  it("matches deterministic RFC 8032 TV1 seed across hex, base64url, and PKCS#8 PEM", async () => {
    const seedBytes = Buffer.from(FIXED_ED25519_VECTOR.seedHex, "hex");
    const pubBytes = Buffer.from(FIXED_ED25519_VECTOR.pubHex, "hex");
    const pkcs8Der = Buffer.concat([Buffer.from("302e020100300506032b657004220420", "hex"), seedBytes]);
    const pem = crypto.createPrivateKey({ key: pkcs8Der, format: "der", type: "pkcs8" }).export({
      format: "pem",
      type: "pkcs8",
    });

    const privHex = await importSponsorPrivateKey(FIXED_ED25519_VECTOR.seedHex);
    const privB64Url = await importSponsorPrivateKey(bytesToBase64Url(seedBytes));
    const privPem = await importSponsorPrivateKey(pem.toString());

    const pubHex = await importSponsorPublicKey(FIXED_ED25519_VECTOR.pubHex);
    const pubB64Url = await importSponsorPublicKey(FIXED_ED25519_VECTOR.pubB64Url);
    const pubB64 = await importSponsorPublicKey(pubBytes.toString("base64"));

    const leasePayload = {
      ver: 1,
      kind: "lease",
      sub: "GC-8F3K2A",
      dev: "a".repeat(64),
      plan: "subscription",
      iat: 1767225600,
      exp: 1775001600,
      lease_exp: 1767830400,
    };
    const configPayload = {
      ver: 1,
      kind: "config",
      config_version: 2,
      iat: 1767225600,
      config: { ...DEFAULT_SPONSOR_CONFIG },
    };

    assert.equal(await signSponsorToken(leasePayload, privHex), FIXED_ED25519_VECTOR.leaseToken);
    assert.equal(await signSponsorToken(leasePayload, privB64Url), FIXED_ED25519_VECTOR.leaseToken);
    assert.equal(await signSponsorToken(leasePayload, privPem), FIXED_ED25519_VECTOR.leaseToken);
    assert.equal(await signSponsorToken(configPayload, privHex), FIXED_ED25519_VECTOR.configToken);

    const vLease = await verifySponsorToken(FIXED_ED25519_VECTOR.leaseToken, [pubHex, pubB64Url, pubB64]);
    assert.equal(vLease.ok, true);
    assert.deepEqual(vLease.payload, leasePayload);

    const vConfig = await verifySponsorToken(FIXED_ED25519_VECTOR.configToken, [pubB64Url]);
    assert.equal(vConfig.ok, true);
    assert.equal(Object.keys(vConfig.payload.config).length, 23);
    assert.deepEqual(vConfig.payload.config, DEFAULT_SPONSOR_CONFIG);

    // Reject tampered payload or signature
    const [p, s] = FIXED_ED25519_VECTOR.leaseToken.split(".");
    const tamperedSig = `${p}.${s.slice(0, -1)}${s.endsWith("A") ? "B" : "A"}`;
    assert.equal((await verifySponsorToken(tamperedSig, [pubB64Url])).ok, false);
    const tamperedPayload = `${bytesToBase64Url(Buffer.from(JSON.stringify({ ...leasePayload, exp: 9999999999 })))}.${s}`;
    assert.equal((await verifySponsorToken(tamperedPayload, [pubB64Url])).ok, false);

    // Reject non-canonical trailing padding bits (86-char Ed25519 sig has 4 unused bits; 3-char value has 2)
    const b64UrlAlphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    const lastSigIdx = b64UrlAlphabet.indexOf(s.slice(-1));
    assert.equal(lastSigIdx & 0x0f, 0);
    const nonCanonicalSig = `${s.slice(0, -1)}${b64UrlAlphabet[lastSigIdx | 0x01]}`;
    assert.equal(base64UrlToBytes(nonCanonicalSig), null);
    assert.deepEqual(await verifySponsorToken(`${p}.${nonCanonicalSig}`, [pubB64Url]), {
      ok: false,
      reason: "invalid_signature_encoding",
    });
    const twoByteEncoded = bytesToBase64Url(new Uint8Array([0x01, 0x02]));
    const lastTwoByteIdx = b64UrlAlphabet.indexOf(twoByteEncoded.slice(-1));
    assert.equal(lastTwoByteIdx & 0x03, 0);
    const nonCanonicalTwoByte = `${twoByteEncoded.slice(0, -1)}${b64UrlAlphabet[lastTwoByteIdx | 0x01]}`;
    assert.equal(base64UrlToBytes(nonCanonicalTwoByte), null);
    // Also explicitly reject an 86-char zeroed-tail signature with final 'A' flipped to 'B'
    const zeroTail = `${"A".repeat(85)}A`;
    const zeroTailNonCanonical = `${"A".repeat(85)}B`;
    assert.equal(base64UrlToBytes(zeroTail)?.length, 64);
    assert.equal(base64UrlToBytes(zeroTailNonCanonical), null);
  });

  it("generates and normalizes de-confused Base32 redeem codes", () => {
    for (let i = 0; i < 40; i += 1) {
      const code = generateRedeemCode();
      assert.match(code, /^GOCO-[2-9A-HJKMNP-Z]{4}-[2-9A-HJKMNP-Z]{4}-[2-9A-HJKMNP-Z]{4}$/);
      assert.equal(/[01ILO]/.test(code.slice(5)), false);
      assert.equal(normalizeRedeemCode(code.toLowerCase()), code);
      assert.equal(normalizeRedeemCode(code.slice(5).replace(/-/g, " ")), code);
    }
    assert.equal(normalizeRedeemCode("GOCO-0000-1111-IIII"), null);
    assert.equal(normalizeRedeemCode("GOCO-2222-3333-OOOO"), null);
    assert.equal(normalizeRedeemCode("GOCO-2222-3333-LLLL"), null);
    assert.equal(normalizeRedeemCode("BAD"), null);
  });
});

describe("GoCo sponsor client & admin APIs", () => {
  let db;
  let kv;
  let env;

  beforeEach(() => {
    db = createD1Mock();
    kv = createMemoryKV();
    env = makeEnv(db, kv);
  });

  it("serves signed GET /v1/sponsor/config and fails closed with 503 when key missing", async () => {
    const missingKeyEnv = makeEnv(db, kv, { SPONSOR_ED25519_PRIVATE_KEY: "" });
    const failRes = await worker.fetch(req("/v1/sponsor/config"), missingKeyEnv);
    assert.equal(failRes.status, 503);

    const okRes = await worker.fetch(req("/v1/sponsor/config"), env);
    assert.equal(okRes.status, 200);
    const data = await okRes.json();
    assert.equal(data.ok, true);
    assert.equal(Object.keys(data.config).length, 23);
    const pubKey = await importSponsorPublicKey(FIXED_ED25519_VECTOR.pubB64Url);
    const verified = await verifySponsorToken(data.config_token, [pubKey]);
    assert.equal(verified.ok, true);
    assert.equal(verified.payload.kind, "config");
    assert.equal(verified.payload.config_version, 1);
  });

  it("handles code generation, hashing-only storage, redeem stacking, device limit 409, replacement, and lockout", async () => {
    const adminHeaders = { "X-GoCo-Admin-Token": ADMIN_TOKEN };

    // Unauthenticated admin request rejected
    const unauth = await worker.fetch(req("/v1/admin/sponsor/overview"), env);
    assert.equal(unauth.status, 401);

    // Generate 3 codes of 30 days
    const genRes = await worker.fetch(
      req("/v1/admin/sponsor/codes/generate", {
        method: "POST",
        headers: adminHeaders,
        body: { duration_days: 30, count: 3, batch_label: "test-batch", note: "unit" },
      }),
      env,
    );
    assert.equal(genRes.status, 200);
    const genData = await genRes.json();
    assert.equal(genData.codes.length, 3);
    const [c1, c2, c3] = genData.codes;

    // DB stores only hash + last4, never plaintext
    const rawRow = db.sqlite.prepare("SELECT code_hash, code_last4 FROM sponsor_codes WHERE id = ?").get(c1.id);
    assert.equal(rawRow.code_hash.length, 64);
    assert.equal(rawRow.code_last4, c1.code.slice(-4));
    assert.equal(rawRow.code_hash.includes(c1.code), false);

    // Redeem c1 on DEV_1
    const r1 = await worker.fetch(
      req("/v1/sponsor/redeem", {
        method: "POST",
        headers: { "X-GoCo-Sponsor-Device-ID": DEV_1 },
        body: { code: c1.code.toLowerCase(), device_name: "iPhone 16", os_version: "iOS 18.2", app_version: "1.5.0" },
      }),
      env,
    );
    assert.equal(r1.status, 200);
    const d1 = await r1.json();
    assert.equal(d1.ok, true);
    assert.match(d1.subscriber_id, /^GC-/);
    assert.equal(d1.plan_type, "subscription");
    assert.equal(d1.max_devices, 3);
    assert.equal(d1.revoked, false);
    assert.equal(d1.devices.length, 1);
    assert.equal(d1.devices[0].is_current, true);

    const pubKey = await importSponsorPublicKey(FIXED_ED25519_VECTOR.pubB64Url);
    const leaseVerified = await verifySponsorToken(d1.lease_token, [pubKey]);
    assert.equal(leaseVerified.ok, true);
    assert.equal(leaseVerified.payload.sub, d1.subscriber_id);
    assert.equal(leaseVerified.payload.dev, DEV_1);
    assert.equal(leaseVerified.payload.lease_exp <= leaseVerified.payload.exp, true);

    // Double redeem returns 409
    const dup = await worker.fetch(
      req("/v1/sponsor/redeem", {
        method: "POST",
        headers: { "X-GoCo-Sponsor-Device-ID": DEV_2 },
        body: { code: c1.code },
      }),
      env,
    );
    assert.equal(dup.status, 409);

    // Stack c2 onto existing subscriber
    const r2 = await worker.fetch(
      req("/v1/sponsor/redeem", {
        method: "POST",
        headers: {
          "X-GoCo-Sponsor-Device-ID": DEV_1,
          Authorization: `Bearer ${d1.session_token}`,
        },
        body: { code: c2.code },
      }),
      env,
    );
    assert.equal(r2.status, 200);
    const d2 = await r2.json();
    assert.equal(d2.subscriber_id, d1.subscriber_id);
    assert.equal(d2.expires_at, d1.expires_at + 30 * 86400);

    // Bind DEV_2 and DEV_3 via refresh (fills max_devices = 3)
    for (const dev of [DEV_2, DEV_3]) {
      const rf = await worker.fetch(
        req("/v1/sponsor/refresh", {
          method: "POST",
          headers: {
            "X-GoCo-Sponsor-Device-ID": dev,
            Authorization: `Bearer ${d1.session_token}`,
          },
          body: { device_name: `Device ${dev[0]}`, os_version: "iOS 18", app_version: "1.5.0" },
        }),
        env,
      );
      assert.equal(rf.status, 200);
    }

    // Redeem c3 on DEV_4 triggers 409 device_limit_reached WITHOUT consuming c3
    const limitRes = await worker.fetch(
      req("/v1/sponsor/redeem", {
        method: "POST",
        headers: {
          "X-GoCo-Sponsor-Device-ID": DEV_4,
          Authorization: `Bearer ${d1.session_token}`,
        },
        body: { code: c3.code, device_name: "iPhone 4th" },
      }),
      env,
    );
    assert.equal(limitRes.status, 409);
    const limitBody = await limitRes.json();
    assert.equal(limitBody.error_code, "device_limit_reached");
    assert.equal(limitBody.max_devices, 3);
    assert.equal(limitBody.devices.length, 3);
    const c3Status = db.sqlite.prepare("SELECT status FROM sponsor_codes WHERE id = ?").get(c3.id).status;
    assert.equal(c3Status, "unused");

    // Retry with replace_device_id succeeds and consumes c3
    const replaceRes = await worker.fetch(
      req("/v1/sponsor/redeem", {
        method: "POST",
        headers: {
          "X-GoCo-Sponsor-Device-ID": DEV_4,
          Authorization: `Bearer ${d1.session_token}`,
        },
        body: { code: c3.code, device_name: "iPhone 4th", replace_device_id: DEV_2 },
      }),
      env,
    );
    assert.equal(replaceRes.status, 200);
    const repData = await replaceRes.json();
    assert.equal(repData.devices.some((d) => d.device_id === DEV_4), true);
    assert.equal(repData.devices.some((d) => d.device_id === DEV_2), false);

    // Client device list & DELETE
    const listDevRes = await worker.fetch(
      req("/v1/sponsor/devices", {
        headers: { "X-GoCo-Sponsor-Device-ID": DEV_4, Authorization: `Bearer ${d1.session_token}` },
      }),
      env,
    );
    assert.equal(listDevRes.status, 200);
    assert.equal((await listDevRes.json()).devices.length, 3);

    const delDevRes = await worker.fetch(
      req(`/v1/sponsor/devices/${DEV_3}`, {
        method: "DELETE",
        headers: { "X-GoCo-Sponsor-Device-ID": DEV_4, Authorization: `Bearer ${d1.session_token}` },
      }),
      env,
    );
    assert.equal(delDevRes.status, 200);
    assert.equal((await delDevRes.json()).devices.length, 2);

    // Rate limit: 10 failed redeems lock out with 429 on 11th attempt
    const attackerDev = "9".repeat(64);
    for (let i = 0; i < 10; i += 1) {
      const bad = await worker.fetch(
        req("/v1/sponsor/redeem", {
          method: "POST",
          headers: { "X-GoCo-Sponsor-Device-ID": attackerDev },
          body: { code: "GOCO-2345-6789-ABCD" },
          ip: "198.51.100.77",
        }),
        env,
      );
      assert.equal(bad.status, 404);
    }
    const locked = await worker.fetch(
      req("/v1/sponsor/redeem", {
        method: "POST",
        headers: { "X-GoCo-Sponsor-Device-ID": attackerDev },
        body: { code: "GOCO-2345-6789-ABCD" },
        ip: "198.51.100.77",
      }),
      env,
    );
    assert.equal(locked.status, 429);
    assert.ok(locked.headers.get("retry-after"));
  });

  it("enforces mutual exclusivity and config flags for trial & legacy grace", async () => {
    const adminHeaders = { "X-GoCo-Admin-Token": ADMIN_TOKEN };

    // Trial start succeeds on DEV_1
    const t1 = await worker.fetch(
      req("/v1/sponsor/trial/start", {
        method: "POST",
        headers: { "X-GoCo-Sponsor-Device-ID": DEV_1 },
        body: { device_name: "iPhone", os_version: "iOS 18", app_version: "1.5.0" },
      }),
      env,
    );
    assert.equal(t1.status, 200);
    const td = await t1.json();
    assert.equal(td.plan_type, "trial");

    // Duplicate trial -> 409
    const tDup = await worker.fetch(
      req("/v1/sponsor/trial/start", {
        method: "POST",
        headers: { "X-GoCo-Sponsor-Device-ID": DEV_1 },
        body: {},
      }),
      env,
    );
    assert.equal(tDup.status, 409);

    // Legacy grace on same device -> 409 (mutually exclusive)
    const gDup = await worker.fetch(
      req("/v1/sponsor/trial/legacy-grace", {
        method: "POST",
        headers: { "X-GoCo-Sponsor-Device-ID": DEV_1 },
        body: { installed_plugin_count: 2 },
      }),
      env,
    );
    assert.equal(gDup.status, 409);

    // Legacy grace with invalid plugin count -> 403
    const gBadCount = await worker.fetch(
      req("/v1/sponsor/trial/legacy-grace", {
        method: "POST",
        headers: { "X-GoCo-Sponsor-Device-ID": DEV_2 },
        body: { installed_plugin_count: 0 },
      }),
      env,
    );
    assert.equal(gBadCount.status, 403);

    // Legacy grace succeeds on DEV_2 with plugin count >= 1
    const gOk = await worker.fetch(
      req("/v1/sponsor/trial/legacy-grace", {
        method: "POST",
        headers: { "X-GoCo-Sponsor-Device-ID": DEV_2 },
        body: { installed_plugin_count: 3 },
      }),
      env,
    );
    assert.equal(gOk.status, 200);
    assert.equal((await gOk.json()).plan_type, "legacy_grace");

    // Disable trial & set past cutoff via admin PUT config
    const putCfg = await worker.fetch(
      req("/v1/admin/sponsor/config", {
        method: "PUT",
        headers: adminHeaders,
        body: { new_user_trial_enabled: false, legacy_grace_cutoff_at: 1000 },
      }),
      env,
    );
    assert.equal(putCfg.status, 200);
    const putBody = await putCfg.json();
    assert.equal(putBody.version, 2);
    assert.equal(putBody.kv_synced, true);
    assert.ok(kv.store.has(SPONSOR_CONFIG_KV_KEY));

    const tDisabled = await worker.fetch(
      req("/v1/sponsor/trial/start", {
        method: "POST",
        headers: { "X-GoCo-Sponsor-Device-ID": DEV_3 },
        body: {},
      }),
      env,
    );
    assert.equal(tDisabled.status, 403);

    const gPastCutoff = await worker.fetch(
      req("/v1/sponsor/trial/legacy-grace", {
        method: "POST",
        headers: { "X-GoCo-Sponsor-Device-ID": DEV_3 },
        body: { installed_plugin_count: 2 },
      }),
      env,
    );
    assert.equal(gPastCutoff.status, 403);
  });

  it("supports admin overview, code listing/revoke, subscriber extend/unbind/revoke, and refresh null lease", async () => {
    const adminHeaders = { "X-GoCo-Admin-Token": ADMIN_TOKEN };

    const gen = await (
      await worker.fetch(
        req("/v1/admin/sponsor/codes/generate", {
          method: "POST",
          headers: adminHeaders,
          body: { duration_days: 90, count: 2, batch_label: "B1" },
        }),
        env,
      )
    ).json();

    // Revoke unused code
    const revCode = await worker.fetch(
      req(`/v1/admin/sponsor/codes/${gen.codes[1].id}/revoke`, {
        method: "POST",
        headers: adminHeaders,
      }),
      env,
    );
    assert.equal(revCode.status, 200);

    // Redeeming revoked code fails with 409
    const tryRevoked = await worker.fetch(
      req("/v1/sponsor/redeem", {
        method: "POST",
        headers: { "X-GoCo-Sponsor-Device-ID": DEV_1 },
        body: { code: gen.codes[1].code },
      }),
      env,
    );
    assert.equal(tryRevoked.status, 409);

    // Redeem active code
    const subData = await (
      await worker.fetch(
        req("/v1/sponsor/redeem", {
          method: "POST",
          headers: { "X-GoCo-Sponsor-Device-ID": DEV_1 },
          body: { code: gen.codes[0].code, device_name: "MyPhone" },
        }),
        env,
      )
    ).json();

    // List codes & LIKE wildcard escape
    const codesRes = await (
      await worker.fetch(req("/v1/admin/sponsor/codes?q=%25", { headers: adminHeaders }), env)
    ).json();
    assert.equal(codesRes.total, 0);

    // Cannot revoke redeemed code
    const revRedeemed = await worker.fetch(
      req(`/v1/admin/sponsor/codes/${gen.codes[0].id}/revoke`, { method: "POST", headers: adminHeaders }),
      env,
    );
    assert.equal(revRedeemed.status, 409);

    // Extend subscriber by 30 days
    const extRes = await (
      await worker.fetch(
        req(`/v1/admin/sponsor/subscribers/${subData.subscriber_id}/extend`, {
          method: "POST",
          headers: adminHeaders,
          body: { add_days: 30, note: "bonus" },
        }),
        env,
      )
    ).json();
    assert.equal(extRes.expires_at, subData.expires_at + 30 * 86400);

    // Unbind device & set max_devices_override
    const unbindRes = await (
      await worker.fetch(
        req(`/v1/admin/sponsor/subscribers/${subData.subscriber_id}/devices/unbind`, {
          method: "POST",
          headers: adminHeaders,
          body: { device_id: DEV_1, max_devices_override: 5 },
        }),
        env,
      )
    ).json();
    assert.equal(unbindRes.max_devices, 5);
    assert.equal(unbindRes.devices.length, 0);

    // Revoke subscriber -> refresh returns 200 with lease_token: null, revoked: true
    const revSub = await worker.fetch(
      req(`/v1/admin/sponsor/subscribers/${subData.subscriber_id}/revoke`, {
        method: "POST",
        headers: adminHeaders,
        body: { revoked: true },
      }),
      env,
    );
    assert.equal(revSub.status, 200);

    const rfRevoked = await (
      await worker.fetch(
        req("/v1/sponsor/refresh", {
          method: "POST",
          headers: { "X-GoCo-Sponsor-Device-ID": DEV_1, Authorization: `Bearer ${subData.session_token}` },
          body: {},
        }),
        env,
      )
    ).json();
    assert.equal(rfRevoked.ok, true);
    assert.equal(rfRevoked.revoked, true);
    assert.equal(rfRevoked.lease_token, null);

    // Expire subscriber after restore -> refresh returns lease_token: null, revoked: false
    await worker.fetch(
      req(`/v1/admin/sponsor/subscribers/${subData.subscriber_id}/revoke`, {
        method: "POST",
        headers: adminHeaders,
        body: { revoked: false },
      }),
      env,
    );
    await worker.fetch(
      req(`/v1/admin/sponsor/subscribers/${subData.subscriber_id}/extend`, {
        method: "POST",
        headers: adminHeaders,
        body: { expires_at: 1000 },
      }),
      env,
    );
    const rfExp = await (
      await worker.fetch(
        req("/v1/sponsor/refresh", {
          method: "POST",
          headers: { "X-GoCo-Sponsor-Device-ID": DEV_1, Authorization: `Bearer ${subData.session_token}` },
          body: {},
        }),
        env,
      )
    ).json();
    assert.equal(rfExp.revoked, false);
    assert.equal(rfExp.lease_token, null);

    // Overview & subscribers list
    const ov = await (
      await worker.fetch(req("/v1/admin/sponsor/overview", { headers: adminHeaders }), env)
    ).json();
    assert.equal(ov.stats.codes_revoked, 1);
    assert.equal(ov.stats.codes_redeemed, 1);
    assert.equal(ov.stats.expired_subscribers, 1);
    assert.ok(ov.recent_audit.length > 0);

    const subs = await (
      await worker.fetch(req("/v1/admin/sponsor/subscribers?status=expired", { headers: adminHeaders }), env)
    ).json();
    assert.equal(subs.total, 1);
    assert.equal(subs.subscribers[0].id, subData.subscriber_id);
  });

  it("embeds the Sponsor Management tab cleanly inside /admin/telemetry under nonce CSP", async () => {
    const res = await worker.fetch(
      req("/admin/telemetry", { headers: { "X-GoCo-Admin-Token": ADMIN_TOKEN } }),
      env,
    );
    assert.equal(res.status, 200);
    const csp = res.headers.get("content-security-policy") || "";
    assert.match(csp, /script-src 'nonce-[0-9a-f]{32}'/);
    const html = await res.text();
    assert.match(html, /id="tab-sponsor"/);
    assert.match(html, /赞助管理/);
    assert.match(html, /id="sponsor-panel-config"/);
    assert.match(html, /id="sponsor-panel-generate"/);
    assert.match(html, /id="sponsor-panel-codes"/);
    assert.match(html, /id="sponsor-panel-subscribers"/);
    assert.equal(/\sonclick=/.test(html), false);

    const scriptMatch = /<script nonce="[0-9a-f]{32}">([\s\S]*?)<\/script>/.exec(html);
    assert.ok(scriptMatch);
    assert.doesNotThrow(() => new Function(scriptMatch[1]));
  });
});
