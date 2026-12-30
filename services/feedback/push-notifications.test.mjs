import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { afterEach, beforeEach, describe, it } from "node:test";
import worker from "./worker.js";
import {
  REGISTRATION_KEY_PREFIX,
  SENT_KEY_PREFIX,
  buildNotificationPayload,
  clearApnsJwtCache,
  getApnsJwt,
  registrationKey,
  sendApnsNotification,
} from "./push-notifications.js";

const encoder = new TextEncoder();
const signingKeyPair = await crypto.subtle.generateKey(
  { name: "ECDSA", namedCurve: "P-256" },
  true,
  ["sign", "verify"],
);
const pkcs8Bytes = new Uint8Array(await crypto.subtle.exportKey("pkcs8", signingKeyPair.privateKey));
const privateKeyLabel = "PRIVATE KEY";
const privateKeyPem = [
  `-----BEGIN ${privateKeyLabel}-----`,
  Buffer.from(pkcs8Bytes).toString("base64").match(/.{1,64}/g).join("\n"),
  `-----END ${privateKeyLabel}-----`,
].join("\n");
const privateKeyBase64 = Buffer.from(privateKeyPem, "utf8").toString("base64");

function createMemoryKV() {
  const store = new Map();
  const meta = new Map();
  return {
    store,
    meta,
    async get(key) {
      return store.has(key) ? store.get(key) : null;
    },
    async put(key, value, options) {
      store.set(key, String(value));
      meta.set(key, options);
    },
    async delete(key) {
      store.delete(key);
      meta.delete(key);
    },
  };
}

function sha256HexBytes(hex) {
  return createHash("sha256").update(Buffer.from(hex, "hex")).digest("hex");
}

function makeIdentity(character = "a") {
  const token = character.repeat(64);
  const deviceID = sha256HexBytes(token);
  return {
    token,
    deviceID,
    headers: {
      Authorization: `Bearer ${token}`,
      "X-GoCo-Device-ID": deviceID,
    },
  };
}

function makeRequest(path, { method = "GET", body, headers = {} } = {}) {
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
  return new Request(`https://feedback.goco.iodevo.com${path}`, init);
}

async function hmacHex(secret, value) {
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const digest = await crypto.subtle.sign("HMAC", key, encoder.encode(value));
  return Buffer.from(digest).toString("hex");
}

async function signedWebhookRequest(secret, eventName, payload, options = {}) {
  const body = typeof payload === "string" ? payload : JSON.stringify(payload);
  const signature = options.signature ?? `sha256=${await hmacHex(secret, body)}`;
  return makeRequest("/v1/github/webhook", {
    method: "POST",
    body,
    headers: {
      "X-GitHub-Event": eventName,
      "X-Hub-Signature-256": signature,
    },
  });
}

function makeApnsEnv(kv, overrides = {}) {
  return {
    GITHUB_REPO: "devhunk/GoCo",
    GITHUB_WEBHOOK_SECRET: "webhook-secret",
    RATE_LIMIT_KV: kv,
    APNS_KEY_ID: "KEY1234567",
    APNS_TEAM_ID: "TEAM123456",
    APNS_PRIVATE_KEY: privateKeyPem,
    ...overrides,
  };
}

function makeIssue(deviceID, overrides = {}) {
  return {
    number: 42,
    state: "open",
    labels: [{ name: "source/app-feedback" }],
    body: `## 反馈内容\n\n问题描述\n\n<!-- goco-feedback:device-id:${deviceID} -->`,
    ...overrides,
  };
}

function issueCommentPayload(deviceID, overrides = {}) {
  const issue = makeIssue(deviceID, overrides.issue);
  return {
    action: overrides.action ?? "created",
    repository: { full_name: overrides.repo ?? "devhunk/GoCo" },
    issue,
    comment: overrides.comment ?? {
      id: 9001,
      body: "已定位问题，正在修复。",
      author_association: "OWNER",
      created_at: "2026-12-28T01:00:00Z",
    },
  };
}

function issuesPayload(deviceID, overrides = {}) {
  const issue = makeIssue(deviceID, overrides.issue);
  return {
    action: overrides.action ?? "closed",
    repository: { full_name: overrides.repo ?? "devhunk/GoCo" },
    issue,
    ...(overrides.label ? { label: overrides.label } : {}),
  };
}

async function registerPushToken(env, identity, platform, token, environment = "production") {
  return worker.fetch(
    makeRequest("/v1/push/registrations", {
      method: "POST",
      headers: identity.headers,
      body: { platform, token, environment },
    }),
    env,
  );
}

describe("GoCo feedback push notifications", () => {
  let originalFetch;
  let originalConsoleLog;
  let logs;

  beforeEach(() => {
    originalFetch = globalThis.fetch;
    originalConsoleLog = console.log;
    logs = [];
    console.log = (...args) => logs.push(args.join(" "));
    clearApnsJwtCache();
  });

  afterEach(() => {
    globalThis.fetch = originalFetch;
    console.log = originalConsoleLog;
    clearApnsJwtCache();
  });

  it("registers, overwrites, deletes, validates, and requires KV", async () => {
    const kv = createMemoryKV();
    const env = { RATE_LIMIT_KV: kv };
    const identity = makeIdentity("a");
    const firstToken = "1".repeat(64);
    const secondToken = "2".repeat(128);
    const watchToken = "3".repeat(64);

    const registered = await registerPushToken(env, identity, "ios", firstToken, "production");
    assert.equal(registered.status, 200);
    const registeredBody = await registered.json();
    assert.equal(registeredBody.ok, true);
    assert.equal(JSON.stringify(registeredBody).includes(firstToken), false);

    const iosKey = registrationKey(identity.deviceID, "ios");
    assert.ok(iosKey.startsWith(REGISTRATION_KEY_PREFIX));
    assert.equal([...kv.store.keys()].filter((k) => k.startsWith(REGISTRATION_KEY_PREFIX)).length, 1);
    assert.equal(kv.meta.get(iosKey)?.expirationTtl, 90 * 24 * 60 * 60);
    let stored = JSON.parse(kv.store.get(iosKey));
    assert.equal(stored.device_id, identity.deviceID);
    assert.equal(stored.platform, "ios");
    assert.equal(stored.token, firstToken);
    assert.equal(stored.environment, "production");

    const overwritten = await registerPushToken(env, identity, "ios", secondToken.toUpperCase(), "sandbox");
    assert.equal(overwritten.status, 200);
    assert.equal([...kv.store.keys()].filter((k) => k.startsWith(REGISTRATION_KEY_PREFIX)).length, 1);
    stored = JSON.parse(kv.store.get(iosKey));
    assert.equal(stored.token, secondToken);
    assert.equal(stored.environment, "sandbox");

    const registeredWatch = await registerPushToken(env, identity, "watchos", watchToken, "production");
    assert.equal(registeredWatch.status, 200);
    assert.equal([...kv.store.keys()].filter((k) => k.startsWith(REGISTRATION_KEY_PREFIX)).length, 2);

    const deleted = await worker.fetch(
      makeRequest("/v1/push/registrations?platform=ios", {
        method: "DELETE",
        headers: identity.headers,
      }),
      env,
    );
    assert.equal(deleted.status, 200);
    assert.equal(kv.store.has(iosKey), false);
    assert.equal(kv.store.has(registrationKey(identity.deviceID, "watchos")), true);

    const badAuth = await worker.fetch(
      makeRequest("/v1/push/registrations", {
        method: "POST",
        headers: {
          Authorization: `Bearer ${identity.token}`,
          "X-GoCo-Device-ID": "0".repeat(64),
        },
        body: { platform: "ios", token: firstToken, environment: "production" },
      }),
      env,
    );
    assert.equal(badAuth.status, 401);

    const badToken = await registerPushToken(env, identity, "ios", "a".repeat(63));
    assert.equal(badToken.status, 400);
    const badPlatform = await registerPushToken(env, identity, "android", firstToken);
    assert.equal(badPlatform.status, 400);
    const badEnvironment = await registerPushToken(env, identity, "ios", firstToken, "staging");
    assert.equal(badEnvironment.status, 400);
    const badDelete = await worker.fetch(
      makeRequest("/v1/push/registrations", { method: "DELETE", headers: identity.headers }),
      env,
    );
    assert.equal(badDelete.status, 400);

    const noStorage = await registerPushToken({}, identity, "ios", firstToken);
    assert.equal(noStorage.status, 503);
    assert.equal(logs.join("\n").includes(firstToken), false);
    assert.equal(logs.join("\n").includes(secondToken), false);
  });

  it("verifies webhook secrets/signatures, repository, feedback issue, and APNs config errors", async () => {
    const kv = createMemoryKV();
    const identity = makeIdentity("b");
    const apnsToken = "4".repeat(64);
    const noApnsEnv = makeApnsEnv(kv, {
      APNS_KEY_ID: undefined,
      APNS_TEAM_ID: undefined,
      APNS_PRIVATE_KEY: undefined,
    });

    const saved = await registerPushToken(noApnsEnv, identity, "ios", apnsToken);
    assert.equal(saved.status, 200);

    globalThis.fetch = async () => {
      throw new Error("APNs should not be called");
    };

    const payload = issueCommentPayload(identity.deviceID);
    const noSecret = await worker.fetch(
      await signedWebhookRequest("webhook-secret", "issue_comment", payload),
      { ...noApnsEnv, GITHUB_WEBHOOK_SECRET: undefined },
    );
    assert.equal(noSecret.status, 503);

    const missingSignature = await makeRequest("/v1/github/webhook", {
      method: "POST",
      body: payload,
      headers: { "X-GitHub-Event": "issue_comment" },
    });
    assert.equal((await worker.fetch(missingSignature, noApnsEnv)).status, 401);

    const badSignature = await worker.fetch(
      await signedWebhookRequest("webhook-secret", "issue_comment", payload, {
        signature: `sha256=${"0".repeat(64)}`,
      }),
      noApnsEnv,
    );
    assert.equal(badSignature.status, 401);

    const wrongRepo = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issue_comment",
        issueCommentPayload(identity.deviceID, { repo: "other/repo" }),
      ),
      noApnsEnv,
    );
    assert.equal(wrongRepo.status, 200);
    assert.equal((await wrongRepo.json()).reason, "repository");
    assert.ok(
      logs.some((line) => line.includes('"event":"webhook_ignored"') && line.includes('"reason":"repository"')),
      `expected webhook_ignored log in:\n${logs.join("\n")}`,
    );

    const nonFeedback = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issue_comment",
        issueCommentPayload(identity.deviceID, {
          issue: { labels: [], body: "普通 Issue，没有设备标记" },
        }),
      ),
      noApnsEnv,
    );
    assert.equal(nonFeedback.status, 200);
    assert.equal((await nonFeedback.json()).reason, "not_feedback_issue");

    const missingApns = await worker.fetch(
      await signedWebhookRequest("webhook-secret", "issue_comment", payload),
      noApnsEnv,
    );
    assert.equal(missingApns.status, 503);
    assert.equal(JSON.parse(kv.store.get(registrationKey(identity.deviceID, "ios"))).token, apnsToken);

    const missingKv = await worker.fetch(
      await signedWebhookRequest("webhook-secret", "issue_comment", payload),
      makeApnsEnv(null),
    );
    assert.equal(missingKv.status, 503);
  });

  it("pushes developer replies, filters non-developers/user markers, truncates, dedups, and hides tokens", async () => {
    const kv = createMemoryKV();
    const env = makeApnsEnv(kv);
    const identity = makeIdentity("c");
    const apnsToken = "5".repeat(64);
    const registered = await registerPushToken(env, identity, "ios", apnsToken);
    assert.equal(registered.status, 200);

    const calls = [];
    globalThis.fetch = async (url, init) => {
      calls.push({ url: String(url), init });
      return new Response(JSON.stringify({}), {
        status: 200,
        headers: { "content-type": "application/json" },
      });
    };

    const longReply = `开发者回复：\n${"我已经定位并修复该问题。".repeat(30)}`;
    const payload = issueCommentPayload(identity.deviceID, {
      comment: {
        id: 9001,
        body: longReply,
        author_association: "OWNER",
        created_at: "2026-12-28T01:00:00Z",
      },
    });
    const first = await worker.fetch(
      await signedWebhookRequest("webhook-secret", "issue_comment", payload),
      env,
    );
    assert.equal(first.status, 200);
    const firstBody = await first.json();
    assert.deepEqual(firstBody, {
      ok: true,
      delivered: 1,
      deduped: 0,
      unregistered: 0,
      failed: 0,
    });

    assert.equal(calls.length, 1);
    assert.equal(calls[0].url, `https://api.push.apple.com/3/device/${apnsToken}`);
    assert.equal(calls[0].init.method, "POST");
    assert.equal(calls[0].init.headers["apns-topic"], "com.iodevo.goco");
    assert.equal(calls[0].init.headers["apns-push-type"], "alert");
    assert.match(calls[0].init.headers.authorization, /^bearer [^.]+\.[^.]+\./);
    const apnsPayload = JSON.parse(calls[0].init.body);
    assert.equal(apnsPayload.route, "feedback");
    assert.equal(apnsPayload.issue_number, 42);
    assert.equal(apnsPayload.aps.alert.title, "开发者回复了你的反馈");
    assert.ok(Array.from(apnsPayload.aps.alert.body).length <= 140);
    assert.equal(apnsPayload.aps.sound, "default");
    assert.equal(apnsPayload.aps["thread-id"], "com.iodevo.goco.feedback");
    assert.equal(apnsPayload.aps.alert.body.includes("\n"), false);

    const duplicate = await worker.fetch(
      await signedWebhookRequest("webhook-secret", "issue_comment", payload),
      env,
    );
    assert.equal(duplicate.status, 200);
    assert.equal((await duplicate.json()).deduped, 1);
    assert.equal(calls.length, 1);

    const sentKeys = [...kv.store.keys()].filter((key) => key.startsWith(SENT_KEY_PREFIX));
    assert.equal(sentKeys.length, 1);
    assert.equal(kv.meta.get(sentKeys[0]).expirationTtl, 7 * 24 * 60 * 60);

    for (const [index, association] of ["NONE", "FIRST_TIME_CONTRIBUTOR"].entries()) {
      const ignored = await worker.fetch(
        await signedWebhookRequest(
          "webhook-secret",
          "issue_comment",
          issueCommentPayload(identity.deviceID, {
            comment: {
              id: 9100 + index,
              body: "普通用户评论",
              author_association: association,
              created_at: "2026-12-28T01:02:00Z",
            },
          }),
        ),
        env,
      );
      assert.equal(ignored.status, 200);
      assert.equal((await ignored.json()).reason, "not_developer");
    }
    assert.equal(calls.length, 1);

    const userMarker = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issue_comment",
        issueCommentPayload(identity.deviceID, {
          comment: {
            id: 9200,
            body: `用户评论\n\n<!-- goco-feedback:user:${identity.deviceID} -->`,
            author_association: "OWNER",
            created_at: "2026-12-28T01:03:00Z",
          },
        }),
      ),
      env,
    );
    assert.equal(userMarker.status, 200);
    assert.equal((await userMarker.json()).reason, "user_comment");
    assert.equal(calls.length, 1);

    for (const [index, association] of ["MEMBER", "COLLABORATOR"].entries()) {
      const accepted = await worker.fetch(
        await signedWebhookRequest(
          "webhook-secret",
          "issue_comment",
          issueCommentPayload(identity.deviceID, {
            comment: {
              id: 9300 + index,
              body: "团队成员回复",
              author_association: association,
              created_at: "2026-12-28T01:04:00Z",
            },
          }),
        ),
        env,
      );
      assert.equal(accepted.status, 200);
      assert.equal((await accepted.json()).delivered, 1);
    }
    assert.equal(calls.length, 3);

    const allLogs = logs.join("\n");
    assert.equal(allLogs.includes(apnsToken), false);
    assert.equal(allLogs.includes(identity.token), false);
    assert.equal(JSON.stringify(firstBody).includes(apnsToken), false);
  });

  it("pushes resolved and closed events with correct titles and skips resolved when already closed", async () => {
    const kv = createMemoryKV();
    const env = makeApnsEnv(kv);
    const identity = makeIdentity("d");
    const apnsToken = "6".repeat(64);
    assert.equal((await registerPushToken(env, identity, "ios", apnsToken)).status, 200);

    const payloads = [];
    globalThis.fetch = async (url, init) => {
      payloads.push(JSON.parse(init.body));
      return new Response("", { status: 200 });
    };

    const resolved = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issues",
        issuesPayload(identity.deviceID, {
          action: "labeled",
          label: { name: "status/resolved" },
        }),
      ),
      env,
    );
    assert.equal(resolved.status, 200);
    assert.equal((await resolved.json()).delivered, 1);
    assert.equal(payloads.at(-1).aps.alert.title, "反馈已解决");
    assert.match(payloads.at(-1).aps.alert.body, /#42.*已解决/);

    const resolvedOnClosed = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issues",
        issuesPayload(identity.deviceID, {
          action: "labeled",
          label: { name: "status/resolved" },
          issue: { number: 43, state: "closed" },
        }),
      ),
      env,
    );
    assert.equal(resolvedOnClosed.status, 200);
    assert.equal((await resolvedOnClosed.json()).reason, "resolved_while_closed");
    assert.equal(payloads.length, 1);

    const closed = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issues",
        issuesPayload(identity.deviceID, {
          action: "closed",
          issue: { number: 44, state: "closed" },
        }),
      ),
      env,
    );
    assert.equal(closed.status, 200);
    assert.equal((await closed.json()).delivered, 1);
    assert.equal(payloads.at(-1).aps.alert.title, "反馈工单已关闭");
    assert.match(payloads.at(-1).aps.alert.body, /#44.*已关闭/);

    const unsupportedLabel = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issues",
        issuesPayload(identity.deviceID, {
          action: "labeled",
          label: { name: "status/in-progress" },
          issue: { number: 45 },
        }),
      ),
      env,
    );
    assert.equal(unsupportedLabel.status, 200);
    assert.equal((await unsupportedLabel.json()).reason, "unsupported_label");
    assert.equal(payloads.length, 2);

    const markerOnlyIssue = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issue_comment",
        issueCommentPayload(identity.deviceID, {
          issue: {
            number: 46,
            state: "open",
            labels: [],
          },
          comment: {
            id: 9400,
            body: "缺少 source/app-feedback 标签时不应仅凭设备标记发送",
            author_association: "OWNER",
            created_at: "2026-12-28T01:05:00Z",
          },
        }),
      ),
      env,
    );
    assert.equal(markerOnlyIssue.status, 200);
    assert.deepEqual(await markerOnlyIssue.json(), {
      ok: true,
      ignored: true,
      reason: "not_feedback_issue",
    });
    assert.equal(payloads.length, 2);
  });

  it("ignores unlabeled issues even when they contain a feedback device marker", async () => {
    const kv = createMemoryKV();
    const env = makeApnsEnv(kv);
    const identity = makeIdentity("1");
    const apnsToken = "b".repeat(64);
    assert.equal((await registerPushToken(env, identity, "ios", apnsToken)).status, 200);

    const calls = [];
    globalThis.fetch = async (url, init) => {
      calls.push({ url: String(url), init });
      return new Response("", { status: 200 });
    };

    const spoofedIssue = {
      number: 101,
      state: "open",
      labels: [],
      body: `spoofed issue\n\n<!-- goco-feedback:device-id:${identity.deviceID} -->`,
    };

    const openedSpoof = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issues",
        issuesPayload(identity.deviceID, {
          action: "opened",
          issue: spoofedIssue,
        }),
      ),
      env,
    );
    assert.equal(openedSpoof.status, 200);
    assert.deepEqual(await openedSpoof.json(), {
      ok: true,
      ignored: true,
      reason: "not_feedback_issue",
    });

    const closedSpoof = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issues",
        issuesPayload(identity.deviceID, {
          action: "closed",
          issue: { ...spoofedIssue, state: "closed" },
        }),
      ),
      env,
    );
    assert.equal(closedSpoof.status, 200);
    assert.deepEqual(await closedSpoof.json(), {
      ok: true,
      ignored: true,
      reason: "not_feedback_issue",
    });

    const commentSpoof = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issue_comment",
        issueCommentPayload(identity.deviceID, {
          issue: spoofedIssue,
          comment: {
            id: 9500,
            body: `external comment\n\n<!-- goco-feedback:device-id:${identity.deviceID} -->`,
            author_association: "NONE",
            created_at: "2026-12-28T02:00:00Z",
          },
        }),
      ),
      env,
    );
    assert.equal(commentSpoof.status, 200);
    assert.deepEqual(await commentSpoof.json(), {
      ok: true,
      ignored: true,
      reason: "not_feedback_issue",
    });
    assert.equal(calls.length, 0);

    const legitimateClosed = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issues",
        issuesPayload(identity.deviceID, {
          action: "closed",
          issue: {
            number: 102,
            state: "closed",
            labels: [{ name: "source/app-feedback" }],
          },
        }),
      ),
      env,
    );
    assert.equal(legitimateClosed.status, 200);
    assert.equal((await legitimateClosed.json()).delivered, 1);
    assert.equal(calls.length, 1);
  });

  it("uses production/sandbox APNs hosts and platform-specific topics", async () => {
    const kv = createMemoryKV();
    const env = makeApnsEnv(kv, {
      APNS_IOS_TOPIC: "com.example.ios.topic",
      APNS_WATCHOS_TOPIC: "com.example.watch.topic",
    });
    const identity = makeIdentity("e");
    const iosToken = "7".repeat(64);
    const watchToken = "8".repeat(64);
    assert.equal((await registerPushToken(env, identity, "ios", iosToken, "production")).status, 200);
    assert.equal((await registerPushToken(env, identity, "watchos", watchToken, "sandbox")).status, 200);

    const calls = [];
    globalThis.fetch = async (url, init) => {
      calls.push({ url: String(url), init });
      return new Response("", { status: 200 });
    };

    const response = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issues",
        issuesPayload(identity.deviceID, {
          action: "closed",
          issue: { number: 50, state: "closed" },
        }),
      ),
      env,
    );
    assert.equal(response.status, 200);
    assert.equal((await response.json()).delivered, 2);

    const iosCall = calls.find((call) => call.url.includes(iosToken));
    const watchCall = calls.find((call) => call.url.includes(watchToken));
    assert.ok(iosCall.url.startsWith("https://api.push.apple.com/3/device/"));
    assert.equal(iosCall.init.headers["apns-topic"], "com.example.ios.topic");
    assert.ok(watchCall.url.startsWith("https://api.sandbox.push.apple.com/3/device/"));
    assert.equal(watchCall.init.headers["apns-topic"], "com.example.watch.topic");
  });

  it("creates ES256 APNs JWTs from raw/base64 PEM and reuses them for about 50 minutes", async () => {
    const now = Date.UTC(2026, 11, 28, 0, 0, 0);
    const env = makeApnsEnv(createMemoryKV());
    const first = await getApnsJwt(env, now);
    const reused = await getApnsJwt(env, now + 49 * 60 * 1000);
    assert.equal(reused, first);

    const refreshed = await getApnsJwt(env, now + 51 * 60 * 1000);
    assert.notEqual(refreshed, first);

    const [headerPart, payloadPart, signaturePart] = first.split(".");
    assert.equal(JSON.parse(Buffer.from(headerPart, "base64url").toString()).alg, "ES256");
    assert.equal(JSON.parse(Buffer.from(headerPart, "base64url").toString()).kid, "KEY1234567");
    assert.equal(JSON.parse(Buffer.from(payloadPart, "base64url").toString()).iss, "TEAM123456");
    assert.equal(
      JSON.parse(Buffer.from(payloadPart, "base64url").toString()).iat,
      Math.floor(now / 1000),
    );
    const signature = Buffer.from(signaturePart, "base64url");
    assert.equal(signature.length, 64);
    const verified = await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      signingKeyPair.publicKey,
      signature,
      encoder.encode(`${headerPart}.${payloadPart}`),
    );
    assert.equal(verified, true);

    clearApnsJwtCache();
    const fromBase64 = await getApnsJwt(
      makeApnsEnv(createMemoryKV(), { APNS_PRIVATE_KEY: privateKeyBase64 }),
      now,
    );
    assert.equal(fromBase64.split(".").length, 3);
  });

  it("retries APNs network/5xx/429 failures and does not retry 4xx", async () => {
    const env = makeApnsEnv(createMemoryKV());
    const payload = buildNotificationPayload({
      type: "closed",
      issueNumber: 77,
    });
    let attempts = 0;
    const recovered = await sendApnsNotification({
      env,
      platform: "ios",
      token: "9".repeat(64),
      environment: "production",
      payload,
      fetchImpl: async () => {
        attempts += 1;
        if (attempts === 1) throw new Error("network down");
        if (attempts === 2) return new Response("busy", { status: 429 });
        return new Response("", { status: 200 });
      },
      sleep: async () => {},
    });
    assert.equal(recovered.ok, true);
    assert.equal(recovered.attempts, 3);
    assert.equal(attempts, 3);

    let failedAttempts = 0;
    const exhausted = await sendApnsNotification({
      env,
      platform: "ios",
      token: "9".repeat(64),
      environment: "production",
      payload,
      fetchImpl: async () => {
        failedAttempts += 1;
        return new Response("server error", { status: 503 });
      },
      sleep: async () => {},
    });
    assert.equal(exhausted.ok, false);
    assert.equal(exhausted.attempts, 3);
    assert.equal(failedAttempts, 3);

    let badRequestAttempts = 0;
    const badRequest = await sendApnsNotification({
      env,
      platform: "ios",
      token: "9".repeat(64),
      environment: "production",
      payload,
      fetchImpl: async () => {
        badRequestAttempts += 1;
        return new Response(JSON.stringify({ reason: "BadDeviceToken" }), { status: 400 });
      },
      sleep: async () => {},
    });
    assert.equal(badRequest.ok, false);
    assert.equal(badRequest.reason, "BadDeviceToken");
    assert.equal(badRequestAttempts, 1);
  });

  it("removes registrations on 410 Unregistered and writes sent keys only after success", async () => {
    const kv = createMemoryKV();
    const env = makeApnsEnv(kv);
    const identity = makeIdentity("f");
    const apnsToken = "a".repeat(64);
    assert.equal((await registerPushToken(env, identity, "ios", apnsToken)).status, 200);

    globalThis.fetch = async () =>
      new Response(JSON.stringify({ reason: "Unregistered" }), {
        status: 410,
        headers: { "content-type": "application/json" },
      });

    const gone = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issue_comment",
        issueCommentPayload(identity.deviceID),
      ),
      env,
    );
    assert.equal(gone.status, 200);
    const goneBody = await gone.json();
    assert.equal(goneBody.unregistered, 1);
    assert.equal(goneBody.delivered, 0);
    assert.equal(kv.store.has(registrationKey(identity.deviceID, "ios")), false);
    assert.equal([...kv.store.keys()].some((key) => key.startsWith(SENT_KEY_PREFIX)), false);

    assert.equal((await registerPushToken(env, identity, "ios", apnsToken)).status, 200);
    globalThis.fetch = async () => new Response("upstream error", { status: 500 });
    const failed = await worker.fetch(
      await signedWebhookRequest(
        "webhook-secret",
        "issues",
        issuesPayload(identity.deviceID, {
          action: "closed",
          issue: { number: 60, state: "closed" },
        }),
      ),
      env,
    );
    assert.equal(failed.status, 502);
    assert.equal((await failed.json()).failed, 1);
    assert.equal([...kv.store.keys()].some((key) => key.startsWith(SENT_KEY_PREFIX)), false);
    assert.equal(logs.join("\n").includes(apnsToken), false);
  });

  it("throttles push registrations, sets KV expirationTtl, and rejects bloated payloads", async () => {
    const kv = createMemoryKV();
    const env = { RATE_LIMIT_KV: kv };
    const identity = makeIdentity("e");
    const token = "a".repeat(64);

    const bloated = await worker.fetch(
      makeRequest("/v1/push/registrations", {
        method: "POST",
        headers: { ...identity.headers, "CF-Connecting-IP": "198.51.100.55" },
        body: {
          platform: "ios",
          token,
          environment: "production",
          extra1: 1,
          extra2: 2,
          extra3: 3,
          extra4: 4,
          extra5: 5,
          extra6: 6,
        },
      }),
      env,
    );
    assert.equal(bloated.status, 400);

    for (let i = 0; i < 19; i += 1) {
      const ok = await worker.fetch(
        makeRequest("/v1/push/registrations", {
          method: "POST",
          headers: { ...identity.headers, "CF-Connecting-IP": "198.51.100.55" },
          body: { platform: "ios", token, environment: "production" },
        }),
        env,
      );
      assert.equal(ok.status, 200);
    }
    const throttled = await worker.fetch(
      makeRequest("/v1/push/registrations", {
        method: "POST",
        headers: { ...identity.headers, "CF-Connecting-IP": "198.51.100.55" },
        body: { platform: "ios", token, environment: "production" },
      }),
      env,
    );
    assert.equal(throttled.status, 429);
    assert.ok(Number(throttled.headers.get("retry-after")) >= 1);
    assert.equal(kv.meta.get(registrationKey(identity.deviceID, "ios"))?.expirationTtl, 90 * 24 * 60 * 60);
  });
});
