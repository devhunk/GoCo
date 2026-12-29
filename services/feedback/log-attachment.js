const LOG_KEY_PREFIX = "goco:feedback:log:";
const LOG_TTL_SECONDS = 180 * 24 * 60 * 60;
const LOG_ID_PATTERN = /^\/logs\/([0-9a-f]{32})\.json$/;

function jsonResponse(payload, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "no-store",
      ...extraHeaders,
    },
  });
}

function makeLogID() {
  const bytes = new Uint8Array(16);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

export function logAttachmentFileName(id) {
  return `feedback-logs-${id.slice(0, 12)}.json`;
}

export async function storeLogAttachment(env, document, origin) {
  const kv = env?.RATE_LIMIT_KV;
  if (!kv || typeof kv.put !== "function") return null;
  try {
    const id = makeLogID();
    await kv.put(`${LOG_KEY_PREFIX}${id}`, JSON.stringify(document), {
      expirationTtl: LOG_TTL_SECONDS,
    });
    return {
      id,
      fileName: logAttachmentFileName(id),
      url: `${origin}/logs/${id}.json`,
    };
  } catch {
    return null;
  }
}

export async function deleteLogAttachment(env, id) {
  const kv = env?.RATE_LIMIT_KV;
  if (!kv || typeof kv.delete !== "function" || typeof id !== "string" || !id) return;
  try {
    await kv.delete(`${LOG_KEY_PREFIX}${id}`);
  } catch {
    // best effort cleanup
  }
}

export async function handleLogAttachmentRequest(request, env) {
  const url = new URL(request.url);
  const match = LOG_ID_PATTERN.exec(url.pathname);
  if (!match) return null;

  if (request.method !== "GET" && request.method !== "HEAD") {
    return jsonResponse({ ok: false, error: "不支持的请求方法" }, 405, { allow: "GET, HEAD" });
  }

  const kv = env?.RATE_LIMIT_KV;
  if (!kv || typeof kv.get !== "function") {
    return jsonResponse({ ok: false, error: "日志存储不可用" }, 503);
  }

  let stored;
  try {
    stored = await kv.get(`${LOG_KEY_PREFIX}${match[1]}`);
  } catch {
    return jsonResponse({ ok: false, error: "日志读取失败" }, 503);
  }
  if (stored === null || stored === undefined) {
    return jsonResponse({ ok: false, error: "日志文件不存在或已过期" }, 404);
  }

  const fileName = logAttachmentFileName(match[1]);
  return new Response(request.method === "HEAD" ? null : stored, {
    status: 200,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "content-disposition": `attachment; filename="${fileName}"`,
      "cache-control": "private, no-store",
      "x-content-type-options": "nosniff",
    },
  });
}
