const UPSTREAM_URL = "https://coda-plugins-bot.2849846457.workers.dev/index.json";

const PERSONAL_INDEX = {
  name: "GoCo插件源",
  plugins: [],
};

function json(value, cacheControl = "no-store") {
  return new Response(JSON.stringify(value, null, 2) + "\n", {
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": cacheControl,
      "access-control-allow-origin": "*",
    },
  });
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

async function mirrorIndex() {
  const document = await upstreamIndex();
  return {
    name: "GoCo插件源",
    plugins: document.plugins,
  };
}

export default {
  async fetch(request) {
    const url = new URL(request.url);
    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method Not Allowed", { status: 405 });
    }

    if (url.pathname === "/index.json" || url.pathname === "/mirror/index.json") {
      try {
        const response = json(await mirrorIndex(), "public, max-age=300");
        return request.method === "HEAD" ? new Response(null, response) : response;
      } catch (error) {
        return json({ name: "GoCo插件源", plugins: [], error: String(error) }, "no-store");
      }
    }

    if (url.pathname === "/custom/index.json") {
      const response = json(PERSONAL_INDEX, "public, max-age=60");
      return request.method === "HEAD" ? new Response(null, response) : response;
    }

    return json({
      name: "GoCo 插件源",
      endpoints: ["/index.json", "/mirror/index.json", "/custom/index.json"],
    }, "public, max-age=60");
  },
};
