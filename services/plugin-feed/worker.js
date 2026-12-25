const UPSTREAM_URL = "https://coda-plugins-bot.2849846457.workers.dev/index.json";
const DEFAULT_PUBLIC_BASE_URL = "https://plugins.iodevo.com";

const PERSONAL_INDEX = {
  name: "GoCo插件源",
  plugins: [],
};

function getPublicBaseURL(env) {
  const raw = typeof env?.PUBLIC_BASE_URL === "string" ? env.PUBLIC_BASE_URL.trim() : "";
  const candidate = raw || DEFAULT_PUBLIC_BASE_URL;
  return candidate.replace(/\/+$/, "");
}

function json(value, status = 200, cacheControl = "no-store") {
  return new Response(JSON.stringify(value, null, 2) + "\n", {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": cacheControl,
      "access-control-allow-origin": "*",
    },
  });
}

export function isSafeHttpsUrl(value) {
  if (typeof value !== "string" || !value.trim()) return false;
  try {
    const parsed = new URL(value.trim());
    return parsed.protocol === "https:" && Boolean(parsed.hostname);
  } catch {
    return false;
  }
}

export function proxyPackageUrl(publicBase, plugin) {
  if (!plugin || typeof plugin.id !== "string" || !plugin.id.trim()) return plugin?.url;
  if (!isSafeHttpsUrl(plugin.url)) return plugin.url;
  const base = String(publicBase || DEFAULT_PUBLIC_BASE_URL).replace(/\/+$/, "");
  const encodedID = encodeURIComponent(plugin.id.trim());
  const version = typeof plugin.version === "string" ? plugin.version.trim() : "";
  if (version) {
    return `${base}/pkg/${encodedID}/${encodeURIComponent(version)}.codaplugin`;
  }
  return `${base}/pkg/${encodedID}.codaplugin`;
}

export function rewritePlugins(plugins, publicBase) {
  if (!Array.isArray(plugins)) return [];
  return plugins.map((plugin) => {
    if (!plugin || typeof plugin !== "object") return plugin;
    return {
      ...plugin,
      url: proxyPackageUrl(publicBase, plugin),
    };
  });
}

export function parsePackagePath(pathname) {
  if (!pathname.startsWith("/pkg/")) return null;
  const rest = pathname.slice("/pkg/".length);
  const segments = rest.split("/");
  if (segments.length === 1) {
    const file = segments[0];
    if (!file.endsWith(".codaplugin")) return null;
    const rawID = file.slice(0, -".codaplugin".length);
    if (!rawID) return null;
    try {
      const id = decodeURIComponent(rawID).trim();
      if (!id) return null;
      return { id, version: null };
    } catch {
      return { error: "invalid_encoding" };
    }
  }
  if (segments.length === 2) {
    const [rawID, file] = segments;
    if (!rawID || !file.endsWith(".codaplugin")) return null;
    const rawVersion = file.slice(0, -".codaplugin".length);
    if (!rawVersion) return null;
    try {
      const id = decodeURIComponent(rawID).trim();
      const version = decodeURIComponent(rawVersion).trim();
      if (!id || !version) return null;
      return { id, version };
    } catch {
      return { error: "invalid_encoding" };
    }
  }
  return null;
}

async function upstreamIndex() {
  const response = await fetch(UPSTREAM_URL, {
    cf: { cacheTtl: 300, cacheEverything: true },
  });
  if (!response.ok) throw new Error(`upstream HTTP ${response.status}`);
  const document = await response.json();
  if (!Array.isArray(document.plugins)) throw new Error("upstream plugins is not an array");
  return document;
}

async function handlePackageProxy(request, pathname) {
  const parsed = parsePackagePath(pathname);
  if (!parsed) return json({ error: "not found" }, 404, "no-store");
  if (parsed.error === "invalid_encoding") {
    return json({ error: "invalid package path encoding" }, 400, "no-store");
  }

  let upstreamPlugins = [];
  try {
    const doc = await upstreamIndex();
    upstreamPlugins = doc.plugins;
  } catch (error) {
    return json({ error: `failed to load plugin index: ${String(error)}` }, 502, "no-store");
  }

  const allPlugins = [...PERSONAL_INDEX.plugins, ...upstreamPlugins];
  const entry = allPlugins.find((item) => item && typeof item.id === "string" && item.id.trim() === parsed.id);
  if (!entry || !isSafeHttpsUrl(entry.url)) {
    return json({ error: "plugin not found" }, 404, "no-store");
  }

  const entryVersion = typeof entry.version === "string" ? entry.version.trim() : "";
  if (parsed.version !== null && parsed.version !== entryVersion) {
    return json({ error: "plugin version outdated, please refresh index" }, 404, "no-store");
  }

  let upstreamResponse;
  try {
    upstreamResponse = await fetch(entry.url.trim(), {
      method: request.method === "HEAD" ? "HEAD" : "GET",
      redirect: "follow",
      cf: { cacheTtl: 3600, cacheEverything: true },
      headers: {
        "user-agent": "GoCo-Plugin-Feed/1.0",
      },
    });
  } catch (error) {
    return json({ error: `upstream download failed: ${String(error)}` }, 502, "no-store");
  }

  if (!upstreamResponse.ok) {
    return json({ error: `upstream HTTP ${upstreamResponse.status}` }, 502, "no-store");
  }

  if (upstreamResponse.url && !isSafeHttpsUrl(upstreamResponse.url)) {
    return json({ error: "upstream redirected to non-https url" }, 502, "no-store");
  }

  const headers = new Headers();
  headers.set(
    "content-type",
    upstreamResponse.headers.get("content-type") || "application/octet-stream",
  );
  const contentLength = upstreamResponse.headers.get("content-length");
  if (contentLength) {
    headers.set("content-length", contentLength);
  }
  const sha256 = typeof entry.sha256 === "string" ? entry.sha256.trim() : "";
  if (sha256) {
    headers.set("etag", `"${sha256}"`);
  } else {
    const upstreamEtag = upstreamResponse.headers.get("etag");
    if (upstreamEtag) headers.set("etag", upstreamEtag);
  }
  headers.set(
    "cache-control",
    parsed.version !== null ? "public, max-age=604800, immutable" : "public, max-age=3600",
  );
  headers.set("access-control-allow-origin", "*");
  headers.set("x-goco-plugin-id", entry.id.trim());

  return new Response(request.method === "HEAD" ? null : upstreamResponse.body, {
    status: 200,
    headers,
  });
}

export default {
  async fetch(request, env = {}) {
    const url = new URL(request.url);
    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method Not Allowed", { status: 405 });
    }

    const publicBase = getPublicBaseURL(env);

    if (url.pathname.startsWith("/pkg/")) {
      return handlePackageProxy(request, url.pathname);
    }

    if (url.pathname === "/index.json" || url.pathname === "/mirror/index.json") {
      try {
        const document = await upstreamIndex();
        const response = json(
          {
            name: "GoCo插件源",
            plugins: rewritePlugins(document.plugins, publicBase),
          },
          200,
          "public, max-age=300",
        );
        return request.method === "HEAD" ? new Response(null, response) : response;
      } catch (error) {
        return json({ name: "GoCo插件源", plugins: [], error: String(error) }, 200, "no-store");
      }
    }

    if (url.pathname === "/raw/index.json") {
      try {
        const document = await upstreamIndex();
        const response = json(
          {
            name: "GoCo插件源",
            plugins: document.plugins,
          },
          200,
          "public, max-age=300",
        );
        return request.method === "HEAD" ? new Response(null, response) : response;
      } catch (error) {
        return json({ name: "GoCo插件源", plugins: [], error: String(error) }, 200, "no-store");
      }
    }

    if (url.pathname === "/custom/index.json") {
      const response = json(
        {
          name: PERSONAL_INDEX.name,
          plugins: rewritePlugins(PERSONAL_INDEX.plugins, publicBase),
        },
        200,
        "public, max-age=60",
      );
      return request.method === "HEAD" ? new Response(null, response) : response;
    }

    return json(
      {
        name: "GoCo 插件源",
        endpoints: [
          "/index.json",
          "/mirror/index.json",
          "/raw/index.json",
          "/custom/index.json",
          "/pkg/:id/:version.codaplugin",
          "/pkg/:id.codaplugin",
        ],
      },
      200,
      "public, max-age=60",
    );
  },
};
