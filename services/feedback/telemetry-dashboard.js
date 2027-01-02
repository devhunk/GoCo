import { DASHBOARD_CSS } from "./dashboard/styles.js";
import { buildDashboardHtml } from "./dashboard/template.js";
import { CHINA_MAP_VIEWBOX, CHINA_PROVINCES, CHINA_SOUTH_SEA_INSET } from "./dashboard/china-map-data.js";
import { CLIENT_CORE_JS } from "./dashboard/client-core.js";
import { CLIENT_CHARTS_JS } from "./dashboard/client-charts.js";
import { CLIENT_DRAWER_JS } from "./dashboard/client-drawer.js";
import { CLIENT_VIEWS_JS } from "./dashboard/client-views.js";
import { CLIENT_SPONSOR_JS } from "./dashboard/client-sponsor.js";
import { CLIENT_MAIN_JS } from "./dashboard/client-main.js";

function bytesToHex(bytes) {
  let out = "";
  for (let i = 0; i < bytes.length; i += 1) {
    out += bytes[i].toString(16).padStart(2, "0");
  }
  return out;
}

export function escapeHtml(value) {
  if (value === null || value === undefined) return "";
  return String(value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function createNonce() {
  const bytes = new Uint8Array(16);
  crypto.getRandomValues(bytes);
  return bytesToHex(bytes);
}

function serializeForInlineScript(data) {
  return JSON.stringify(data)
    .replace(/</g, "\\u003c")
    .replace(/>/g, "\\u003e")
    .replace(/&/g, "\\u0026")
    .replace(/\u2028/g, "\\u2028")
    .replace(/\u2029/g, "\\u2029");
}

const EMBEDDED_CHINA_MAP_JSON = serializeForInlineScript({
  viewBox: CHINA_MAP_VIEWBOX,
  inset: CHINA_SOUTH_SEA_INSET,
  provinces: CHINA_PROVINCES,
});

export function renderTelemetryDashboardResponse({ authenticated = false, isHead = false } = {}) {
  const nonce = createNonce();
  const initialAuth = authenticated ? "true" : "false";
  const coreJs = CLIENT_CORE_JS.replace("__INITIAL_AUTH__", initialAuth);
  const bodyHtml = buildDashboardHtml({ authenticated });

  const html = `<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex,nofollow">
<meta name="color-scheme" content="light dark">
<title>GoCo 数据监测</title>
<style>${DASHBOARD_CSS}</style>
</head>
<body>${bodyHtml}
<script nonce="${nonce}">
window.__GOCO_CHINA_MAP__ = ${EMBEDDED_CHINA_MAP_JSON};
(() => {
  "use strict";
${coreJs}
${CLIENT_CHARTS_JS}
${CLIENT_DRAWER_JS}
${CLIENT_VIEWS_JS}
${CLIENT_SPONSOR_JS}
${CLIENT_MAIN_JS}
})();
</script>
</body>
</html>`;

  const headers = {
    "content-type": "text/html; charset=utf-8",
    "content-security-policy": `default-src 'none'; script-src 'nonce-${nonce}'; style-src 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'`,
    "x-frame-options": "DENY",
    "x-content-type-options": "nosniff",
    "referrer-policy": "no-referrer",
    "cache-control": "no-store",
    "x-robots-tag": "noindex, nofollow",
  };

  return new Response(isHead ? null : html, { status: 200, headers });
}
