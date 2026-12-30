import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, it } from "node:test";
import worker from "./worker.js";

const encoder = new TextEncoder();

function memoryKV() {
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

async function hexDigest(value) {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    encoder.encode(value),
  );
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

async function hexDigestBytes(hex) {
  const bytes = new Uint8Array(hex.length / 2);
  for (let index = 0; index < bytes.length; index += 1) {
    bytes[index] = Number.parseInt(hex.slice(index * 2, index * 2 + 2), 16);
  }
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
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
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

function request(path, { method = "POST", body, headers = {} } = {}) {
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

async function solvePowerAsync(method, path, timestamp, bodyHash, challenge) {
  const bits = Number(challenge.pow_bits || 0);
  if (bits === 0) return { nonce: "", hash: "" };
  for (let counter = 0; counter < 1_000_000; counter += 1) {
    const nonce = counter.toString(16);
    const value = [
      method,
      path,
      timestamp,
      bodyHash,
      challenge.challenge_id,
      challenge.pow_salt || "",
      nonce,
    ].join("\n");
    const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(value)));
    let remaining = bits;
    let valid = true;
    for (const byte of digest) {
      if (remaining <= 0) break;
      if (remaining >= 8) {
        if (byte !== 0) { valid = false; break; }
        remaining -= 8;
      } else {
        valid = (byte & (0xff << (8 - remaining))) === 0;
        break;
      }
    }
    if (!valid) continue;
    return {
      nonce,
      hash: Array.from(digest)
        .map((byte) => byte.toString(16).padStart(2, "0"))
        .join(""),
    };
  }
  throw new Error("power solution not found");
}

async function challenge(env) {
  const response = await worker.fetch(
    request("/v1/feedback/challenge", {
      headers: { "CF-Connecting-IP": "203.0.113.4" },
    }),
    env,
  );
  assert.equal(response.status, 200);
  return response.json();
}

async function signedRequest(
  env,
  path,
  method,
  payload,
  identity,
  challengeValue,
  timestamp,
  query = "",
) {
  const body = payload === undefined ? "" : JSON.stringify(payload);
  const bodyHash = await hexDigest(body);
  const signingText = [
    method,
    path,
    String(timestamp),
    bodyHash,
    challengeValue.nonce,
  ].join("\n");
  const signature = await hmacHex(challengeValue.client_secret, signingText);
  const solution = await solvePowerAsync(
    method,
    path,
    String(timestamp),
    bodyHash,
    challengeValue,
  );
  return request(`${path}${query}`, {
    method,
    body: payload === undefined ? undefined : body,
    headers: {
      "CF-Connecting-IP": "203.0.113.4",
      Authorization: `Bearer ${identity.token}`,
      "X-GoCo-Device-ID": identity.deviceID,
      "X-GoCo-Challenge-Id": challengeValue.challenge_id,
      "X-GoCo-Timestamp": String(timestamp),
      "X-GoCo-Signature": signature,
      "X-GoCo-PoW-Nonce": solution.nonce,
      "X-GoCo-PoW-Hash": solution.hash,
      "X-GoCo-PoW-Bits": String(challengeValue.pow_bits),
    },
  });
}

function identity(character) {
  const token = character.repeat(64);
  return { token, deviceID: null };
}

describe("GoCo ticket feedback protocol", () => {
  let originalFetch;
  let githubCalls;
  let activeDeviceID;

  beforeEach(() => {
    originalFetch = globalThis.fetch;
    githubCalls = [];
    globalThis.fetch = async (url, init = {}) => {
      const target = typeof url === "string" ? url : url.toString();
      githubCalls.push({ target, init });
      if (target.endsWith("/issues") && init.method === "POST") {
        return new Response(JSON.stringify({
          number: 123,
          html_url: "https://github.com/devhunk/GoCo/issues/123",
        }), { status: 201, headers: { "content-type": "application/json" } });
      }
      if (target.endsWith("/issues/123") && (!init.method || init.method === "GET")) {
        return new Response(JSON.stringify({
          number: 123,
          title: "工单标题",
          state: "open",
          updated_at: "2026-12-28T00:00:00.000Z",
          labels: [{ name: "source/app-feedback" }, { name: "status/in-progress" }],
          html_url: "https://github.com/devhunk/GoCo/issues/123",
        }), { status: 200, headers: { "content-type": "application/json" } });
      }
      if (target.includes("/issues/123/comments") && (!init.method || init.method === "GET")) {
        return new Response(JSON.stringify([{
          id: 1,
          body: `用户补充\n\n<!-- goco-feedback:user:${activeDeviceID} -->`,
          user: { login: "bot" },
          created_at: "2026-12-28T00:01:00.000Z",
        }]), { status: 200, headers: { "content-type": "application/json" } });
      }
      if (target.includes("/issues/123/comments") && init.method === "POST") {
        return new Response(JSON.stringify({
          id: 2,
          body: JSON.parse(init.body).body,
          user: { login: "bot" },
          created_at: "2026-12-28T00:02:00.000Z",
        }), { status: 201, headers: { "content-type": "application/json" } });
      }
      if (target.includes("/issues/123/timeline")) {
        return new Response(JSON.stringify([{
          event: "referenced",
          commit_id: "abcdef1234567890abcdef1234567890abcdef12",
          actor: { login: "developer" },
          created_at: "2026-12-28T00:03:00.000Z",
        }]), { status: 200, headers: { "content-type": "application/json" } });
      }
      if (target.includes("/commits/")) {
        return new Response(JSON.stringify({
          sha: "abcdef1234567890abcdef1234567890abcdef12",
          html_url: "https://github.com/devhunk/GoCo/commit/abcdef1",
          commit: {
            message: "修复反馈问题",
            author: { date: "2026-12-28T00:03:00.000Z" },
            verification: { verified: true },
          },
        }), { status: 200, headers: { "content-type": "application/json" } });
      }
      return new Response(JSON.stringify({ message: "not found" }), { status: 404 });
    };
  });

  afterEach(() => {
    globalThis.fetch = originalFetch;
  });

  it("creates a ticket, reads comments and timeline, and posts a comment", async () => {
    const kv = memoryKV();
    const env = {
      GITHUB_TOKEN: "github-secret",
      FEEDBACK_CHALLENGE_SECRET: "server-secret",
      FEEDBACK_POW_BITS: "4",
      RATE_LIMIT_KV: kv,
    };
    const user = identity("a");
    user.deviceID = await hexDigestBytes(user.token);
    activeDeviceID = user.deviceID;
    const firstChallenge = await challenge(env);
    const timestamp = Math.floor(Date.now() / 1000);
    const payload = {
      device_id: user.deviceID,
      type: "bug",
      category: "playback",
      title: "切歌没有声音",
      detail: "从歌单切歌后没有声音",
      environment: {
        platform: "ios",
        appVersion: "1.0.1",
        appBuild: "2",
      },
      submitted_at: "2026-12-28T05:00:00.000Z",
      logs: ["token=secret"],
    };
    const submitted = await worker.fetch(
      await signedRequest(env, "/v1/feedback/issues", "POST", payload, user, firstChallenge, timestamp),
      env,
    );
    assert.equal(submitted.status, 201);
    const submitData = await submitted.json();
    assert.equal(submitData.issue_number, 123);
    assert.match(submitData.ticket_token, /^[0-9a-f]{64}$/);
    const postedIssue = JSON.parse(githubCalls.find((call) => call.target.endsWith("/issues")).init.body);
    assert.ok(postedIssue.labels.includes("status/triage"));
    assert.ok(postedIssue.body.includes("goco-feedback:device-id"));
    assert.ok(!postedIssue.body.includes("token=secret"));
    const attachmentMatch = postedIssue.body.match(/\]\(https:\/\/feedback\.goco\.iodevo\.com(\/logs\/[0-9a-f]{32}\.json)\)/);
    assert.ok(attachmentMatch, `expected log attachment link in issue body:\n${postedIssue.body}`);
    assert.ok(postedIssue.body.includes("| 客户端提交时间 | 2026-12-28T05:00:00.000Z |"));
    assert.ok(postedIssue.body.includes("| 服务端接收时间 |"));

    const logRes = await worker.fetch(request(attachmentMatch[1], { method: "GET" }), env);
    assert.equal(logRes.status, 200);
    assert.equal(logRes.headers.get("content-type"), "application/json; charset=utf-8");
    assert.match(logRes.headers.get("content-disposition"), /attachment; filename="feedback-logs-[0-9a-f]{12}\.json"/);
    const logDoc = await logRes.json();
    assert.equal(logDoc.format, "goco-feedback-logs");
    assert.ok(logDoc.logs.some((line) => line.includes("token=")));

    const query = `?ticket_token=${submitData.ticket_token}`;
    const status = await worker.fetch(
      request(`/v1/feedback/issues/123${query}`, {
        method: "GET",
        headers: {
          Authorization: `Bearer ${user.token}`,
          "X-GoCo-Device-ID": user.deviceID,
        },
      }),
      env,
    );
    assert.equal(status.status, 200);
    const statusData = await status.json();
    assert.equal(statusData.status, "in_progress");
    assert.equal(statusData.comments[0].is_developer, false);
    assert.equal(statusData.timeline_events[0].commit.verified, true);

    const commentChallenge = await challenge(env);
    const comment = await worker.fetch(
      await signedRequest(
        env,
        "/v1/feedback/issues/123/comments",
        "POST",
        { body: "补充一条信息" },
        user,
        commentChallenge,
        Math.floor(Date.now() / 1000),
        query,
      ),
      env,
    );
    assert.equal(comment.status, 200);
    const commentData = await comment.json();
    assert.equal(commentData.comment.is_developer, false);
    assert.equal(commentData.comment.body, "补充一条信息");
  });

  it("marks log attachment truncated when logs exceed 700 lines", async () => {
    const kv = memoryKV();
    const env = {
      GITHUB_TOKEN: "github-secret",
      FEEDBACK_CHALLENGE_SECRET: "server-secret",
      FEEDBACK_POW_BITS: "4",
      RATE_LIMIT_KV: kv,
    };
    const user = identity("c");
    user.deviceID = await hexDigestBytes(user.token);
    activeDeviceID = user.deviceID;
    const firstChallenge = await challenge(env);
    const timestamp = Math.floor(Date.now() / 1000);
    const logs = Array.from({ length: 705 }, (_, index) => `line-${index}`);
    const payload = {
      device_id: user.deviceID,
      type: "bug",
      category: "playback",
      title: "超长日志测试",
      detail: "验证日志截断标记",
      environment: {
        platform: "ios",
        appVersion: "1.0.1",
        appBuild: "2",
      },
      logs,
    };
    const submitted = await worker.fetch(
      await signedRequest(env, "/v1/feedback/issues", "POST", payload, user, firstChallenge, timestamp),
      env,
    );
    assert.equal(submitted.status, 201);
    const postedIssue = JSON.parse(githubCalls.find((call) => call.target.endsWith("/issues")).init.body);
    const attachmentMatch = postedIssue.body.match(/\]\(https:\/\/feedback\.goco\.iodevo\.com(\/logs\/[0-9a-f]{32}\.json)\)/);
    assert.ok(attachmentMatch);
    const logRes = await worker.fetch(request(attachmentMatch[1], { method: "GET" }), env);
    assert.equal(logRes.status, 200);
    const logDoc = await logRes.json();
    assert.equal(logDoc.truncated, true);
    assert.equal(logDoc.logs.length, 700);
  });

  it("cleans up stored log attachment when GitHub issue creation fails", async () => {
    const kv = memoryKV();
    const env = {
      GITHUB_TOKEN: "github-secret",
      FEEDBACK_CHALLENGE_SECRET: "server-secret",
      FEEDBACK_POW_BITS: "4",
      RATE_LIMIT_KV: kv,
    };
    globalThis.fetch = async () => new Response("server error", { status: 500 });
    const user = identity("d");
    user.deviceID = await hexDigestBytes(user.token);
    activeDeviceID = user.deviceID;
    const firstChallenge = await challenge(env);
    const timestamp = Math.floor(Date.now() / 1000);
    const payload = {
      device_id: user.deviceID,
      type: "bug",
      category: "playback",
      title: "创建工单失败",
      detail: "验证 KV 日志清理",
      environment: {
        platform: "ios",
        appVersion: "1.0.1",
        appBuild: "2",
      },
      logs: ["line-1"],
    };
    const submitted = await worker.fetch(
      await signedRequest(env, "/v1/feedback/issues", "POST", payload, user, firstChallenge, timestamp),
      env,
    );
    assert.equal(submitted.status, 502);
    assert.deepEqual(
      Array.from(kv.store.keys()).filter((key) => key.startsWith("goco:feedback:log:")),
      [],
    );
  });

  it("supports private device messages and answers", async () => {
    const env = {
      GITHUB_TOKEN: "github-secret",
      FEEDBACK_CHALLENGE_SECRET: "server-secret",
      FEEDBACK_ADMIN_TOKEN: "admin-secret",
      RATE_LIMIT_KV: memoryKV(),
    };
    const user = identity("b");
    user.deviceID = await hexDigestBytes(user.token);
    activeDeviceID = user.deviceID;
    const created = await worker.fetch(
      request("/v1/admin/device-messages", {
        method: "POST",
        headers: { "X-GoCo-Admin-Token": "admin-secret" },
        body: {
          device_id: user.deviceID,
          key: "question-1",
          title: "能补充一下设备吗",
          description: "只用于定位问题",
          questions: [{
            id: "device",
            question: "设备型号",
            type: "single_select",
            required: true,
            allow_other: true,
            options: [{ id: "iphone", label: "iPhone" }],
          }],
        },
      }),
      env,
    );
    assert.equal(created.status, 201);
    const headers = {
      Authorization: `Bearer ${user.token}`,
      "X-GoCo-Device-ID": user.deviceID,
    };
    const pending = await worker.fetch(
      request("/v1/device-messages", { method: "GET", headers }),
      env,
    );
    assert.equal(pending.status, 200);
    const pendingData = await pending.json();
    assert.equal(pendingData[0].key, "question-1");

    const answered = await worker.fetch(
      request("/v1/device-messages/question-1/responses", {
        method: "POST",
        headers,
        body: {
          dismissed: false,
          answers: [{
            question_id: "device",
            selected_option_ids: ["iphone"],
            other_text: "",
          }],
        },
      }),
      env,
    );
    assert.equal(answered.status, 200);
    const after = await worker.fetch(
      request("/v1/device-messages", { method: "GET", headers }),
      env,
    );
    assert.deepEqual(await after.json(), []);
    const responses = await worker.fetch(
      request(`/v1/admin/device-messages/responses?device_id=${user.deviceID}`, {
        method: "GET",
        headers: { "X-GoCo-Admin-Token": "admin-secret" },
      }),
      env,
    );
    const responseData = await responses.json();
    assert.equal(responseData.responses[0].answers[0].selected_option_ids[0], "iphone");
  });

  it("rolls back dedup/rate limits and returns 502 JSON when GitHub throws or fails", async () => {
    const kv = memoryKV();
    const env = {
      GITHUB_TOKEN: "github-secret",
      FEEDBACK_CHALLENGE_SECRET: "server-secret",
      FEEDBACK_POW_BITS: "4",
      RATE_LIMIT_KV: kv,
    };
    const user = identity("e");
    user.deviceID = await hexDigestBytes(user.token);
    activeDeviceID = user.deviceID;
    const payload = {
      device_id: user.deviceID,
      type: "bug",
      category: "playback",
      title: "网络异常回滚测试",
      detail: "验证失败后可以立即重试",
      environment: { platform: "ios", appVersion: "1.0.1", appBuild: "2" },
    };

    // 1. Thrown network error -> 502 JSON + dedup & rate keys rolled back
    globalThis.fetch = async () => { throw new TypeError("fetch failed"); };
    const failedNet = await worker.fetch(
      await signedRequest(env, "/v1/feedback/issues", "POST", payload, user, await challenge(env), Math.floor(Date.now() / 1000)),
      env,
    );
    assert.equal(failedNet.status, 502);
    assert.equal(Array.from(kv.store.keys()).filter((k) => k.startsWith("goco:feedback:dedup:")).length, 0);
    assert.equal(Array.from(kv.store.keys()).filter((k) => k.startsWith("goco:feedback:rate:")).length, 0);

    // 2. HTTP 500 -> 502 JSON + dedup & rate keys rolled back
    globalThis.fetch = async () => new Response("boom", { status: 500 });
    const failedHttp = await worker.fetch(
      await signedRequest(env, "/v1/feedback/issues", "POST", payload, user, await challenge(env), Math.floor(Date.now() / 1000)),
      env,
    );
    assert.equal(failedHttp.status, 502);
    assert.equal(Array.from(kv.store.keys()).filter((k) => k.startsWith("goco:feedback:dedup:")).length, 0);

    // 3. Immediate retry with identical payload succeeds once GitHub recovers
    globalThis.fetch = async () => new Response(JSON.stringify({
      number: 123,
      html_url: "https://github.com/devhunk/GoCo/issues/123",
    }), { status: 201, headers: { "content-type": "application/json" } });
    const retryOk = await worker.fetch(
      await signedRequest(env, "/v1/feedback/issues", "POST", payload, user, await challenge(env), Math.floor(Date.now() / 1000)),
      env,
    );
    assert.equal(retryOk.status, 201);
    const { ticket_token: ticketToken } = await retryOk.json();

    // 4. Status and comment endpoints return 502 JSON on thrown GitHub errors
    globalThis.fetch = async () => { throw new TypeError("network down"); };
    const statusFail = await worker.fetch(
      request(`/v1/feedback/issues/123?ticket_token=${ticketToken}`, {
        method: "GET",
        headers: { Authorization: `Bearer ${user.token}`, "X-GoCo-Device-ID": user.deviceID },
      }),
      env,
    );
    assert.equal(statusFail.status, 502);
    const commentFail = await worker.fetch(
      await signedRequest(
        env,
        "/v1/feedback/issues/123/comments",
        "POST",
        { body: "重试评论" },
        user,
        await challenge(env),
        Math.floor(Date.now() / 1000),
        `?ticket_token=${ticketToken}`,
      ),
      env,
    );
    assert.equal(commentFail.status, 502);
    assert.equal(Array.from(kv.store.keys()).filter((k) => k.startsWith("goco:feedback:comment-rate:")).length, 0);
  });

  it("throttles comments and validates/TTLs device message replies", async () => {
    const kv = memoryKV();
    const env = {
      GITHUB_TOKEN: "github-secret",
      FEEDBACK_CHALLENGE_SECRET: "server-secret",
      FEEDBACK_ADMIN_TOKEN: "admin-secret",
      FEEDBACK_POW_BITS: "0",
      RATE_LIMIT_KV: kv,
    };
    const user = identity("f");
    user.deviceID = await hexDigestBytes(user.token);
    activeDeviceID = user.deviceID;
    const headers = { Authorization: `Bearer ${user.token}`, "X-GoCo-Device-ID": user.deviceID };

    // Create issue to get valid ticket_token
    const createdIssue = await worker.fetch(
      await signedRequest(
        env,
        "/v1/feedback/issues",
        "POST",
        {
          device_id: user.deviceID,
          type: "bug",
          category: "playback",
          title: "评论限流测试",
          detail: "验证单工单限流",
          environment: { platform: "ios", appVersion: "1.0.1", appBuild: "2" },
        },
        user,
        await challenge(env),
        Math.floor(Date.now() / 1000),
      ),
      env,
    );
    const { ticket_token: ticketToken } = await createdIssue.json();
    for (let i = 0; i < 15; i += 1) {
      const ok = await worker.fetch(
        await signedRequest(
          env,
          "/v1/feedback/issues/123/comments",
          "POST",
          { body: `评论 ${i}` },
          user,
          await challenge(env),
          Math.floor(Date.now() / 1000),
          `?ticket_token=${ticketToken}`,
        ),
        env,
      );
      assert.equal(ok.status, 200);
    }
    const throttledComment = await worker.fetch(
      await signedRequest(
        env,
        "/v1/feedback/issues/123/comments",
        "POST",
        { body: "超限评论" },
        user,
        await challenge(env),
        Math.floor(Date.now() / 1000),
        `?ticket_token=${ticketToken}`,
      ),
      env,
    );
    assert.equal(throttledComment.status, 429);
    assert.ok(Number(throttledComment.headers.get("retry-after")) >= 1);

    // Device message reply structure validation + TTL
    const createdMsg = await worker.fetch(
      request("/v1/admin/device-messages", {
        method: "POST",
        headers: { "X-GoCo-Admin-Token": "admin-secret" },
        body: {
          device_id: user.deviceID,
          key: "msg-ttl",
          title: "验证结构与 TTL",
          questions: [{
            id: "q1",
            question: "选择",
            type: "single_select",
            required: true,
            options: [{ id: "opt1", label: "选项1" }],
          }],
        },
      }),
      env,
    );
    assert.equal(createdMsg.status, 201);
    assert.equal(kv.meta.get(`goco:dm:${user.deviceID}`)?.expirationTtl, 90 * 24 * 60 * 60);

    const badOption = await worker.fetch(
      request("/v1/device-messages/msg-ttl/responses", {
        method: "POST",
        headers,
        body: { answers: [{ question_id: "q1", selected_option_ids: ["invalid-opt"] }] },
      }),
      env,
    );
    assert.equal(badOption.status, 400);

    const validReply = await worker.fetch(
      request("/v1/device-messages/msg-ttl/responses", {
        method: "POST",
        headers,
        body: { answers: [{ question_id: "q1", selected_option_ids: ["opt1"], other_text: "" }] },
      }),
      env,
    );
    assert.equal(validReply.status, 200);
    assert.equal(kv.meta.get(`goco:dm-responses:${user.deviceID}`)?.expirationTtl, 180 * 24 * 60 * 60);
  });
});
