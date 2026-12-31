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

export function renderTelemetryDashboardResponse({ authenticated = false, isHead = false } = {}) {
  const nonce = createNonce();
  const initialAuth = authenticated ? "true" : "false";
  const html = `<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex,nofollow">
<meta name="color-scheme" content="light dark">
<title>GoCo 数据监测</title>
<style>
:root {
  --bg: #f4f7f6;
  --surface: #ffffff;
  --surface-subtle: #f8faf9;
  --surface-muted: #eef3f1;
  --border: #dfe7e4;
  --border-strong: #c8d5d1;
  --text: #14211e;
  --muted: #5f706b;
  --accent: #0a8073;
  --accent-bright: #0ea591;
  --accent-soft: rgba(14, 165, 145, 0.11);
  --good: #0b7358;
  --good-soft: rgba(16, 150, 113, 0.12);
  --warn: #985409;
  --warn-soft: rgba(217, 119, 6, 0.13);
  --bad: #c4302b;
  --bad-soft: rgba(220, 38, 38, 0.11);
  --info: #2563eb;
  --info-soft: rgba(37, 99, 235, 0.1);
  --shadow: 0 1px 2px rgba(15, 32, 27, 0.04);
  --radius: 14px;
  --mono: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg: #0c1412;
    --surface: #121d1a;
    --surface-subtle: #16221f;
    --surface-muted: #1c2b27;
    --border: #263632;
    --border-strong: #364b46;
    --text: #e8f1ef;
    --muted: #99aba6;
    --accent: #3fd3bc;
    --accent-bright: #25b8a2;
    --accent-soft: rgba(63, 211, 188, 0.14);
    --good: #4ade9f;
    --good-soft: rgba(74, 222, 159, 0.13);
    --warn: #fbbf24;
    --warn-soft: rgba(251, 191, 36, 0.14);
    --bad: #fb8781;
    --bad-soft: rgba(251, 135, 129, 0.14);
    --info: #7cb3ff;
    --info-soft: rgba(124, 179, 255, 0.14);
    --shadow: none;
  }
}
* { box-sizing: border-box; }
html { min-width: 320px; background: var(--bg); }
body {
  margin: 0;
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Hiragino Sans GB", sans-serif;
  background: var(--bg);
  color: var(--text);
  font-size: 14px;
  line-height: 1.5;
  -webkit-font-smoothing: antialiased;
}
button, input, select { font: inherit; color: inherit; }
button, select, input { min-height: 38px; }
button { cursor: pointer; }
button:disabled { cursor: not-allowed; opacity: 0.45; }
:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
h1, h2, h3, p { margin-top: 0; }
.hidden { display: none !important; }
.mono { font-family: var(--mono); font-variant-numeric: tabular-nums; }
.num { font-variant-numeric: tabular-nums; }
.muted { color: var(--muted); }
.small { font-size: 12px; }
.card {
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: var(--radius);
  box-shadow: var(--shadow);
}
.btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 6px;
  border: 1px solid transparent;
  border-radius: 9px;
  padding: 7px 14px;
  background: var(--accent);
  color: #ffffff;
  font-weight: 600;
  white-space: nowrap;
}
.btn:hover:not(:disabled) { filter: brightness(0.96); }
.btn.secondary {
  background: var(--surface);
  color: var(--text);
  border-color: var(--border);
}
.btn.ghost {
  background: transparent;
  color: var(--muted);
  border-color: transparent;
}
.btn.small { min-height: 32px; padding: 4px 10px; font-size: 12px; }
.link-btn {
  background: none;
  border: 0;
  padding: 5px 0;
  min-height: 30px;
  display: inline-flex;
  align-items: center;
  color: var(--accent);
  font-weight: 600;
  text-align: left;
}
select, input[type="text"], input[type="password"] {
  background: var(--surface);
  border: 1px solid var(--border-strong);
  border-radius: 9px;
  padding: 7px 11px;
}
select { padding-right: 30px; }
input::placeholder { color: var(--muted); opacity: 0.8; }

/* Login */
.login-shell {
  min-height: 100vh;
  display: grid;
  place-items: center;
  padding: 20px;
}
.login-card { width: 100%; max-width: 420px; padding: 30px; }
.login-mark, .brand-mark {
  display: inline-grid;
  place-items: center;
  background: linear-gradient(145deg, #19b8a2, #0a8073);
  color: #ffffff;
  font-weight: 800;
  letter-spacing: -0.04em;
}
.login-mark { width: 46px; height: 46px; border-radius: 13px; font-size: 22px; margin-bottom: 18px; }
.login-card h1 { font-size: 23px; margin-bottom: 6px; letter-spacing: -0.02em; }
.field-label { display: block; margin: 22px 0 8px; font-size: 13px; font-weight: 600; }
.login-input { width: 100%; }
.login-submit { width: 100%; margin-top: 14px; min-height: 42px; }
.error-banner {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  padding: 11px 14px;
  border: 1px solid rgba(220, 38, 38, 0.3);
  border-radius: 10px;
  background: var(--bad-soft);
  color: var(--bad);
  font-size: 13px;
}
.login-card .error-banner { margin-top: 14px; }

/* Top bar and navigation */
.topbar {
  position: relative;
  background: var(--surface);
  border-bottom: 1px solid var(--border);
}
.topbar-inner {
  max-width: 1280px;
  margin: 0 auto;
  padding: 12px 24px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 18px;
}
.brand { display: flex; align-items: center; gap: 11px; min-width: 0; }
.brand-mark { width: 34px; height: 34px; border-radius: 10px; font-size: 17px; flex: none; }
.brand-title { font-size: 17px; font-weight: 700; letter-spacing: -0.01em; line-height: 1.2; }
.brand-sub { font-size: 12px; color: var(--muted); margin-top: 2px; display: flex; align-items: center; gap: 6px; }
.live-dot { width: 7px; height: 7px; border-radius: 50%; background: var(--good); display: inline-block; }
.top-actions { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; justify-content: flex-end; }
.filter-bar {
  max-width: 1280px;
  margin: 0 auto;
  padding: 0 24px 12px;
  display: flex;
  align-items: center;
  gap: 10px;
  flex-wrap: wrap;
}
.filter-item { display: flex; align-items: center; gap: 6px; font-size: 12px; color: var(--muted); }
.filter-item select { color: var(--text); font-size: 13px; min-height: 34px; padding-top: 4px; padding-bottom: 4px; }
.filter-note { font-size: 12px; color: var(--muted); margin-left: auto; }
.main-nav { position: sticky; top: 0; z-index: 20; border-bottom: 1px solid var(--border); background: var(--surface); box-shadow: 0 2px 8px rgba(15, 32, 27, 0.04); }
.nav-inner { max-width: 1280px; margin: 0 auto; padding: 0 24px; display: flex; gap: 6px; overflow-x: auto; }
.nav-tab {
  min-height: 46px;
  padding: 0 16px;
  border: 0;
  border-bottom: 2px solid transparent;
  background: transparent;
  color: var(--muted);
  font-weight: 600;
  white-space: nowrap;
}
.nav-tab[aria-selected="true"] { color: var(--accent); border-bottom-color: var(--accent); }
.nav-badge {
  display: inline-flex;
  min-width: 19px;
  height: 19px;
  padding: 0 5px;
  margin-left: 5px;
  align-items: center;
  justify-content: center;
  border-radius: 999px;
  font-size: 11px;
  background: var(--warn-soft);
  color: var(--warn);
}

.wrap { max-width: 1280px; margin: 0 auto; padding: 22px 24px 56px; }
.view-panel { display: none; }
.view-panel.active { display: block; }
.view-panel, #inspect-heading { scroll-margin-top: 60px; }
.view-stack { display: flex; flex-direction: column; gap: 18px; }
#app-view.is-loading .view-panel.active { opacity: 0.64; transition: opacity 0.15s; }

/* Health summary */
.health-banner {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 18px;
  padding: 20px 22px;
  border-radius: var(--radius);
  border: 1px solid var(--border);
  background: var(--surface);
  position: relative;
  overflow: hidden;
}
.health-banner::before { content: ""; position: absolute; left: 0; top: 0; bottom: 0; width: 4px; background: var(--muted); }
.health-banner.good { background: linear-gradient(90deg, var(--good-soft), var(--surface) 52%); border-color: rgba(11,115,88,0.22); }
.health-banner.good::before { background: var(--good); }
.health-banner.warn { background: linear-gradient(90deg, var(--warn-soft), var(--surface) 52%); border-color: rgba(152,84,9,0.25); }
.health-banner.warn::before { background: var(--warn); }
.health-banner.bad { background: linear-gradient(90deg, var(--bad-soft), var(--surface) 52%); border-color: rgba(196,48,43,0.26); }
.health-banner.bad::before { background: var(--bad); }
.health-banner.neutral::before { background: var(--info); }
.health-copy h2 { font-size: 19px; margin: 0 0 4px; letter-spacing: -0.01em; }
.health-copy p { margin: 0; color: var(--muted); font-size: 13px; }

.health-grid { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 12px; }
.health-card { padding: 17px 18px 16px; display: flex; flex-direction: column; gap: 10px; text-align: left; border: 1px solid var(--border); background: var(--surface); color: var(--text); border-radius: var(--radius); }
.health-card:hover { border-color: var(--border-strong); }
.health-card-head { display: flex; align-items: center; justify-content: space-between; gap: 8px; font-weight: 600; font-size: 13px; }
.status-tag {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  padding: 2px 8px;
  border-radius: 999px;
  font-size: 11px;
  font-weight: 600;
  white-space: nowrap;
  background: var(--surface-muted);
  color: var(--muted);
}
.status-tag::before { content: ""; width: 6px; height: 6px; border-radius: 50%; background: currentColor; }
.status-tag.ok { background: var(--good-soft); color: var(--good); }
.status-tag.warn, .status-tag.insufficient { background: var(--warn-soft); color: var(--warn); }
.status-tag.bad { background: var(--bad-soft); color: var(--bad); }
.health-value { display: flex; align-items: baseline; gap: 8px; }
.health-value .big { font-size: 30px; font-weight: 750; letter-spacing: -0.03em; line-height: 1.1; font-variant-numeric: tabular-nums; }
.health-value .unit { font-size: 12px; color: var(--muted); font-weight: 500; }
.meter { height: 7px; border-radius: 999px; background: var(--surface-muted); overflow: hidden; }
.meter-fill { height: 100%; border-radius: 999px; background: var(--accent-bright); }
.meter-fill.good { background: var(--good); }
.meter-fill.warn { background: #d97706; }
.meter-fill.bad { background: var(--bad); }
.meter-fill.insufficient { background: var(--border-strong); }
.health-foot { font-size: 12px; color: var(--muted); display: flex; justify-content: space-between; gap: 8px; }

.scale-strip { display: grid; grid-template-columns: repeat(5, minmax(0, 1fr)); background: var(--surface); border: 1px solid var(--border); border-radius: var(--radius); padding: 16px 0; }
.scale-item { padding: 0 20px; border-right: 1px solid var(--border); }
.scale-item:last-child { border-right: 0; }
.scale-label { font-size: 12px; color: var(--muted); }
.scale-value { font-size: 24px; font-weight: 700; margin-top: 3px; font-variant-numeric: tabular-nums; letter-spacing: -0.02em; }
.scale-sub { font-size: 12px; color: var(--muted); margin-top: 2px; }

/* Panels and headings */
.overview-main { display: grid; grid-template-columns: minmax(0, 2fr) minmax(300px, 1fr); gap: 18px; align-items: stretch; }
.panel-pad { padding: 20px 22px; }
.section-head { display: flex; align-items: flex-start; justify-content: space-between; gap: 12px; margin-bottom: 14px; flex-wrap: wrap; }
.section-head h2, .section-head h3 { margin: 0; font-size: 16px; font-weight: 700; letter-spacing: -0.01em; }
.section-desc { font-size: 12px; color: var(--muted); margin: 4px 0 0; }
.segmented { display: inline-flex; padding: 3px; background: var(--surface-muted); border-radius: 9px; gap: 2px; flex-wrap: wrap; }
.segmented button {
  min-height: 30px;
  padding: 4px 10px;
  border: 0;
  border-radius: 7px;
  background: transparent;
  color: var(--muted);
  font-size: 12px;
  font-weight: 600;
}
.segmented button.active { background: var(--surface); color: var(--text); box-shadow: 0 1px 3px rgba(0,0,0,0.1); }
.trend-kpis { display: flex; gap: 20px; margin: 4px 0 8px; font-size: 12px; color: var(--muted); flex-wrap: wrap; }
.trend-kpis strong { color: var(--text); font-size: 14px; margin-left: 4px; }
.trend-readout { font-size: 12px; color: var(--muted); min-height: 20px; margin-bottom: 4px; }
.trend-readout strong { color: var(--text); }
.chart-host { width: 100%; position: relative; }
.chart-host svg { width: 100%; height: auto; display: block; overflow: visible; touch-action: pan-y; }
.chart-tip {
  position: absolute;
  top: 8px;
  z-index: 2;
  padding: 7px 10px;
  border-radius: 8px;
  border: 1px solid var(--border-strong);
  background: var(--surface);
  box-shadow: 0 4px 14px rgba(10, 30, 25, 0.14);
  pointer-events: none;
  white-space: nowrap;
  font-size: 12px;
}
.chart-tip .tip-day { color: var(--muted); font-size: 11px; }
.chart-tip .tip-val { font-weight: 700; margin-top: 2px; }
.data-details { margin-top: 10px; border-top: 1px solid var(--border); padding-top: 10px; font-size: 12px; color: var(--muted); }
.data-details summary { cursor: pointer; width: fit-content; }

.retention-list { display: flex; flex-direction: column; gap: 18px; margin-top: 8px; }
.retention-head { display: flex; align-items: baseline; justify-content: space-between; margin-bottom: 7px; }
.retention-label { font-weight: 600; font-size: 13px; }
.retention-rate { font-size: 22px; font-weight: 700; font-variant-numeric: tabular-nums; }
.retention-meta { display: flex; flex-wrap: wrap; gap: 2px 10px; justify-content: space-between; font-size: 12px; color: var(--muted); margin-top: 6px; }
.note-box { margin-top: 18px; padding: 11px 12px; border-radius: 9px; background: var(--surface-subtle); font-size: 12px; color: var(--muted); }
.bottom-grid { display: grid; grid-template-columns: 1.2fr 1fr; gap: 18px; }
.mini-columns { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 20px; }
.mini-title { font-size: 12px; color: var(--muted); font-weight: 600; margin-bottom: 10px; }
.bar-list { display: flex; flex-direction: column; gap: 10px; }
.bar-row { display: grid; grid-template-columns: minmax(0, 1fr) minmax(50px, 1.2fr) auto; gap: 10px; align-items: center; font-size: 13px; }
.bar-key { overflow-wrap: anywhere; min-width: 0; }
.bar-track { height: 7px; border-radius: 999px; background: var(--surface-muted); overflow: hidden; }
.bar-fill { height: 100%; border-radius: 999px; background: var(--accent-bright); }
.bar-fill.bad { background: var(--bad); }
.bar-fill.warn { background: #d97706; }
.bar-fill.good { background: var(--good); }
.bar-fill.insufficient { background: var(--border-strong); }
.bar-val { font-variant-numeric: tabular-nums; color: var(--muted); font-size: 12px; min-width: 80px; text-align: right; white-space: nowrap; }
.issue-list { display: flex; flex-direction: column; gap: 9px; }
.issue-row { display: flex; width: 100%; justify-content: space-between; align-items: center; gap: 10px; padding: 10px 12px; border-radius: 9px; background: var(--surface-subtle); border: 1px solid transparent; color: inherit; font: inherit; font-size: 13px; text-align: left; min-height: 0; }
button.issue-row:hover { border-color: var(--border-strong); background: var(--surface-muted); }
.issue-row-main { min-width: 0; }
.issue-row-detail { font-size: 12px; color: var(--muted); margin-top: 2px; }
.empty-inline { font-size: 12px; color: var(--muted); padding: 6px 0; }
.text-bad { color: var(--bad); font-weight: 700; }

/* Stability master-detail */
.summary-chips { display: flex; gap: 8px; flex-wrap: wrap; }
.chip-stat { padding: 5px 10px; border-radius: 8px; background: var(--surface); border: 1px solid var(--border); font-size: 12px; color: var(--muted); }
.chip-stat strong { color: var(--text); margin-right: 4px; }
.stability-layout { display: grid; grid-template-columns: 272px minmax(0, 1fr); gap: 16px; align-items: start; }
.feature-rail { padding: 8px; position: sticky; top: 60px; }
.feature-item {
  width: 100%;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  border: 0;
  background: transparent;
  padding: 12px;
  border-radius: 10px;
  text-align: left;
  min-height: 54px;
}
.feature-item:hover { background: var(--surface-subtle); }
.feature-item.active { background: var(--accent-soft); }
.feature-item-title { font-weight: 600; font-size: 13px; }
.feature-item-sub { font-size: 11px; color: var(--muted); margin-top: 2px; }
.dot { width: 8px; height: 8px; border-radius: 50%; display: inline-block; flex: none; margin-top: 5px; background: var(--muted); }
.dot.ok { background: var(--good); }
.dot.warn, .dot.insufficient { background: #d97706; }
.dot.bad { background: var(--bad); }
.feature-item-left { display: flex; gap: 10px; min-width: 0; }
.feature-detail { padding: 22px; min-height: 460px; }
.detail-hero { display: flex; align-items: flex-start; justify-content: space-between; gap: 16px; padding-bottom: 18px; border-bottom: 1px solid var(--border); }
.detail-hero h2 { font-size: 20px; margin: 0 0 4px; }
.stat-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(130px, 1fr)); gap: 10px; margin: 18px 0; }
.stat-box { background: var(--surface-subtle); border: 1px solid var(--border); border-radius: 10px; padding: 12px 14px; }
.stat-box .lbl { font-size: 12px; color: var(--muted); }
.stat-box .val { font-size: 22px; font-weight: 700; margin-top: 3px; font-variant-numeric: tabular-nums; }
.detail-grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 20px; }
.subsection { min-width: 0; }
.subsection h3 { font-size: 13px; font-weight: 600; margin: 0 0 10px; }
.subsection + .subsection { margin-top: 0; }
.detail-full { grid-column: 1 / -1; }
.empty-state { padding: 34px 18px; text-align: center; color: var(--muted); background: var(--surface-subtle); border-radius: 10px; font-size: 13px; }
.empty-state strong { display: block; color: var(--text); font-size: 14px; margin-bottom: 4px; }

/* Distributions */
.dist-layout { display: grid; grid-template-columns: minmax(0, 2fr) minmax(280px, 1fr); gap: 18px; align-items: start; }
.dist-list { display: flex; flex-direction: column; margin-top: 6px; }
.dist-row { display: grid; grid-template-columns: minmax(120px, 1.1fr) minmax(60px, 2fr) minmax(96px, auto); gap: 14px; align-items: center; padding: 11px 0; border-bottom: 1px solid var(--border); }
.dist-row:last-child { border-bottom: 0; }
.dist-name { overflow-wrap: anywhere; font-size: 13px; }
.dist-count { text-align: right; font-variant-numeric: tabular-nums; font-size: 13px; white-space: nowrap; }
.dist-count span { color: var(--muted); font-size: 12px; margin-left: 6px; }
.stack-bar { display: flex; height: 12px; border-radius: 999px; overflow: hidden; background: var(--surface-muted); margin: 12px 0 16px; }
.stack-seg { height: 100%; background: var(--accent-bright); }
.stack-seg:nth-child(2) { background: #4f86f7; }
.stack-seg:nth-child(3) { background: #f59e0b; }
.stack-seg:nth-child(4) { background: #8b5cf6; }
.legend-row { display: flex; justify-content: space-between; font-size: 12px; padding: 5px 0; color: var(--muted); }
.legend-row strong { color: var(--text); margin-left: 6px; }

/* Inspect tables */
.subtabs { display: inline-flex; gap: 4px; background: var(--surface-muted); padding: 4px; border-radius: 10px; }
.subtab { border: 0; background: transparent; border-radius: 7px; padding: 5px 14px; font-weight: 600; font-size: 13px; color: var(--muted); }
.subtab.active { background: var(--surface); color: var(--text); box-shadow: 0 1px 2px rgba(0,0,0,0.08); }
.toolbar { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; padding: 16px 18px; border-bottom: 1px solid var(--border); }
.toolbar input { font-size: 13px; }
.active-filters { display: flex; flex-wrap: wrap; gap: 6px; padding: 0 18px; }
.active-filters:not(:empty) { padding-top: 12px; }
.filter-chip { display: inline-flex; align-items: center; gap: 6px; background: var(--accent-soft); color: var(--accent); border-radius: 999px; padding: 3px 9px; font-size: 12px; font-weight: 600; }
.filter-chip button { min-height: 0; border: 0; padding: 0 2px; background: none; color: inherit; font-size: 14px; line-height: 1; }
.table-meta { margin-left: auto; font-size: 12px; color: var(--muted); }
.table-scroll { overflow-x: auto; width: 100%; }
table { width: 100%; border-collapse: collapse; font-size: 13px; }
th, td { padding: 12px 14px; text-align: left; border-bottom: 1px solid var(--border); vertical-align: top; }
th { font-size: 11px; font-weight: 600; color: var(--muted); background: var(--surface-subtle); white-space: nowrap; letter-spacing: 0.02em; }
tbody tr:last-child td { border-bottom: 0; }
tbody tr:hover td { background: var(--surface-subtle); }
td.num, th.num { text-align: right; font-variant-numeric: tabular-nums; }
.pill {
  display: inline-block;
  padding: 2px 8px;
  border-radius: 6px;
  font-size: 12px;
  font-weight: 600;
  background: var(--accent-soft);
  color: var(--accent);
  white-space: nowrap;
}
.pill.bad { background: var(--bad-soft); color: var(--bad); }
.pill.good { background: var(--good-soft); color: var(--good); }
.event-detail { padding: 4px 0 8px; }
.kv-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(210px, 1fr)); gap: 8px 18px; margin-bottom: 10px; }
.kv-item { font-size: 12px; min-width: 0; }
.kv-key { color: var(--muted); margin-right: 6px; }
.kv-val { overflow-wrap: anywhere; }
.props-pre { margin: 8px 0 0; padding: 12px; border-radius: 8px; background: var(--surface-muted); font-family: var(--mono); font-size: 11px; white-space: pre-wrap; word-break: break-word; max-height: 280px; overflow: auto; color: var(--text); }
.pager { display: flex; align-items: center; justify-content: space-between; gap: 12px; padding: 12px 18px; font-size: 12px; color: var(--muted); border-top: 1px solid var(--border); flex-wrap: wrap; }
.pager-btns { display: flex; gap: 8px; }
.skeleton { padding: 28px; color: var(--muted); text-align: center; font-size: 13px; }

@media (max-width: 1060px) {
  .health-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
  .overview-main, .bottom-grid, .dist-layout { grid-template-columns: 1fr; }
  .stability-layout { grid-template-columns: 232px minmax(0, 1fr); }
}
@media (max-width: 760px) {
  .topbar-inner { padding: 11px 14px; flex-wrap: wrap; gap: 8px 10px; }
  .top-actions { width: auto; margin-left: auto; }
  .top-actions .btn { min-height: 34px; padding: 5px 10px; font-size: 12px; }
  .filter-bar { padding: 0 14px 10px; gap: 8px; }
  .filter-item { font-size: 0; gap: 0; }
  .filter-item select { font-size: 12px; max-width: 152px; min-height: 32px; padding-left: 8px; padding-right: 24px; }
  .filter-note { font-size: 11px; margin-left: 0; width: 100%; line-height: 1.35; }
  .nav-inner { padding: 0 10px; }
  .nav-tab { min-height: 44px; padding: 0 11px; font-size: 13px; }
  .wrap { padding: 14px 12px 40px; }
  .health-banner { padding: 17px; flex-direction: column; align-items: flex-start; gap: 12px; }
  .health-grid { gap: 9px; }
  .health-card { padding: 13px; }
  .health-card-head { align-items: flex-start; flex-direction: column; gap: 5px; }
  .health-value .big { font-size: 26px; }
  .health-foot { flex-direction: column; gap: 2px; }
  .scale-strip { grid-template-columns: repeat(2, minmax(0, 1fr)); row-gap: 16px; }
  .scale-item { padding: 0 14px; }
  .scale-item:nth-child(2n) { border-right: 0; }
  .scale-item:last-child { grid-column: 1 / -1; border-top: 1px solid var(--border); padding-top: 12px; display: flex; align-items: baseline; justify-content: space-between; gap: 8px; flex-wrap: wrap; }
  .scale-item:last-child .scale-value { margin-top: 0; margin-right: auto; }
  .panel-pad, .feature-detail { padding: 16px; }
  .mini-columns, .detail-grid { grid-template-columns: 1fr; }
  .stability-layout { grid-template-columns: 1fr; }
  .feature-rail { position: static; display: flex; overflow-x: auto; gap: 6px; padding: 6px; }
  .feature-item { width: auto; min-width: 145px; flex: 1 0 auto; padding: 10px; }
  .detail-hero { flex-direction: column; }
  .dist-row { grid-template-columns: minmax(90px, 1fr) 1fr 68px; gap: 8px; }
  .toolbar input { flex: 1 1 140px; min-width: 0; }
  .col-optional { display: none; }
  th, td { padding: 11px 10px; }
}
</style>
</head>
<body>
<section id="login-view" class="login-shell${authenticated ? " hidden" : ""}">
  <form id="login-form" class="card login-card" autocomplete="on">
    <div class="login-mark">G</div>
    <h1>GoCo 数据监测</h1>
    <p class="muted small" style="margin-bottom:0">匿名聚合遥测与稳定性看板</p>
    <label class="field-label" for="admin-password-input">管理密码</label>
    <input id="admin-password-input" class="login-input" type="password" name="password" autocomplete="current-password" placeholder="请输入管理密码" required>
    <button id="login-submit" type="submit" class="btn login-submit">登录看板</button>
    <div id="login-error" class="error-banner hidden" role="alert"></div>
  </form>
</section>

<div id="app-view" class="${authenticated ? "" : "hidden"}">
  <header class="topbar">
    <div class="topbar-inner">
      <div class="brand">
        <div class="brand-mark">G</div>
        <div>
          <div class="brand-title">GoCo 数据监测</div>
          <div class="brand-sub"><span class="live-dot"></span><span id="status-text">正在连接数据</span></div>
        </div>
      </div>
      <div class="top-actions">
        <button id="refresh-btn" type="button" class="btn secondary">刷新数据</button>
        <button id="logout-btn" type="button" class="btn ghost">退出</button>
      </div>
    </div>
    <div class="filter-bar" aria-label="全局筛选">
      <label class="filter-item">时间范围
        <select id="filter-days">
          <option value="7">近 7 天</option>
          <option value="14">近 14 天</option>
          <option value="30" selected>近 30 天</option>
          <option value="90">近 90 天</option>
          <option value="365">近 365 天</option>
        </select>
      </label>
      <label class="filter-item">平台
        <select id="filter-platform">
          <option value="all" selected>全部平台</option>
          <option value="ios">iOS</option>
          <option value="watchos">watchOS</option>
        </select>
      </label>
      <label class="filter-item">渠道
        <select id="filter-channel">
          <option value="prod" selected>正式（非 Debug）</option>
          <option value="all">全部渠道（含 Debug）</option>
          <option value="appstore">App Store</option>
          <option value="testflight">TestFlight</option>
          <option value="unknown">未知渠道</option>
          <option value="debug">仅 Debug</option>
        </select>
      </label>
      <span id="filter-note" class="filter-note"></span>
    </div>
    <nav class="main-nav" aria-label="监测视图">
      <div class="nav-inner" role="tablist">
        <button type="button" class="nav-tab" role="tab" id="tab-overview" aria-controls="view-overview" aria-selected="true" data-view="overview">概览</button>
        <button type="button" class="nav-tab" role="tab" id="tab-stability" aria-controls="view-stability" aria-selected="false" data-view="stability">稳定性<span id="nav-attention-badge" class="nav-badge hidden"></span></button>
        <button type="button" class="nav-tab" role="tab" id="tab-users" aria-controls="view-users" aria-selected="false" data-view="users">用户构成</button>
        <button type="button" class="nav-tab" role="tab" id="tab-inspect" aria-controls="view-inspect" aria-selected="false" data-view="inspect">排查明细</button>
      </div>
    </nav>
  </header>

  <main class="wrap">
    <div id="global-error" class="error-banner hidden" role="alert" style="margin-bottom:16px"></div>

    <section id="view-overview" class="view-panel active" role="tabpanel" aria-labelledby="tab-overview" data-panel="overview">
      <div class="view-stack">
        <div id="health-banner" class="health-banner">
          <div class="health-copy"><h2>正在汇总健康指标…</h2><p>加载核心链路的起播、传输、同步与内容加载结果。</p></div>
        </div>

        <div id="health-grid" class="health-grid" aria-label="核心链路健康度"></div>

        <div id="scale-strip" class="scale-strip" aria-label="用户与事件规模"></div>

        <div class="overview-main">
          <div class="card panel-pad">
            <div class="section-head">
              <div>
                <h2>区间趋势</h2>
                <p class="section-desc" id="trend-range-label">按自然日统计</p>
              </div>
              <div id="trend-metric-switch" class="segmented" role="group" aria-label="趋势指标">
                <button type="button" class="active" data-metric="active_users">活跃安装</button>
                <button type="button" data-metric="new_installs">新增安装</button>
                <button type="button" data-metric="events">事件量</button>
                <button type="button" data-metric="sessions">会话数</button>
              </div>
            </div>
            <div id="trend-kpis" class="trend-kpis"></div>
            <div id="trend-readout" class="trend-readout" aria-live="polite"></div>
            <div id="trend-chart" class="chart-host" tabindex="0" role="img" aria-label="每日趋势折线图，使用左右方向键查看每日数值">
              <div id="trend-tip" class="chart-tip hidden"></div>
            </div>
            <details class="data-details">
              <summary>查看每日数据表</summary>
              <div id="trend-table" class="table-scroll" style="margin-top:10px"></div>
            </details>
          </div>

          <div class="card panel-pad">
            <div class="section-head">
              <div>
                <h2>回访留存</h2>
                <p class="section-desc">首次安装后第 N 天再次活跃的比例</p>
              </div>
            </div>
            <div id="retention-list" class="retention-list"></div>
            <div class="note-box">D1 / D7 / D30 均按首次安装队列计算，不受上方“时间范围”截断影响；尚无满 N 天历史的安装不计入分母。</div>
          </div>
        </div>

        <div class="bottom-grid">
          <div class="card panel-pad">
            <div class="section-head">
              <div><h2>当前用户画像速览</h2><p class="section-desc">按安装最近上报的环境快照统计，不受时间范围影响</p></div>
              <button type="button" class="link-btn small" data-goto="users">查看完整构成 →</button>
            </div>
            <div id="overview-snapshot" class="mini-columns"></div>
          </div>
          <div class="card panel-pad">
            <div class="section-head">
              <div><h2>需要关注</h2><p class="section-desc">所选时间范围内的失败与异常信号</p></div>
              <button type="button" class="link-btn small" data-goto="stability">进入稳定性 →</button>
            </div>
            <div id="overview-issues" class="issue-list"></div>
          </div>
        </div>
      </div>
    </section>

    <section id="view-stability" class="view-panel" role="tabpanel" aria-labelledby="tab-stability" data-panel="stability">
      <div class="view-stack">
        <div class="section-head" style="margin-bottom:0">
          <div><h2 style="font-size:20px">功能稳定性</h2><p class="section-desc">按所选时间、平台与渠道统计；异常和失败记录优先展示</p></div>
          <div id="stability-summary" class="summary-chips"></div>
        </div>
        <div class="stability-layout">
          <aside class="card feature-rail" aria-label="功能列表"><div id="feature-list" style="display:contents"></div></aside>
          <div id="feature-detail" class="card feature-detail" tabindex="-1"></div>
        </div>
      </div>
    </section>

    <section id="view-users" class="view-panel" role="tabpanel" aria-labelledby="tab-users" data-panel="users">
      <div class="view-stack">
        <div><h2 style="font-size:20px;margin-bottom:4px">用户与环境构成</h2><p class="muted small" style="margin:0">每台安装按最近一次上报版本、设备与地区归组；受平台与渠道筛选影响，不受时间范围影响。</p></div>
        <div class="dist-layout">
          <div class="card panel-pad">
            <div id="dist-dims" class="segmented" role="group" aria-label="分布维度">
              <button type="button" class="active" data-dim="version">应用版本</button>
              <button type="button" data-dim="platform">平台</button>
              <button type="button" data-dim="os_version">系统版本</button>
              <button type="button" data-dim="device_model">设备型号</button>
              <button type="button" data-dim="channel">分发渠道</button>
              <button type="button" data-dim="country">国家/地区</button>
              <button type="button" data-dim="region">省份/州</button>
              <button type="button" data-dim="as_org">运营商</button>
            </div>
            <div id="dist-caption" class="section-desc" style="margin-top:12px"></div>
            <div id="dist-list" class="dist-list"></div>
          </div>
          <div class="view-stack">
            <div class="card panel-pad">
              <div class="section-head"><div><h3>平台占比</h3></div></div>
              <div id="platform-breakdown"></div>
            </div>
            <div class="card panel-pad">
              <div class="section-head"><div><h3>主要地区</h3></div></div>
              <div id="geo-breakdown" class="bar-list"></div>
            </div>
          </div>
        </div>
      </div>
    </section>

    <section id="view-inspect" class="view-panel" role="tabpanel" aria-labelledby="tab-inspect" data-panel="inspect">
      <div class="view-stack">
        <div class="section-head" style="margin-bottom:0">
          <div><h2 id="inspect-heading" tabindex="-1" style="font-size:20px;margin-bottom:4px">排查明细</h2><p class="muted small" style="margin:0">查看端上原始上报与来源 IP 聚合；点击 IP 可直接追踪对应事件。</p></div>
          <div class="subtabs" role="tablist" aria-label="排查类型">
            <button type="button" class="subtab active" data-subtab="events" role="tab" aria-selected="true">原始事件</button>
            <button type="button" class="subtab" data-subtab="ips" role="tab" aria-selected="false">IP 聚合</button>
          </div>
        </div>

        <div id="subview-events" class="card">
          <div class="toolbar">
            <select id="ev-name" aria-label="事件类型">
              <option value="">全部事件类型</option>
              <option value="app_launch">启动应用</option>
              <option value="session_end">结束会话</option>
              <option value="playback_start">开始播放</option>
              <option value="playback_complete">播放完成</option>
              <option value="playback_error">播放报错</option>
              <option value="watch_transfer_result">手表传输结果</option>
              <option value="sync_result">同步结果</option>
              <option value="plugin_action">插件操作</option>
              <option value="search_executed">搜索</option>
              <option value="lyrics_loaded">歌词加载</option>
              <option value="update_prompt">更新提示</option>
              <option value="feedback_funnel">反馈漏斗</option>
            </select>
            <input id="ev-ip" type="text" placeholder="精确 IP" aria-label="按 IP 过滤" style="width:150px">
            <input id="ev-install" type="text" placeholder="install_id（完整精确匹配）" aria-label="按安装 ID 过滤" style="width:230px" title="服务端按完整 install_id 精确匹配">
            <button id="ev-apply" type="button" class="btn secondary">筛选</button>
            <button id="ev-reset" type="button" class="btn ghost">重置</button>
            <span id="ev-total-label" class="table-meta">-</span>
          </div>
          <div id="active-event-filters" class="active-filters"></div>
          <div class="table-scroll">
            <table aria-label="原始遥测事件">
              <thead>
                <tr>
                  <th scope="col">接收时间</th>
                  <th scope="col">事件</th>
                  <th scope="col">版本 / 渠道</th>
                  <th scope="col" class="col-optional">来源</th>
                  <th scope="col" class="col-optional">安装 ID</th>
                  <th scope="col">详情</th>
                </tr>
              </thead>
              <tbody id="events-body"><tr><td colspan="6" class="skeleton">进入此视图后加载事件</td></tr></tbody>
            </table>
          </div>
          <div class="pager">
            <span id="ev-summary">0 条记录</span>
            <div class="pager-btns">
              <button id="ev-prev" type="button" class="btn secondary small">上一页</button>
              <button id="ev-next" type="button" class="btn secondary small">下一页</button>
            </div>
          </div>
        </div>

        <div id="subview-ips" class="card hidden">
          <div class="toolbar">
            <input id="ip-search" type="text" placeholder="筛选当前页 IP / 地区 / 运营商" aria-label="筛选 IP 列表" style="width:260px">
            <select id="ip-sort" aria-label="IP 排序">
              <option value="event_count">按事件量排序</option>
              <option value="error_count">按错误数排序</option>
              <option value="last_seen_at">按最近上报排序</option>
            </select>
            <span id="ip-total-label" class="table-meta">-</span>
          </div>
          <div class="table-scroll">
            <table aria-label="IP 聚合">
              <thead>
                <tr>
                  <th scope="col">IP 地址</th>
                  <th scope="col">地理位置</th>
                  <th scope="col" class="col-optional">ASN / 运营商</th>
                  <th scope="col" class="num">独立安装</th>
                  <th scope="col" class="num">事件数</th>
                  <th scope="col" class="num">错误数</th>
                  <th scope="col" class="col-optional">最近上报</th>
                </tr>
              </thead>
              <tbody id="ips-body"><tr><td colspan="7" class="skeleton">正在加载 IP 数据</td></tr></tbody>
            </table>
          </div>
          <div class="pager">
            <span id="ip-summary">仅显示当前页聚合</span>
            <div class="pager-btns">
              <button id="ip-prev" type="button" class="btn secondary small">上一页</button>
              <button id="ip-next" type="button" class="btn secondary small">下一页</button>
            </div>
          </div>
        </div>
      </div>
    </section>
  </main>
</div>

<script nonce="${nonce}">
(() => {
  "use strict";

  const state = {
    authenticated: ${initialAuth},
    view: "overview",
    subtab: "events",
    trendMetric: "active_users",
    trendIndex: -1,
    trendHover: false,
    distDim: "version",
    selectedFeature: null,
    featuresData: null,
    overviewData: null,
    ipsData: null,
    ipsOffset: 0,
    ipsLimit: 100,
    ipSearch: "",
    ipSort: "event_count",
    eventsOffset: 0,
    eventsLimit: 50,
    eventsTotal: 0,
    eventsLoaded: false,
    lastSuccessAt: null,
    lastEventsKey: "",
    reqSeq: 0,
    eventsSeq: 0,
    ipsSeq: 0,
    abort: null,
    eventsAbort: null,
    ipsAbort: null,
  };

  const METRIC_META = {
    active_users: { label: "活跃安装", unit: "台设备" },
    new_installs: { label: "新增安装", unit: "台设备" },
    events: { label: "事件量", unit: "条事件" },
    sessions: { label: "会话数", unit: "次会话" },
  };

  const CHANNEL_LABELS = {
    prod: "正式（非 Debug）",
    all: "全部渠道",
    appstore: "App Store",
    testflight: "TestFlight",
    unknown: "未知渠道",
    debug: "Debug",
    none: "无",
  };

  const LABELS = {
    success: "成功", failed: "失败", queued: "排队中",
    stored: "已入库", hit: "命中", miss: "未找到", error: "报错",
    empty: "无结果", up_to_date: "已是最新", has_update: "发现新版",
    manual_check: "手动检查", shown: "展示提示", clicked_update: "点击更新",
    postponed: "稍后提醒", skipped: "跳过",
    center_opened: "打开反馈中心", compose_opened: "打开写反馈",
    submitted: "提交成功", submit_failed: "提交失败", comment_submitted: "追加评论",
    install: "安装插件", update: "更新插件", uninstall: "卸载插件", state_change: "切换状态",
    icloud_config: "iCloud 配置", icloud_accounts: "iCloud 账号",
    icloud_plugins: "iCloud 插件", watch_accounts: "手表账号",
    watch_playlists: "手表歌单", folder_sync: "文件夹同步",
    watch_connectivity: "WatchConnectivity", watch_direct_download: "手表直接下载", qishui_cow: "汽水 COW",
    stream_official: "官方直连", stream_unblock: "解锁流", stream_plugin_proxy: "插件代理",
    cache: "缓存", offline: "离线", local: "本地", remote_iphone: "手机转发",
    network: "网络异常", timeout: "超时", copyright_or_vip: "版权或会员限制",
    login_required: "需要登录", no_match: "未匹配到音源", no_stream: "无音频流",
    decode_or_codec: "解码或编码失败", audio_session: "音频会话异常",
    local_missing: "本地文件缺失", cellular_disabled: "蜂窝网络未开启",
    remote_unreachable: "远端不可达", other: "其他",
    insufficient_space: "手表空间不足", unreadable: "文件不可读", send_failed: "发送失败",
    ios: "iOS", watchos: "watchOS", appstore: "App Store", testflight: "TestFlight",
    official: "官方", custom: "自定义", none: "无",
    all: "全部", songs: "单曲", artists: "歌手", albums: "专辑", playlists: "歌单",
    songs_tab: "单曲", single_platform: "指定平台", bluetooth_external: "蓝牙耳机/音箱",
    speaker_longform: "扬声器（长音频）", speaker_compat: "扬声器（兼容）",
    amll: "AML 歌词库", netease: "网易云", qq: "QQ 音乐", kugou: "酷狗",
    qishui: "汽水音乐", bodian: "波点音乐", plugin: "插件", lrclib: "LRCLIB",
    embedded: "内嵌歌词", offline_cache: "本地缓存", bilibili: "哔哩哔哩", netease_cloud: "网易云",
    standard: "标准音质", high: "高品质", lossless: "无损", hires: "Hi-Res",
    push: "推送", pull: "拉取", bidirectional: "双向",
  };

  function $(id) { return document.getElementById(id); }

  function fmtNum(n) {
    const v = Number(n || 0);
    return Number.isFinite(v) ? v.toLocaleString("zh-CN") : "0";
  }

  function fmtPct(r, digits = 1) {
    const v = Number(r || 0);
    if (!Number.isFinite(v)) return "0.0%";
    return (v * 100).toFixed(digits) + "%";
  }

  function shortDay(day) {
    const parts = String(day || "").split("-");
    return parts.length === 3 ? parts[1] + "/" + parts[2] : String(day || "-");
  }

  function shortIso(iso) {
    return iso ? String(iso).slice(0, 19).replace("T", " ") + " UTC" : "-";
  }

  function fmtLocalTime(iso) {
    if (!iso) return "-";
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return String(iso);
    return new Intl.DateTimeFormat("zh-CN", {
      month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit", hour12: false,
    }).format(d);
  }

  function relativeTime(iso) {
    if (!iso) return "";
    const ts = Date.parse(iso);
    if (!Number.isFinite(ts)) return "";
    const diff = Math.max(0, Date.now() - ts);
    if (diff < 60e3) return "刚刚";
    if (diff < 3600e3) return Math.floor(diff / 60e3) + " 分钟前";
    if (diff < 86400e3) return Math.floor(diff / 3600e3) + " 小时前";
    return Math.floor(diff / 86400e3) + " 天前";
  }

  function labelOf(key, rawFallback) {
    const k = key === null || key === undefined || key === "" ? "" : String(key);
    if (!k) return "未填写";
    if (LABELS[k]) return LABELS[k];
    if (CHANNEL_LABELS[k]) return CHANNEL_LABELS[k];
    if (Object.prototype.hasOwnProperty.call(LABELS, rawFallback) && rawFallback) return LABELS[rawFallback];
    return k;
  }

  function badgeLabel(ev) {
    return labelOf(ev.event_name);
  }

  const EVENT_LABELS = {
    app_launch: "启动应用", session_end: "结束会话", playback_start: "开始播放",
    playback_complete: "播放完成", playback_error: "播放报错",
    watch_transfer_result: "手表传输", sync_result: "同步结果",
    plugin_action: "插件操作", search_executed: "搜索", lyrics_loaded: "歌词加载",
    update_prompt: "更新提示", feedback_funnel: "反馈漏斗",
  };

  function eventLabel(name) {
    return EVENT_LABELS[name] || name || "未知事件";
  }

  function countFor(rows, key) {
    if (!Array.isArray(rows)) return 0;
    const hit = rows.find((r) => String(r.key || "") === key);
    return hit ? Number(hit.count || 0) : 0;
  }

  function clearNode(node) {
    while (node.firstChild) node.removeChild(node.firstChild);
  }

  function el(tag, attrs, text) {
    const node = document.createElement(tag);
    if (attrs) {
      for (const [k, v] of Object.entries(attrs)) {
        if (v === null || v === undefined || v === false) continue;
        if (k === "className") node.className = v;
        else if (k === "text") node.textContent = String(v);
        else node.setAttribute(k, String(v));
      }
    }
    if (text !== undefined && text !== null) node.textContent = String(text);
    return node;
  }

  function svgEl(tag, attrs) {
    const node = document.createElementNS("http://www.w3.org/2000/svg", tag);
    if (attrs) {
      for (const [k, v] of Object.entries(attrs)) {
        if (v !== null && v !== undefined) node.setAttribute(k, String(v));
      }
    }
    return node;
  }

  function tag(text, cls = "") {
    return el("span", { className: ("status-tag " + cls).trim() }, text);
  }

  function meter(rate, cls = "good") {
    const track = el("div", { className: "meter" });
    const fill = el("div", { className: "meter-fill " + cls });
    const pct = rate === null || rate === undefined ? 0 : Math.max(0, Math.min(1, Number(rate)));
    fill.style.width = (pct * 100).toFixed(2) + "%";
    track.appendChild(fill);
    return track;
  }

  function statusFor(failures, sample) {
    if (!sample || sample <= 0) return { level: "insufficient", label: "暂无样本", rank: 0 };
    if (!failures) return { level: "ok", label: "无报错", rank: 0 };
    const ratio = failures / sample;
    if (sample >= 10 && ratio >= 0.15) return { level: "bad", label: "异常", rank: 3 };
    if ((sample >= 20 && ratio >= 0.05) || failures >= 4) return { level: "warn", label: "需关注", rank: 2 };
    return { level: "warn", label: "少量异常", rank: 1 };
  }

  function rateMeter(rate) {
    const v = Number(rate);
    if (!Number.isFinite(v)) return "insufficient";
    return v >= 0.95 ? "good" : v >= 0.85 ? "warn" : "bad";
  }

  function failStatus(failures, sample) {
    if (!sample || sample <= 0) return { level: "insufficient", label: "暂无样本", rank: 0 };
    const s = statusFor(failures, sample);
    return s.level === "ok" ? { level: "ok", label: "无失败", rank: 0 } : s;
  }

  function showAuth(authenticated) {
    state.authenticated = authenticated;
    $("login-view").classList.toggle("hidden", authenticated);
    $("app-view").classList.toggle("hidden", !authenticated);
  }

  function setError(id, msg) {
    const node = $(id);
    if (!node) return;
    if (!msg) {
      node.textContent = "";
      node.classList.add("hidden");
    } else {
      node.textContent = msg;
      node.classList.remove("hidden");
    }
  }

  function setLoading(on) {
    $("app-view").classList.toggle("is-loading", on);
    $("app-view").setAttribute("aria-busy", on ? "true" : "false");
    $("refresh-btn").disabled = on;
    $("refresh-btn").textContent = on ? "加载中…" : "刷新数据";
  }

  async function apiFetch(path, options) {
    const res = await fetch(path, { credentials: "same-origin", ...options });
    if (res.status === 401) {
      showAuth(false);
      throw new Error("会话已过期，请重新登录");
    }
    const data = await res.json().catch(() => ({}));
    if (!res.ok) {
      throw new Error(data.error || ("请求失败 (" + res.status + ")"));
    }
    return data;
  }

  function baseParams() {
    const params = new URLSearchParams();
    params.set("days", $("filter-days").value);
    params.set("platform", $("filter-platform").value);
    params.set("channel", $("filter-channel").value);
    return params;
  }

  function updateFilterNote() {
    const channel = $("filter-channel").value;
    const days = $("filter-days").value;
    const platform = $("filter-platform").value;
    const note = $("filter-note");
    if (channel === "prod") {
      note.textContent = "正式 = 排除 Debug，包含 App Store / TestFlight / 未知渠道";
    } else if (channel === "all") {
      note.textContent = "全部渠道 = 包含 Debug，可能混入开发测试数据";
    } else {
      note.textContent = "当前仅统计 " + (CHANNEL_LABELS[channel] || channel);
    }
    note.title = "时间范围 " + days + " 天 · 平台 " + (platform === "all" ? "全部" : platform);
  }

  function setView(view) {
    state.view = view;
    for (const tab of document.querySelectorAll(".nav-tab")) {
      const active = tab.getAttribute("data-view") === view;
      tab.setAttribute("aria-selected", active ? "true" : "false");
      if (active) tab.classList.add("active"); else tab.classList.remove("active");
    }
    for (const panel of document.querySelectorAll(".view-panel")) {
      panel.classList.toggle("active", panel.getAttribute("data-panel") === view);
    }
    if (view === "inspect") {
      if (!state.eventsLoaded) loadEvents().catch(showLoadError);
      else if (state.subtab === "events") renderEventsFromState();
      if (state.subtab === "ips" && state.ipsData) renderIps();
    }
    if (view === "overview") renderAllFromState();
    if (view === "stability") renderFeaturesFromState();
    if (view === "users") renderDistributionsFromState();
  }

  function setSubtab(subtab) {
    state.subtab = subtab;
    for (const b of document.querySelectorAll(".subtab")) {
      const on = b.getAttribute("data-subtab") === subtab;
      b.classList.toggle("active", on);
      b.setAttribute("aria-selected", on ? "true" : "false");
    }
    $("subview-events").classList.toggle("hidden", subtab !== "events");
    $("subview-ips").classList.toggle("hidden", subtab !== "ips");
    if (subtab === "ips" && !state.ipsData) loadIps().catch(showLoadError);
  }

  function showLoadError(err) {
    setError("global-error", (err && err.message) || String(err));
  }

  function renderAllFromState() {
    if (!state.overviewData || !state.featuresData) return;
    renderHealth(state.overviewData, state.featuresData);
    renderScale(state.overviewData);
    renderTrend();
    renderRetention(state.overviewData.retention || {});
    renderSnapshot(state.overviewData);
    renderOverviewIssues(state.featuresData);
  }

  function renderFeaturesFromState() {
    if (!state.featuresData) return;
    renderFeatureRail(state.featuresData);
    renderFeatureDetail(state.featuresData);
  }

  function renderDistributionsFromState() {
    if (!state.overviewData) return;
    renderDistributions(state.overviewData);
  }

  const MIN_SAMPLE = 10;
  const FEATURE_META = [
    { key: "playback", title: "播放稳定性", desc: "起播、完成与报错" },
    { key: "watch_transfer", title: "手表传输", desc: "入库结果与失败原因" },
    { key: "sync", title: "iCloud 同步", desc: "配置、账号与歌单" },
    { key: "lyrics", title: "歌词加载", desc: "来源命中与耗时" },
    { key: "search", title: "搜索", desc: "结果状态与耗时" },
    { key: "plugins", title: "插件操作", desc: "安装、更新与卸载" },
    { key: "update_prompt", title: "更新提示", desc: "检查、提示与点击" },
    { key: "feedback_funnel", title: "反馈漏斗", desc: "打开、提交与评论" },
  ];

  function healthFor(key, f) {
    const empty = (label) => ({ key, label, value: "—", rateText: "—", rate: null, sample: 0, failures: 0, status: { level: "insufficient", label: "暂无样本", rank: 0 }, foot: "所选范围暂无上报", meterCls: "insufficient" });
    if (key === "playback") {
      const pb = f.playback || {};
      const starts = Number(pb.starts || 0);
      const errors = Number(pb.errors || 0);
      const completes = Number(pb.completes || 0);
      if (!starts) return empty("起播成功率");
      const rate = Math.max(0, 1 - Number(pb.error_rate || 0));
      return {
        key, label: "起播成功率", value: fmtPct(rate), rate, sample: starts, failures: errors,
        status: statusFor(errors, starts),
        foot: "起播 " + fmtNum(starts) + " · 完成 " + fmtNum(completes) + " · 报错 " + fmtNum(errors),
        meterCls: rateMeter(rate),
      };
    }
    if (key === "watch_transfer") {
      const wt = f.watch_transfer || {};
      const total = Number(wt.total || 0);
      const failed = Number(wt.failed || 0);
      if (!total) return empty("手表传输成功率");
      const rate = Number(wt.success_rate || 0);
      return {
        key, label: "手表传输成功率", value: fmtPct(rate), rate, sample: total, failures: failed,
        status: failStatus(failed, total),
        foot: "成功入库 " + fmtNum(wt.stored) + " · 失败 " + fmtNum(failed) + " · 总计 " + fmtNum(total),
        meterCls: rateMeter(rate),
      };
    }
    if (key === "sync") {
      const sy = f.sync || {};
      const total = Number(sy.total || 0);
      const outcomes = sy.by_outcome || [];
      const success = countFor(outcomes, "success");
      const failed = countFor(outcomes, "failed");
      const queued = countFor(outcomes, "queued");
      if (!total) return empty("同步成功率");
      const effective = success + failed;
      if (!effective) {
        return { key, label: "同步成功率", value: "—", rate: null, sample: total, failures: 0, status: { level: "insufficient", label: "排队中", rank: 0 }, foot: "共 " + fmtNum(total) + " 次，全部排队中", meterCls: "insufficient" };
      }
      const rate = success / effective;
      return {
        key, label: "同步成功率", value: fmtPct(rate), rate, sample: effective, failures: failed,
        status: failStatus(failed, effective),
        foot: "成功 " + fmtNum(success) + " · 失败 " + fmtNum(failed) + (queued ? " · 排队 " + fmtNum(queued) : ""),
        meterCls: rateMeter(rate),
      };
    }
    if (key === "lyrics") {
      const ly = f.lyrics || {};
      const total = Number(ly.total || 0);
      const outcomes = ly.by_outcome || [];
      const hit = countFor(outcomes, "hit");
      const errors = countFor(outcomes, "error");
      if (!total) return empty("歌词命中率");
      const rate = hit / total;
      return {
        key, label: "歌词命中率", value: fmtPct(rate), rate, sample: total, failures: errors,
        status: statusFor(total - hit, total),
        foot: "命中 " + fmtNum(hit) + " · 报错 " + fmtNum(errors) + " · 总计 " + fmtNum(total),
        meterCls: rateMeter(rate),
      };
    }
    if (key === "search") {
      const sr = f.search || {};
      const total = Number(sr.total || 0);
      const outcomes = sr.by_result_status || [];
      const hit = countFor(outcomes, "hit");
      const errors = countFor(outcomes, "error");
      if (!total) return empty("搜索命中率");
      const rate = hit / total;
      return {
        key, label: "搜索命中率", value: fmtPct(rate), rate, sample: total, failures: errors,
        status: statusFor(total - hit, total),
        foot: "命中 " + fmtNum(hit) + " · 报错 " + fmtNum(errors) + " · 总计 " + fmtNum(total),
        meterCls: rateMeter(rate),
      };
    }
    if (key === "plugins") {
      const pl = f.plugins || {};
      const total = Number(pl.total || 0);
      const outcomes = pl.by_outcome || [];
      const success = countFor(outcomes, "success");
      const failed = countFor(outcomes, "failed");
      if (!total) return empty("插件成功率");
      const effective = success + failed;
      const rate = effective > 0 ? success / effective : 0;
      return {
        key, label: "插件成功率", value: effective > 0 ? fmtPct(rate) : "—", rate: effective > 0 ? rate : null, sample: total, failures: failed,
        status: effective > 0 ? failStatus(failed, effective) : { level: "insufficient", label: "暂无结果", rank: 0 },
        foot: "成功 " + fmtNum(success) + " · 失败 " + fmtNum(failed) + " · 总计 " + fmtNum(total),
        meterCls: effective > 0 ? rateMeter(rate) : "insufficient",
      };
    }
    if (key === "update_prompt") {
      const up = f.update_prompt || {};
      const total = Number(up.total || 0);
      const actions = up.by_action || [];
      const clicked = countFor(actions, "clicked_update");
      const outdated = countFor(up.by_outcome || [], "has_update");
      const status = total > 0 ? { level: "ok", label: "有数据", rank: 0 } : { level: "insufficient", label: "暂无样本", rank: 0 };
      return {
        key, label: "更新提示触达", value: fmtNum(total), rate: null, sample: total, failures: 0, status,
        foot: total ? "点击更新 " + fmtNum(clicked) + " · 发现新版 " + fmtNum(outdated) : "所选范围暂无上报",
        meterCls: "insufficient",
      };
    }
    const fb = f.feedback_funnel || {};
    const total = Number(fb.total || 0);
    const failed = countFor(fb.by_action || [], "submit_failed");
    const submitted = countFor(fb.by_action || [], "submitted");
    const status = !total ? { level: "insufficient", label: "暂无样本", rank: 0 }
      : (failed > 0 ? failStatus(failed, total) : { level: "ok", label: "有数据", rank: 0 });
    return {
      key, label: "反馈提交", value: fmtNum(total), rate: null, sample: total, failures: failed, status,
      foot: total ? "已提交 " + fmtNum(submitted) + " · 提交失败 " + fmtNum(failed) : "所选范围暂无上报",
      meterCls: failed > 0 ? status.level : "insufficient",
    };
  }

  function healthItems(features) {
    return FEATURE_META.map((meta) => {
      const h = healthFor(meta.key, features);
      return { ...meta, ...h };
    });
  }

  function renderHealth(overview, features) {
    const k = overview.kpis || {};
    const banner = $("health-banner");
    const grid = $("health-grid");
    clearNode(grid);
    const all = healthItems(features);
    const coreKeys = ["playback", "watch_transfer", "sync", "lyrics"];
    const core = all.filter((h) => coreKeys.includes(h.key));
    const failedFeatures = all.filter((h) => h.failures > 0).sort((a, b) => b.failures - a.failures);
    const severe = core.filter((h) => h.status.level === "bad");
    const totalEvents = Number(k.total_events || 0);
    const totalInstalls = Number(k.total_installs || 0);

    clearNode(banner);
    banner.className = "health-banner";
    const copy = el("div", { className: "health-copy" });
    let tone = "neutral";
    let title = "";
    let desc = "";
    if (totalEvents === 0 && totalInstalls === 0) {
      title = "当前筛选条件下还没有遥测数据";
      desc = "如果是刚发布或只安装了 TestFlight / 未知渠道，请把渠道切换到「全部渠道」或「TestFlight」再查看。";
    } else if (severe.length > 0) {
      tone = "bad";
      title = "发现 " + severe.length + " 项核心指标异常";
      desc = severe.map((h) => h.title + " " + h.label + " " + h.value).join("；") + "。建议先到稳定性查看错误分类。";
    } else if (failedFeatures.length > 0) {
      tone = "warn";
      title = "没有大面积异常，但有 " + failedFeatures.length + " 项记录到失败或报错";
      const parts = failedFeatures.slice(0, 4).map((h) => h.title + " " + fmtNum(h.failures) + " 次" + (h.sample < MIN_SAMPLE ? "（样本较少）" : ""));
      desc = parts.join("；") + (failedFeatures.length > 4 ? " 等" : "") + "。";
    } else if (core.some((h) => h.sample > 0 && h.sample < MIN_SAMPLE)) {
      tone = "neutral";
      title = "链路暂时没有报错，当前样本量较少";
      desc = "区间共 " + fmtNum(totalEvents) + " 条事件；样本达到 " + MIN_SAMPLE + " 次后才便于判断成功率波动。";
    } else if (core.every((h) => h.sample === 0)) {
      tone = "neutral";
      title = "已有安装上报，但暂无核心链路事件";
      desc = "当前区间收到 " + fmtNum(totalEvents) + " 条事件、覆盖 " + fmtNum(k.mau) + " 台月活安装。可切换到「全部渠道」确认是否只看漏了 TestFlight。";
    } else {
      tone = "good";
      title = "所选范围内未发现失败或异常";
      desc = "核心链路成功率达到关注阈值以上；仍建议结合时间范围确认样本量是否足够。";
    }
    banner.classList.add(tone);
    copy.appendChild(el("h2", null, title));
    copy.appendChild(el("p", null, desc));
    banner.appendChild(copy);
    if (failedFeatures.length > 0 || severe.length > 0) {
      const jump = el("button", { type: "button", className: "btn secondary small" }, "查看异常项 →");
      jump.addEventListener("click", () => {
        const first = failedFeatures[0] || severe[0];
        if (first) selectFeature(first.key);
        setView("stability");
      });
      banner.appendChild(jump);
    }

    for (const h of core) {
      const card = el("button", { type: "button", className: "health-card", "data-feature": h.key });
      card.addEventListener("click", () => {
        selectFeature(h.key);
        setView("stability");
      });
      const head = el("div", { className: "health-card-head" });
      head.appendChild(el("span", null, h.title));
      head.appendChild(tag(h.status.label, h.status.level));
      card.appendChild(head);
      const value = el("div", { className: "health-value" });
      value.appendChild(el("span", { className: "big" }, h.value));
      value.appendChild(el("span", { className: "unit" }, h.label));
      card.appendChild(value);
      card.appendChild(meter(h.rate, h.meterCls));
      card.appendChild(el("div", { className: "health-foot" }, h.foot));
      grid.appendChild(card);
    }
  }

  function renderScale(overview) {
    const k = overview.kpis || {};
    const filters = overview.filters || {};
    const wrap = $("scale-strip");
    clearNode(wrap);
    const items = [
      { label: "今日活跃", value: fmtNum(k.dau), sub: "今日有上报的安装" },
      { label: "近 7 日活跃", value: fmtNum(k.wau), sub: "去重安装数" },
      { label: "近 30 日活跃", value: fmtNum(k.mau), sub: "去重安装数" },
      { label: "累计安装", value: fmtNum(k.total_installs), sub: "区间新增 " + fmtNum(k.new_installs_in_range) },
      { label: "区间事件量", value: fmtNum(k.total_events), sub: (filters.start_day || "") + " ~ " + (filters.end_day || "") },
    ];
    for (const item of items) {
      const node = el("div", { className: "scale-item" });
      node.appendChild(el("div", { className: "scale-label" }, item.label));
      node.appendChild(el("div", { className: "scale-value" }, item.value));
      node.appendChild(el("div", { className: "scale-sub" }, item.sub));
      wrap.appendChild(node);
    }
  }

  function buildIssues(features) {
    const issues = [];
    const f = features || {};
    const pb = f.playback || {};
    if (Number(pb.errors || 0) > 0) {
      const top = (pb.top_error_categories || [])[0];
      issues.push({
        feature: "playback", title: "播放报错 " + fmtNum(pb.errors) + " 次",
        detail: "起播 " + fmtNum(pb.starts) + " 次，错误率 " + fmtPct(pb.error_rate) + (top ? " · 主因：" + labelOf(top.key) + "（" + fmtNum(top.count) + "）" : ""),
      });
    }
    const wt = f.watch_transfer || {};
    if (Number(wt.failed || 0) > 0) {
      const top = (wt.by_failure_reason || [])[0];
      issues.push({
        feature: "watch_transfer", title: "手表传输失败 " + fmtNum(wt.failed) + " 次",
        detail: "成功入库 " + fmtNum(wt.stored) + " / 总计 " + fmtNum(wt.total) + (top ? " · 主因：" + labelOf(top.key) + "（" + fmtNum(top.count) + "）" : ""),
      });
    }
    const sy = f.sync || {};
    const syncFailed = countFor(sy.by_outcome, "failed");
    if (syncFailed > 0) {
      const top = (sy.by_error_category || [])[0];
      issues.push({
        feature: "sync", title: "同步失败 " + fmtNum(syncFailed) + " 次",
        detail: "同步总计 " + fmtNum(sy.total) + " 次" + (top ? " · 主因：" + labelOf(top.key) + "（" + fmtNum(top.count) + "）" : ""),
      });
    }
    const ly = f.lyrics || {};
    const lyricError = countFor(ly.by_outcome, "error");
    const lyricMiss = countFor(ly.by_outcome, "miss");
    if (lyricError > 0 || lyricMiss > 0) {
      issues.push({
        feature: "lyrics", title: "歌词 " + (lyricError > 0 ? "报错 " + fmtNum(lyricError) + " 次" : "") + (lyricError > 0 && lyricMiss > 0 ? "、" : "") + (lyricMiss > 0 ? "未找到 " + fmtNum(lyricMiss) + " 次" : ""),
        detail: "歌词加载 " + fmtNum(ly.total) + " 次，命中 " + fmtNum(countFor(ly.by_outcome, "hit")) + " 次",
      });
    }
    const sr = f.search || {};
    const searchError = countFor(sr.by_result_status, "error");
    if (searchError > 0) {
      issues.push({ feature: "search", title: "搜索报错 " + fmtNum(searchError) + " 次", detail: "搜索总计 " + fmtNum(sr.total) + " 次" });
    }
    const pl = f.plugins || {};
    const pluginFailed = countFor(pl.by_outcome, "failed");
    if (pluginFailed > 0) {
      const top = (pl.top_plugins || []).filter((p) => Number(p.failed_count || 0) > 0)[0];
      issues.push({
        feature: "plugins", title: "插件操作失败 " + fmtNum(pluginFailed) + " 次",
        detail: "插件操作 " + fmtNum(pl.total) + " 次" + (top ? " · " + top.plugin_id + "（" + fmtNum(top.failed_count) + "）" : ""),
      });
    }
    const fb = f.feedback_funnel || {};
    const submitFailed = countFor(fb.by_action, "submit_failed");
    if (submitFailed > 0) {
      issues.push({ feature: "feedback_funnel", title: "反馈提交失败 " + fmtNum(submitFailed) + " 次", detail: "反馈事件 " + fmtNum(fb.total) + " 条" });
    }
    return issues;
  }

  function renderOverviewIssues(features) {
    const wrap = $("overview-issues");
    clearNode(wrap);
    const issues = buildIssues(features);
    if (issues.length === 0) {
      const empty = el("div", { className: "empty-state" });
      empty.appendChild(el("strong", null, "所选范围内没有失败或报错"));
      empty.appendChild(el("span", null, "可以切换到「稳定性」查看各功能的上报量，或调整时间范围与渠道后再确认。"));
      wrap.appendChild(empty);
      return;
    }
    for (const issue of issues) {
      const row = el("button", { type: "button", className: "issue-row" });
      row.addEventListener("click", () => {
        selectFeature(issue.feature);
        setView("stability");
      });
      const main = el("div", { className: "issue-row-main" });
      main.appendChild(el("div", null, issue.title));
      main.appendChild(el("div", { className: "issue-row-detail" }, issue.detail));
      row.appendChild(main);
      row.appendChild(el("span", { className: "muted" }, "查看 →"));
      wrap.appendChild(row);
    }
  }

  function renderTrend() {
    const overview = state.overviewData || {};
    const series = Array.isArray(overview.daily_trend) ? overview.daily_trend : [];
    const metric = state.trendMetric;
    const meta = METRIC_META[metric] || METRIC_META.active_users;
    const filters = overview.filters || {};
    $("trend-range-label").textContent = (filters.start_day || "-") + " 至 " + (filters.end_day || "-") + " · 当前查看「" + meta.label + "」";
    for (const btn of $("trend-metric-switch").querySelectorAll("button")) {
      btn.classList.toggle("active", btn.getAttribute("data-metric") === metric);
    }

    const host = $("trend-chart");
    for (const child of Array.from(host.children)) {
      if (child.id !== "trend-tip") host.removeChild(child);
    }
    const tip = $("trend-tip");
    tip.classList.add("hidden");
    const kpiBar = $("trend-kpis");
    const tableBox = $("trend-table");
    clearNode(kpiBar);
    clearNode(tableBox);

    if (series.length === 0) {
      host.appendChild(el("div", { className: "empty-state" }, "当前筛选暂无趋势数据"));
      return;
    }

    const values = series.map((d) => Number(d[metric] || 0));
    const sum = values.reduce((a, b) => a + b, 0);
    const maxVal = Math.max(0, ...values);
    const peakIdx = values.indexOf(maxVal);
    const nonZeroDays = values.filter((v) => v > 0).length;
    const avg = sum / series.length;
    const kpis = [
      ["合计", fmtNum(Math.round(sum))],
      ["日均", avg >= 100 ? fmtNum(Math.round(avg)) : avg.toFixed(1)],
      ["峰值", fmtNum(maxVal) + (maxVal > 0 ? "（" + shortDay(series[peakIdx].day) + "）" : "")],
      ["有数据天数", nonZeroDays + " / " + series.length + " 天"],
    ];
    for (const [lbl, val] of kpis) {
      const span = el("span", null, lbl);
      span.appendChild(el("strong", null, val));
      kpiBar.appendChild(span);
    }
    $("trend-readout").textContent = "悬停或用键盘 ← → 查看单日数值";

    const W = Math.max(300, Math.round(host.clientWidth || 620));
    const H = 228;
    const padL = 46;
    const padR = 16;
    const padT = 16;
    const padB = 32;
    const plotW = Math.max(40, W - padL - padR);
    const plotH = H - padT - padB;
    const niceMax = niceCeil(maxVal || 1);
    const n = series.length;
    const xAt = (idx) => n > 1 ? padL + (plotW * idx) / (n - 1) : padL + plotW / 2;
    const yAt = (v) => padT + plotH - (Number(v || 0) / niceMax) * plotH;

    const svg = svgEl("svg", {
      viewBox: "0 0 " + W + " " + H,
      width: W,
      height: H,
      "aria-hidden": "true",
    });

    for (let i = 0; i <= 4; i += 1) {
      const y = padT + (plotH * i) / 4;
      const v = niceMax * (1 - i / 4);
      svg.appendChild(svgEl("line", {
        x1: padL, y1: y, x2: W - padR, y2: y,
        stroke: "var(--border)", "stroke-width": 1,
        "stroke-dasharray": i === 4 ? "" : "3 3",
      }));
      const t = svgEl("text", { x: padL - 8, y: y + 4, "text-anchor": "end", fill: "var(--muted)", "font-size": 11 });
      t.textContent = formatAxisNum(v);
      svg.appendChild(t);
    }

    const labelCount = W < 460 ? 3 : (W < 720 ? 4 : 6);
    const labelIdxs = new Set();
    for (let i = 0; i < labelCount; i += 1) {
      labelIdxs.add(n > 1 ? Math.round(((n - 1) * i) / (labelCount - 1)) : 0);
    }
    for (const idx of labelIdxs) {
      const x = xAt(idx);
      const anchor = idx === 0 ? "start" : (idx === n - 1 ? "end" : "middle");
      const t = svgEl("text", { x, y: H - 8, "text-anchor": anchor, fill: "var(--muted)", "font-size": 11 });
      t.textContent = shortDay(series[idx].day);
      svg.appendChild(t);
    }

    const linePath = series.map((d, i) => {
      const x = xAt(i);
      const y = yAt(d[metric]);
      return (i === 0 ? "M" : "L") + x.toFixed(1) + "," + y.toFixed(1);
    }).join(" ");

    if (n > 1) {
      const areaPath = linePath + " L" + xAt(n - 1).toFixed(1) + "," + (padT + plotH) + " L" + xAt(0).toFixed(1) + "," + (padT + plotH) + " Z";
      svg.appendChild(svgEl("path", { d: areaPath, fill: "var(--accent-bright)", opacity: "0.12" }));
      svg.appendChild(svgEl("path", {
        d: linePath, fill: "none", stroke: "var(--accent-bright)", "stroke-width": 2.4,
        "stroke-linejoin": "round", "stroke-linecap": "round",
      }));
    }

    series.forEach((d, i) => {
      const v = Number(d[metric] || 0);
      if (n === 1 || v > 0 || n <= 14) {
        svg.appendChild(svgEl("circle", {
          cx: xAt(i), cy: yAt(v), r: v > 0 ? 3.5 : 2.2,
          fill: v > 0 ? "var(--accent-bright)" : "var(--border-strong)",
          stroke: "var(--surface)", "stroke-width": 1.5,
        }));
      }
    });

    const crossLine = svgEl("line", { x1: 0, y1: padT, x2: 0, y2: padT + plotH, stroke: "var(--accent)", "stroke-width": 1, "stroke-dasharray": "3 3", visibility: "hidden" });
    const crossDot = svgEl("circle", { cx: 0, cy: 0, r: 5, fill: "var(--accent)", stroke: "var(--surface)", "stroke-width": 2, visibility: "hidden" });
    svg.appendChild(crossLine);
    svg.appendChild(crossDot);

    function showAt(idx, focusTip) {
      if (idx < 0 || idx >= n) return;
      const x = xAt(idx);
      const y = yAt(series[idx][metric]);
      crossLine.setAttribute("x1", x);
      crossLine.setAttribute("x2", x);
      crossLine.setAttribute("visibility", "visible");
      crossDot.setAttribute("cx", x);
      crossDot.setAttribute("cy", y);
      crossDot.setAttribute("visibility", "visible");
      clearNode(tip);
      tip.appendChild(el("div", { className: "tip-day" }, series[idx].day));
      tip.appendChild(el("div", { className: "tip-val" }, meta.label + " " + fmtNum(values[idx])));
      tip.classList.remove("hidden");
      const leftPx = Math.min(W - 150, Math.max(0, x - 55));
      tip.style.left = leftPx + "px";
      $("trend-readout").textContent = "";
      $("trend-readout").appendChild(el("strong", null, series[idx].day + " · " + meta.label + "：" + fmtNum(values[idx])));
      if (focusTip) host.focus({ preventScroll: true });
    }

    function hideCross() {
      crossLine.setAttribute("visibility", "hidden");
      crossDot.setAttribute("visibility", "hidden");
      tip.classList.add("hidden");
    }

    const hitRect = svgEl("rect", { x: padL - 8, y: padT - 8, width: plotW + 16, height: plotH + 20, fill: "transparent", style: "cursor:crosshair" });
    hitRect.addEventListener("pointermove", (ev) => {
      const rect = svg.getBoundingClientRect();
      if (!rect.width) return;
      const localX = ((ev.clientX - rect.left) / rect.width) * W;
      const ratio = plotW > 0 ? Math.max(0, Math.min(1, (localX - padL) / plotW)) : 0;
      const idx = n > 1 ? Math.round(ratio * (n - 1)) : 0;
      showAt(idx, false);
    });
    hitRect.addEventListener("pointerleave", () => {
      if (document.activeElement !== host) hideCross();
    });
    svg.appendChild(hitRect);
    host.appendChild(svg);

    if (state.trendHover && state.trendIndex >= 0 && state.trendIndex < n && document.activeElement === host) {
      showAt(state.trendIndex, false);
    }

    const tbl = el("table");
    const thead = el("thead");
    const hr = el("tr");
    ["日期", "活跃安装", "新增安装", "事件量", "会话数"].forEach((h) => hr.appendChild(el("th", { scope: "col" }, h)));
    thead.appendChild(hr);
    tbl.appendChild(thead);
    const tb = el("tbody");
    for (const row of series.slice().reverse()) {
      const tr = el("tr");
      tr.appendChild(el("td", { className: "mono" }, row.day));
      tr.appendChild(el("td", { className: "num" }, fmtNum(row.active_users)));
      tr.appendChild(el("td", { className: "num" }, fmtNum(row.new_installs)));
      tr.appendChild(el("td", { className: "num" }, fmtNum(row.events)));
      tr.appendChild(el("td", { className: "num" }, fmtNum(row.sessions)));
      tb.appendChild(tr);
    }
    tbl.appendChild(tb);
    tableBox.appendChild(tbl);
  }

  function niceCeil(v) {
    if (v <= 4) return 4;
    const rough = v / 4;
    const exp = Math.pow(10, Math.floor(Math.log10(rough)));
    const norm = rough / exp;
    const mult = [1, 1.25, 1.5, 2, 2.5, 4, 5, 10].find((m) => norm <= m) || 10;
    return mult * exp * 4;
  }

  function formatAxisNum(v) {
    const rounded = Math.round(v);
    if (rounded >= 10000) return (rounded / 1000).toFixed(rounded % 1000 === 0 ? 0 : 1) + "k";
    return fmtNum(rounded);
  }

  function renderRetention(ret) {
    const wrap = $("retention-list");
    clearNode(wrap);
    const defs = [
      ["D1 次日留存", "d1", "安装次日活跃"],
      ["D7 留存", "d7", "首次安装 7 天后活跃"],
      ["D30 留存", "d30", "首次安装 30 天后活跃"],
    ];
    for (const [label, key, subLabel] of defs) {
      const r = ret[key] || { eligible: 0, retained: 0, rate: 0 };
      const eligible = Number(r.eligible || 0);
      const retained = Number(r.retained || 0);
      const item = el("div");
      const head = el("div", { className: "retention-head" });
      head.appendChild(el("span", { className: "retention-label" }, label));
      head.appendChild(el("span", { className: "retention-rate" }, eligible > 0 ? fmtPct(r.rate) : "—"));
      item.appendChild(head);
      if (eligible > 0) {
        item.appendChild(meter(r.rate, Number(r.rate) >= 0.2 ? "good" : "insufficient"));
      } else {
        item.appendChild(meter(0, "insufficient"));
      }
      const meta = el("div", { className: "retention-meta" });
      meta.appendChild(el("span", null, eligible > 0 ? fmtNum(retained) + " / " + fmtNum(eligible) + " 台设备回访" : "尚无可统计队列"));
      meta.appendChild(el("span", null, subLabel));
      item.appendChild(meta);
      wrap.appendChild(item);
    }
  }

  function buildBarList(rows, opts = {}) {
    const wrap = el("div", { className: "bar-list" });
    if (!Array.isArray(rows) || rows.length === 0) {
      wrap.appendChild(el("div", { className: "empty-inline" }, opts.emptyText || "暂无数据"));
      return wrap;
    }
    const limit = opts.limit || 8;
    const shown = rows.slice(0, limit);
    const maxVal = Math.max(1, ...shown.map((r) => Number(r.count || 0)));
    const shareTotal = opts.shareTotal || 0;
    for (const r of shown) {
      const count = Number(r.count || 0);
      const row = el("div", { className: "bar-row" });
      const raw = r.key === undefined || r.key === null ? "" : String(r.key);
      const keyLabel = opts.translate === false ? (raw || "未填写") : labelOf(raw);
      row.appendChild(el("span", { className: "bar-key", title: raw || keyLabel }, keyLabel));
      const track = el("div", { className: "bar-track" });
      const cls = opts.toneMap && opts.toneMap[raw] ? (" " + opts.toneMap[raw]) : "";
      const fill = el("div", { className: "bar-fill" + (cls || (opts.tone ? " " + opts.tone : "")) });
      fill.style.width = Math.max(count > 0 ? 2 : 0, (count / maxVal) * 100).toFixed(2) + "%";
      track.appendChild(fill);
      row.appendChild(track);
      const valText = shareTotal > 0
        ? fmtNum(count) + " · " + fmtPct(count / shareTotal)
        : fmtNum(count);
      row.appendChild(el("span", { className: "bar-val" }, valText));
      wrap.appendChild(row);
    }
    return wrap;
  }

  function renderSnapshot(overview) {
    const wrap = $("overview-snapshot");
    clearNode(wrap);
    const dist = overview.distributions || {};
    const totalInstalls = Number((overview.kpis || {}).total_installs || 0);
    const cols = [
      ["应用版本", dist.version, (v) => v || "未知"],
      ["设备与平台", dist.platform, (v) => labelOf(v)],
      ["国家/地区", dist.country, (v) => v || "未知"],
    ];
    for (const [title, rows, fmt] of cols) {
      const col = el("div");
      col.appendChild(el("div", { className: "mini-title" }, title));
      const list = el("div", { className: "bar-list" });
      const arr = Array.isArray(rows) ? rows.slice(0, 4) : [];
      if (arr.length === 0) list.appendChild(el("div", { className: "empty-inline" }, "暂无数据"));
      const maxVal = Math.max(1, ...arr.map((r) => Number(r.count || 0)));
      for (const r of arr) {
        const row = el("div", { className: "bar-row" });
        const keyLabel = fmt(r.key);
        row.appendChild(el("span", { className: "bar-key" }, keyLabel));
        const track = el("div", { className: "bar-track" });
        const fill = el("div", { className: "bar-fill" });
        fill.style.width = Math.max(4, (Number(r.count || 0) / maxVal) * 100) + "%";
        track.appendChild(fill);
        row.appendChild(track);
        row.appendChild(el("span", { className: "bar-val", style: "min-width:38px" }, fmtNum(r.count) + (totalInstalls > 0 ? " (" + Math.round((Number(r.count) / totalInstalls) * 100) + "%)" : "")));
        row.querySelector(".bar-val").style.minWidth = "58px";
        list.appendChild(row);
      }
      col.appendChild(list);
      wrap.appendChild(col);
    }
  }

  function renderDistributions(overview) {
    const dist = overview.distributions || {};
    const k = overview.kpis || {};
    const totalInstalls = Number(k.total_installs || 0);
    for (const btn of $("dist-dims").querySelectorAll("button")) {
      btn.classList.toggle("active", btn.getAttribute("data-dim") === state.distDim);
    }
    const labelsMap = {
      version: ["应用版本", false], platform: ["平台", true], os_version: ["系统版本", true],
      device_model: ["设备型号", true], channel: ["分发渠道", false], country: ["国家/地区", false],
      region: ["省份/州", false], as_org: ["运营商", false],
    };
    const [dimLabel, techMono] = labelsMap[state.distDim] || ["维度", false];
    const rows = Array.isArray(dist[state.distDim]) ? dist[state.distDim] : [];
    $("dist-caption").textContent = "按「" + dimLabel + "」分组，当前筛选共 " + fmtNum(totalInstalls) + " 台安装；占比以全部符合条件安装为分母，下方最多展示 20 项。";
    const list = $("dist-list");
    clearNode(list);
    if (rows.length === 0 || totalInstalls === 0) {
      const empty = el("div", { className: "empty-state" });
      empty.appendChild(el("strong", null, "暂无符合条件的安装"));
      empty.appendChild(el("span", null, "尝试切换上方平台或渠道筛选。"));
      list.appendChild(empty);
    } else {
      for (const r of rows) {
        const count = Number(r.count || 0);
        const share = totalInstalls > 0 ? count / totalInstalls : 0;
        const row = el("div", { className: "dist-row" });
        row.appendChild(el("span", { className: "dist-name" + (techMono && state.distDim !== "platform" ? " mono" : "") }, labelOf(r.key)));
        const track = el("div", { className: "bar-track", style: "height:9px" });
        const fill = el("div", { className: "bar-fill" });
        fill.style.width = (share * 100).toFixed(2) + "%";
        track.appendChild(fill);
        row.appendChild(track);
        const val = el("span", { className: "dist-count" });
        val.appendChild(document.createTextNode(fmtNum(count)));
        val.appendChild(el("span", null, fmtPct(share, 0)));
        row.appendChild(val);
        list.appendChild(row);
      }
      const shownSum = rows.reduce((s, r) => s + Number(r.count || 0), 0);
      if (shownSum < totalInstalls) {
        list.appendChild(el("div", { className: "section-desc", style: "margin-top:10px" }, "其余长尾项合计 " + fmtNum(totalInstalls - shownSum) + " 台安装，未在上表展开。"));
      }
    }

    const pBox = $("platform-breakdown");
    clearNode(pBox);
    const platforms = Array.isArray(dist.platform) ? dist.platform : [];
    if (platforms.length === 0 || totalInstalls === 0) {
      pBox.appendChild(el("div", { className: "empty-inline" }, "暂无数据"));
    } else {
      const stack = el("div", { className: "stack-bar" });
      for (const p of platforms) {
        const seg = el("div", { className: "stack-seg", title: labelOf(p.key) + " " + fmtNum(p.count) });
        seg.style.width = ((Number(p.count || 0) / totalInstalls) * 100).toFixed(2) + "%";
        stack.appendChild(seg);
      }
      pBox.appendChild(stack);
      platforms.forEach((p, idx) => {
        const row = el("div", { className: "legend-row" });
        row.appendChild(el("span", null, labelOf(p.key)));
        row.appendChild(el("strong", null, fmtNum(p.count) + "（" + fmtPct(Number(p.count || 0) / totalInstalls, 0) + "）"));
        pBox.appendChild(row);
      });
    }

    const geo = $("geo-breakdown");
    clearNode(geo);
    const regions = Array.isArray(dist.region) ? dist.region : [];
    const geoNode = buildBarList(regions, { limit: 6, translate: false, shareTotal: totalInstalls, emptyText: "暂无地区数据" });
    while (geoNode.firstChild) geo.appendChild(geoNode.firstChild);
  }

  function selectFeature(key) {
    state.selectedFeature = key;
    if (state.featuresData) {
      renderFeatureRail(state.featuresData);
      renderFeatureDetail(state.featuresData);
    }
  }

  function defaultFeatureKey(features) {
    const items = healthItems(features);
    const scored = items.map((h, idx) => ({ ...h, idx }))
      .sort((a, b) => (b.failures - a.failures) || (b.status.rank - a.status.rank) || (a.idx - b.idx));
    return scored[0].key;
  }

  function renderFeatureRail(features) {
    if (!state.selectedFeature) state.selectedFeature = defaultFeatureKey(features);
    const items = healthItems(features);
    const wrap = $("feature-list");
    clearNode(wrap);
    for (const item of items) {
      const btn = el("button", {
        type: "button",
        className: "feature-item" + (item.key === state.selectedFeature ? " active" : ""),
        "data-feature": item.key,
        "aria-pressed": item.key === state.selectedFeature ? "true" : "false",
      });
      btn.addEventListener("click", () => selectFeature(item.key));
      const left = el("div", { className: "feature-item-left" });
      left.appendChild(el("span", { className: "dot " + item.status.level }));
      const txt = el("div");
      txt.appendChild(el("div", { className: "feature-item-title" }, item.title));
      txt.appendChild(el("div", { className: "feature-item-sub" }, item.sample > 0 ? (fmtNum(item.sample) + " 次上报" + (item.failures > 0 ? " · " + fmtNum(item.failures) + " 次失败/报错" : "")) : "暂无上报"));
      left.appendChild(txt);
      btn.appendChild(left);
      btn.appendChild(tag(item.status.label, item.status.level));
      wrap.appendChild(btn);
    }

    const attention = items.filter((i) => i.status.rank > 0).length;
    const badge = $("nav-attention-badge");
    if (attention > 0) {
      badge.textContent = String(attention);
      badge.classList.remove("hidden");
    } else {
      badge.classList.add("hidden");
    }
    const summary = $("stability-summary");
    clearNode(summary);
    const withFailures = items.filter((i) => i.failures > 0);
    summary.appendChild(el("span", { className: "chip-stat" }, ""));
    summary.lastChild.appendChild(el("strong", null, String(withFailures.length)));
    summary.lastChild.appendChild(document.createTextNode(" 个功能有失败/报错"));
    const totalSamples = items.reduce((s, i) => s + i.sample, 0);
    const chip2 = el("span", { className: "chip-stat" });
    chip2.appendChild(el("strong", null, fmtNum(totalSamples)));
    chip2.appendChild(document.createTextNode(" 次功能事件上报"));
    summary.appendChild(chip2);
  }

  function statBox(label, value, sub) {
    const box = el("div", { className: "stat-box" });
    box.appendChild(el("div", { className: "lbl" }, label));
    box.appendChild(el("div", { className: "val" }, value));
    if (sub) box.appendChild(el("div", { className: "small muted" }, sub));
    return box;
  }

  function statGrid(boxes) {
    const grid = el("div", { className: "stat-grid" });
    for (const b of boxes) grid.appendChild(b);
    return grid;
  }

  function subsection(title, node, full) {
    const sec = el("div", { className: "subsection" + (full ? " detail-full" : "") });
    sec.appendChild(el("h3", null, title));
    sec.appendChild(node);
    return sec;
  }

  function tableWithWrap(headers, rows, emptyText) {
    const wrap = el("div", { className: "table-scroll" });
    const tbl = el("table");
    const thead = el("thead");
    const hr = el("tr");
    headers.forEach((h) => {
      const num = h.num === true;
      hr.appendChild(el("th", { scope: "col", className: num ? "num" : "" }, h.label || h));
    });
    thead.appendChild(hr);
    tbl.appendChild(thead);
    const tb = el("tbody");
    if (!rows || rows.length === 0) {
      const tr = el("tr");
      tr.appendChild(el("td", { colspan: String(headers.length), className: "muted small" }, emptyText || "暂无数据"));
      tb.appendChild(tr);
    } else {
      for (const row of rows) {
        const tr = el("tr");
        for (const cell of row) {
          const td = el("td", { className: cell && cell.className ? cell.className : "" });
          if (cell && cell.node) td.appendChild(cell.node);
          else td.textContent = cell && cell.text !== undefined ? cell.text : (cell === null || cell === undefined ? "-" : String(cell));
          tr.appendChild(td);
        }
        tb.appendChild(tr);
      }
    }
    tbl.appendChild(tb);
    wrap.appendChild(tbl);
    return wrap;
  }

  function outcomeTones() {
    return { success: "good", failed: "bad", error: "bad", submit_failed: "bad", queued: "warn", miss: "warn", empty: "warn", stored: "good", hit: "good" };
  }

  const FEATURE_EVENT_MAP = {
    playback: "playback_error", watch_transfer: "watch_transfer_result", sync: "sync_result",
    plugins: "plugin_action", search: "search_executed", lyrics: "lyrics_loaded",
    update_prompt: "update_prompt", feedback_funnel: "feedback_funnel",
  };

  function renderFeatureDetail(features) {
    const box = $("feature-detail");
    clearNode(box);
    const key = state.selectedFeature || defaultFeatureKey(features);
    const def = FEATURE_META.find((m) => m.key === key) || FEATURE_META[0];
    const health = healthFor(key, features);
    const f = features || {};

    const hero = el("div", { className: "detail-hero" });
    const left = el("div");
    left.appendChild(el("h2", null, def.title));
    left.appendChild(el("div", { className: "section-desc" }, def.desc));
    hero.appendChild(left);
    const right = el("div", { style: "display:flex;align-items:center;gap:8px;flex-wrap:wrap" });
    right.appendChild(tag(health.status.label, health.status.level));
    const jump = el("button", { type: "button", className: "btn secondary small" }, "查看相关事件");
    jump.addEventListener("click", () => {
      const evName = FEATURE_EVENT_MAP[key] || "";
      $("ev-name").value = evName;
      $("ev-ip").value = "";
      $("ev-install").value = "";
      state.eventsOffset = 0;
      setView("inspect");
      setSubtab("events");
      loadEvents().then(() => {
        const heading = $("inspect-heading");
        if (heading) heading.focus({ preventScroll: false });
      }).catch(showLoadError);
    });
    right.appendChild(jump);
    hero.appendChild(right);
    box.appendChild(hero);

    if (health.sample === 0) {
      const empty = el("div", { className: "empty-state", style: "margin-top:22px" });
      empty.appendChild(el("strong", null, "所选范围内没有" + def.title + "事件"));
      empty.appendChild(el("span", null, "可调整顶部时间范围、平台或渠道；若刚刚安装应用，部分功能可能尚未触发上报。"));
      box.appendChild(empty);
      return;
    }

    const wrap = el("div", { className: "detail-grid", style: "margin-top:18px" });
    if (key === "playback") {
      const pb = f.playback || {};
      const starts = Number(pb.starts || 0);
      wrap.appendChild(statGrid([
        statBox("开始播放", fmtNum(starts)),
        statBox("完成播放", fmtNum(pb.completes), "完成率 " + (starts ? fmtPct(pb.completion_rate) : "—")),
        statBox("报错", fmtNum(pb.errors), starts ? "错误率 " + fmtPct(pb.error_rate) : "暂无样本"),
      ]));
      wrap.appendChild(subsection("按来源平台", buildBarList(pb.by_source_platform, { emptyText: "暂无来源平台数据" })));
      wrap.appendChild(subsection("按传输模式", buildBarList(pb.by_delivery_mode, { emptyText: "暂无传输模式数据" })));
      wrap.appendChild(subsection("按实际音质", buildBarList(pb.by_served_quality, { emptyText: "暂无音质数据" })));
      wrap.appendChild(subsection("高频错误分类", buildBarList(pb.top_error_categories, { emptyText: "区间内没有播放报错", tone: "bad" }), true));
    } else if (key === "watch_transfer") {
      const wt = f.watch_transfer || {};
      wrap.appendChild(statGrid([
        statBox("传输总计", fmtNum(wt.total)),
        statBox("成功入库", fmtNum(wt.stored), "成功率 " + (Number(wt.total) ? fmtPct(wt.success_rate) : "—")),
        statBox("失败", fmtNum(wt.failed), Number(wt.failed) > 0 ? "需排查" : "区间无失败"),
      ]));
      const chRows = (wt.by_channel || []).map((r) => {
        const total = Number(r.total || 0);
        return [
          { text: labelOf(r.key) },
          { text: fmtNum(total), className: "num" },
          { text: fmtNum(r.stored), className: "num" },
          { text: fmtNum(r.failed), className: "num" },
          { text: total ? fmtPct(Number(r.stored || 0) / total) : "—", className: "num" },
        ];
      });
      wrap.appendChild(subsection("按传输通道", tableWithWrap([{ label: "通道" }, { label: "总计", num: true }, { label: "成功", num: true }, { label: "失败", num: true }, { label: "成功率", num: true }], chRows, "暂无手表传输数据"), true));
      wrap.appendChild(subsection("失败原因", buildBarList(wt.by_failure_reason, { emptyText: "区间内没有传输失败", tone: "bad" })));
      wrap.appendChild(subsection("结果分布", buildBarList(wt.by_outcome, { shareTotal: Number(wt.total || 0), toneMap: outcomeTones(), emptyText: "暂无结果分布" })));
    } else if (key === "sync") {
      const sy = f.sync || {};
      const outcomes = sy.by_outcome || [];
      const success = countFor(outcomes, "success");
      const failed = countFor(outcomes, "failed");
      const queued = countFor(outcomes, "queued");
      const settled = success + failed;
      wrap.appendChild(statGrid([
        statBox("同步总计", fmtNum(sy.total)),
        statBox("成功", fmtNum(success), settled ? "成功占已完成 " + fmtPct(success / settled) : "—"),
        statBox("失败", fmtNum(failed), failed > 0 ? "需排查" : "区间无失败"),
        statBox("排队中", fmtNum(queued), "等待上行的待同步记录"),
      ]));
      wrap.appendChild(subsection("按结果分布", buildBarList(outcomes, { shareTotal: Number(sy.total || 0), toneMap: outcomeTones(), emptyText: "暂无同步数据" })));
      wrap.appendChild(subsection("按同步类型", buildBarList(sy.by_sync_type, { emptyText: "暂无同步类型数据" })));
      const typeNames = [];
      const byType = {};
      for (const row of sy.by_type_outcome || []) {
        const t = row.sync_type || "unknown";
        if (!byType[t]) { byType[t] = {}; typeNames.push(t); }
        byType[t][row.outcome] = Number(row.count || 0);
      }
      const crossRows = typeNames.map((t) => {
        const c = byType[t];
        const total = Object.values(c).reduce((a, b) => a + b, 0);
        return [
          labelOf(t),
          { text: fmtNum(c.success || 0), className: "num" },
          { text: fmtNum(c.queued || 0), className: "num" },
          { text: fmtNum(c.failed || 0), className: "num" },
          { text: fmtNum(total), className: "num" },
        ];
      });
      wrap.appendChild(subsection("类型 × 结果", tableWithWrap([{ label: "同步类型" }, { label: "成功", num: true }, { label: "排队", num: true }, { label: "失败", num: true }, { label: "总计", num: true }], crossRows, "暂无交叉数据"), true));
      wrap.appendChild(subsection("失败错误分类", buildBarList(sy.by_error_category, { emptyText: "区间内没有同步失败", tone: "bad" }), true));
    } else if (key === "plugins") {
      const pl = f.plugins || {};
      const outcomes = pl.by_outcome || [];
      const success = countFor(outcomes, "success");
      const failed = countFor(outcomes, "failed");
      wrap.appendChild(statGrid([
        statBox("插件操作", fmtNum(pl.total)),
        statBox("成功", fmtNum(success)),
        statBox("失败", fmtNum(failed), failed > 0 ? "需排查" : "区间无失败"),
      ]));
      wrap.appendChild(subsection("结果分布", buildBarList(outcomes, { shareTotal: Number(pl.total || 0), toneMap: outcomeTones(), emptyText: "暂无插件操作" })));
      wrap.appendChild(subsection("按动作", buildBarList(pl.by_action, { emptyText: "暂无动作数据" })));
      const pluginRows = (pl.top_plugins || []).map((p) => {
        const total = Number(p.count || 0);
        const failedCount = Number(p.failed_count || 0);
        return [
          { node: el("span", { className: "mono" }, p.plugin_id || "-") },
          { node: el("span", { className: "mono" }, p.plugin_version || "-") },
          labelOf(p.plugin_origin),
          { text: fmtNum(total), className: "num" },
          { text: fmtNum(p.success_count), className: "num" },
          { text: fmtNum(failedCount), className: "num" + (failedCount > 0 ? " text-bad" : "") },
          { text: total ? fmtPct(failedCount / total) : "—", className: "num" },
        ];
      });
      wrap.appendChild(subsection("插件明细", tableWithWrap([{ label: "插件 ID" }, { label: "版本" }, { label: "来源" }, { label: "总计", num: true }, { label: "成功", num: true }, { label: "失败", num: true }, { label: "失败率", num: true }], pluginRows, "暂无插件操作记录"), true));
    } else if (key === "search") {
      const sr = f.search || {};
      const outcomes = sr.by_result_status || [];
      wrap.appendChild(statGrid([
        statBox("搜索次数", fmtNum(sr.total)),
        statBox("有结果", fmtNum(countFor(outcomes, "hit"))),
        statBox("无结果", fmtNum(countFor(outcomes, "empty"))),
        statBox("报错", fmtNum(countFor(outcomes, "error"))),
      ]));
      wrap.appendChild(subsection("结果状态", buildBarList(outcomes, { shareTotal: Number(sr.total || 0), toneMap: outcomeTones(), emptyText: "暂无搜索事件" })));
      wrap.appendChild(subsection("耗时分布", buildBarList(sr.by_latency_bucket, { emptyText: "暂无耗时数据" })));
    } else if (key === "lyrics") {
      const ly = f.lyrics || {};
      const outcomes = ly.by_outcome || [];
      wrap.appendChild(statGrid([
        statBox("歌词加载", fmtNum(ly.total)),
        statBox("命中", fmtNum(countFor(outcomes, "hit"))),
        statBox("未找到", fmtNum(countFor(outcomes, "miss"))),
        statBox("报错", fmtNum(countFor(outcomes, "error"))),
      ]));
      wrap.appendChild(subsection("加载结果", buildBarList(outcomes, { shareTotal: Number(ly.total || 0), toneMap: outcomeTones(), emptyText: "暂无歌词事件" })));
      wrap.appendChild(subsection("命中来源", buildBarList(ly.by_resolved_source, { emptyText: "暂无来源数据" })));
      wrap.appendChild(subsection("耗时分布", buildBarList(ly.by_latency_bucket, { emptyText: "暂无耗时数据" })));
    } else if (key === "update_prompt") {
      const up = f.update_prompt || {};
      const actions = up.by_action || [];
      wrap.appendChild(statGrid([
        statBox("提示事件", fmtNum(up.total)),
        statBox("点击更新", fmtNum(countFor(actions, "clicked_update"))),
        statBox("稍后提醒", fmtNum(countFor(actions, "postponed"))),
        statBox("跳过", fmtNum(countFor(actions, "skipped"))),
        statBox("手动检查", fmtNum(countFor(actions, "manual_check"))),
      ]));
      wrap.appendChild(subsection("动作分布", buildBarList(actions, { shareTotal: Number(up.total || 0), emptyText: "暂无更新提示事件" })));
      wrap.appendChild(subsection("更新渠道", buildBarList(up.by_channel, { emptyText: "暂无渠道数据" })));
      wrap.appendChild(subsection("提示结果", buildBarList(up.by_outcome, { emptyText: "暂无结果数据" })));
    } else {
      const fb = f.feedback_funnel || {};
      const actions = fb.by_action || [];
      wrap.appendChild(statGrid([
        statBox("漏斗事件", fmtNum(fb.total)),
        statBox("打开中心", fmtNum(countFor(actions, "center_opened"))),
        statBox("提交成功", fmtNum(countFor(actions, "submitted"))),
        statBox("提交失败", fmtNum(countFor(actions, "submit_failed"))),
        statBox("追加评论", fmtNum(countFor(actions, "comment_submitted"))),
      ]));
      wrap.appendChild(subsection("动作分布", buildBarList(actions, { shareTotal: Number(fb.total || 0), toneMap: outcomeTones(), emptyText: "暂无反馈事件" })));
      wrap.appendChild(subsection("分类分布", buildBarList(fb.by_category, { emptyText: "暂无分类数据" })));
    }
    box.appendChild(wrap);
  }

  const PROP_LABELS = {
    source_platform: "来源平台", delivery_mode: "传输模式", unblock_source: "解锁来源",
    plugin_id: "插件 ID", plugin_origin: "插件来源", requested_quality: "请求音质",
    served_quality: "实际音质", is_trial: "试听", watch_route: "播放路径",
    audio_output: "音频输出", completed: "播放完成", duration_bucket: "时长区间",
    auto_upgraded: "自动升级音质", error_category: "错误分类", is_terminal: "终止性错误",
    retry_count: "重试次数", outcome: "结果", channel: "传输通道", encoding: "编码格式",
    size_bucket: "文件大小", failure_reason: "失败原因", sync_type: "同步类型",
    direction: "同步方向", item_count_bucket: "项目数", action: "动作",
    plugin_version: "插件版本", previous_version: "原版本", plugin_state: "插件状态",
    scope: "搜索范围", target_platform: "目标平台", search_tab: "搜索标签",
    result_status: "结果状态", failed_provider_count: "失败源数量", latency_bucket: "耗时区间",
    track_platform: "歌曲平台", requested_source: "请求歌词源", resolved_source: "命中歌词源",
    cache_hit: "命中缓存", word_timed: "逐字歌词", has_translation: "含翻译",
    user_initiated: "用户主动触发", target_version: "目标版本", update_channel: "更新渠道",
    include_run_log: "附带运行日志", cold_start: "冷启动", watch_paired: "已配对手表",
    watch_app_installed: "已安装手表 App", icloud_sync_enabled: "开启 iCloud 同步",
    connected_platforms: "已连接平台", installed_plugin_count: "已安装插件",
    official_plugin_count: "官方插件", custom_plugin_count: "自定义插件",
    duration_ms: "使用时长(ms)", tracks_started: "起播曲目", playback_errors: "播放报错",
    category: "分类",
  };

  const PROP_VALUE_KEYS = new Set([
    "source_platform", "delivery_mode", "unblock_source", "plugin_origin", "requested_quality",
    "served_quality", "watch_route", "audio_output", "error_category", "outcome", "channel",
    "failure_reason", "sync_type", "direction", "action", "plugin_state", "scope",
    "target_platform", "search_tab", "result_status", "resolved_source", "requested_source",
    "track_platform", "update_channel", "category",
  ]);

  function formatPropValue(key, value) {
    if (typeof value === "boolean") return value ? "是" : "否";
    if (Array.isArray(value)) {
      return value.length ? value.map((v) => (PROP_VALUE_KEYS.has(key) ? labelOf(v) : String(v))).join("、") : "无";
    }
    if (value === null || value === undefined || value === "") return "未填写";
    if (PROP_VALUE_KEYS.has(key)) return labelOf(value, String(value));
    return String(value);
  }

  function isErrorEvent(ev) {
    const name = String(ev.event_name || "");
    if (name === "playback_error") return true;
    const props = ev.properties || {};
    const outcome = String(props.outcome || "");
    if (outcome === "failed" || outcome === "error") return true;
    if (String(props.result_status || "") === "error") return true;
    if (String(props.action || "") === "submit_failed") return true;
    return false;
  }

  function isGoodEvent(ev) {
    const props = ev.properties || {};
    const outcome = String(props.outcome || "");
    if (outcome === "stored" || outcome === "success" || outcome === "hit") return true;
    if (String(props.result_status || "") === "hit") return true;
    if (String(props.action || "") === "submitted") return true;
    return false;
  }

  async function loadEvents() {
    if (!state.authenticated) return;
    if (state.eventsAbort) state.eventsAbort.abort();
    const abort = new AbortController();
    state.eventsAbort = abort;
    const seq = ++state.eventsSeq;
    const params = baseParams();
    params.set("limit", String(state.eventsLimit));
    params.set("offset", String(state.eventsOffset));
    const evName = $("ev-name").value;
    const evIp = $("ev-ip").value.trim();
    const evInstall = $("ev-install").value.trim();
    if (evName) params.set("event_name", evName);
    if (evIp) params.set("ip", evIp);
    if (evInstall) params.set("install_id", evInstall);
    const tbody = $("events-body");
    if (!state.eventsTotal) {
      clearNode(tbody);
      const tr = el("tr");
      tr.appendChild(el("td", { colspan: "6", className: "skeleton" }, "正在加载事件…"));
      tbody.appendChild(tr);
    }
    try {
      const data = await apiFetch("/v1/admin/telemetry/events?" + params.toString(), { signal: abort.signal });
      if (seq !== state.eventsSeq) return;
      state.eventsData = data;
      state.eventsLoaded = true;
      state.eventsTotal = Number(data.total || 0);
      state.lastEventsParams = params.toString();
      renderActiveEventFilters();
      renderEvents();
    } catch (err) {
      if (err && err.name === "AbortError") return;
      throw err;
    }
  }

  function renderActiveEventFilters() {
    const wrap = $("active-event-filters");
    clearNode(wrap);
    const defs = [
      ["ev-name", "事件：" + (eventLabel($("ev-name").value))],
      ["ev-ip", "IP：" + $("ev-ip").value.trim()],
      ["ev-install", "安装：" + $("ev-install").value.trim()],
    ];
    for (const [id, text] of defs) {
      if (!$(id).value) continue;
      const chip = el("span", { className: "filter-chip" });
      chip.appendChild(document.createTextNode(text));
      const x = el("button", { type: "button", "aria-label": "移除筛选" }, "×");
      x.addEventListener("click", () => {
        $(id).value = "";
        state.eventsOffset = 0;
        loadEvents().catch(showLoadError);
      });
      chip.appendChild(x);
      wrap.appendChild(chip);
    }
  }

  function renderEvents() {
    const data = state.eventsData || { events: [], total: 0 };
    const tbody = $("events-body");
    clearNode(tbody);
    const rows = Array.isArray(data.events) ? data.events : [];
    const total = Number(data.total || 0);
    $("ev-total-label").textContent = total > 0 ? ("命中 " + fmtNum(total) + " 条") : "命中 0 条";
    if (rows.length === 0) {
      const tr = el("tr");
      const td = el("td", { colspan: "6" });
      const box = el("div", { className: "empty-state" });
      box.appendChild(el("strong", null, "当前条件下没有事件"));
      box.appendChild(el("span", null, "可放宽顶部时间范围、切换为「全部渠道」，或清除事件 / IP 筛选后重试。"));
      td.appendChild(box);
      tr.appendChild(td);
      tbody.appendChild(tr);
    } else {
      for (const ev of rows) {
        const tr = el("tr");
        const timeTd = el("td");
        timeTd.appendChild(el("div", { className: "num" }, fmtLocalTime(ev.received_at)));
        timeTd.appendChild(el("div", { className: "small muted", title: shortIso(ev.received_at) }, relativeTime(ev.received_at)));
        tr.appendChild(timeTd);

        const nameTd = el("td");
        const err = isErrorEvent(ev);
        const good = !err && isGoodEvent(ev);
        nameTd.appendChild(el("span", { className: "pill" + (err ? " bad" : good ? " good" : "") }, eventLabel(ev.event_name)));
        if (err && ev.properties && ev.properties.error_category) {
          nameTd.appendChild(el("div", { className: "small muted", style: "margin-top:4px" }, labelOf(ev.properties.error_category)));
        } else if (err && ev.properties && ev.properties.failure_reason) {
          nameTd.appendChild(el("div", { className: "small muted", style: "margin-top:4px" }, labelOf(ev.properties.failure_reason)));
        }
        tr.appendChild(nameTd);

        const verTd = el("td", { className: "small" });
        verTd.appendChild(el("div", { className: "mono" }, (ev.app_version || "-") + (ev.app_build ? " (" + ev.app_build + ")" : "")));
        verTd.appendChild(el("div", { className: "muted" }, (ev.platform === "watchos" ? "watchOS" : ev.platform === "ios" ? "iOS" : (ev.platform || "-")) + " · " + (CHANNEL_LABELS[ev.distribution_channel] || ev.distribution_channel || "未知渠道")));
        tr.appendChild(verTd);

        const srcTd = el("td", { className: "small col-optional" });
        if (ev.ip) {
          const ipBtn = el("button", { type: "button", className: "link-btn mono", title: "按此 IP 过滤事件" }, ev.ip);
          ipBtn.addEventListener("click", () => {
            $("ev-ip").value = ev.ip;
            state.eventsOffset = 0;
            loadEvents().catch(showLoadError);
          });
          srcTd.appendChild(ipBtn);
        } else srcTd.appendChild(el("span", { className: "muted" }, "—"));
        srcTd.appendChild(el("div", { className: "small muted" }, [ev.country, ev.region, ev.city].filter(Boolean).join(" / ") || "未知地区"));
        tr.appendChild(srcTd);

        const idTd = el("td", { className: "mono small col-optional", title: ev.install_id || "" }, (ev.install_id || "—").slice(0, 10) + (ev.install_id ? "…" : ""));
        tr.appendChild(idTd);

        const detailTd = el("td");
        const isOpen = state.expandedEvents && state.expandedEvents.has(ev.event_id);
        const btn = el("button", { type: "button", className: "btn secondary small" }, isOpen ? "收起" : "展开");
        btn.addEventListener("click", () => {
          if (!state.expandedEvents) state.expandedEvents = new Set();
          if (state.expandedEvents.has(ev.event_id)) state.expandedEvents.delete(ev.event_id);
          else state.expandedEvents.add(ev.event_id);
          renderEvents();
        });
        detailTd.appendChild(btn);
        tr.appendChild(detailTd);
        tbody.appendChild(tr);

        if (isOpen) {
          const expandTr = el("tr");
          const expandTd = el("td", { colspan: "6", style: "background:var(--surface-subtle)" });
          const box = el("div", { className: "event-detail" });
          const grid = el("div", { className: "kv-grid" });
          const metas = [
            ["事件 ID", ev.event_id], ["会话 ID", ev.session_id], ["安装 ID", ev.install_id],
            ["端上发生时间", shortIso(ev.occurred_at)], ["服务端接收时间", shortIso(ev.received_at)],
            ["设备型号", ev.device_model || "-"], ["系统版本", ev.os_version || "-"],
            ["分发渠道", CHANNEL_LABELS[ev.distribution_channel] || ev.distribution_channel || "-"],
            ["Locale / 时区", (ev.locale || "-") + " / " + (ev.timezone || "-")],
            ["IP", ev.ip || "-"], ["地理", [ev.country, ev.region, ev.city].filter(Boolean).join(" / ") || "-"],
            ["ASN / 运营商", [ev.asn ? "AS" + ev.asn : "", ev.as_org].filter(Boolean).join(" ") || "-"],
          ];
          const props = ev.properties || {};
          const propEntries = Object.entries(props);
          for (const [k, v] of propEntries) {
            metas.push([PROP_LABELS[k] || k, formatPropValue(k, v)]);
          }
          for (const [k, v] of metas) {
            const item = el("div", { className: "kv-item" });
            item.appendChild(el("span", { className: "kv-key" }, k));
            item.appendChild(el("span", { className: "kv-val" + (/ID|时间/.test(k) ? " mono" : "") }, v));
            grid.appendChild(item);
          }
          box.appendChild(grid);
          const raw = el("details", { className: "data-details" });
          raw.appendChild(el("summary", null, "查看原始 JSON"));
          raw.appendChild(el("pre", { className: "props-pre" }, JSON.stringify(props, null, 2)));
          box.appendChild(raw);
          expandTd.appendChild(box);
          expandTr.appendChild(expandTd);
          tbody.appendChild(expandTr);
        }
      }
    }
    const from = total === 0 ? 0 : state.eventsOffset + 1;
    const to = Math.min(state.eventsOffset + rows.length, total);
    $("ev-summary").textContent = "显示第 " + fmtNum(from) + "–" + fmtNum(to) + " 条，共 " + fmtNum(total) + " 条";
    $("ev-prev").disabled = state.eventsOffset <= 0;
    $("ev-next").disabled = state.eventsOffset + state.eventsLimit >= total;
  }

  async function loadIps() {
    if (!state.authenticated) return;
    if (state.ipsAbort) state.ipsAbort.abort();
    const abort = new AbortController();
    state.ipsAbort = abort;
    const seq = ++state.ipsSeq;
    const params = baseParams();
    params.set("limit", String(state.ipsLimit));
    params.set("offset", String(state.ipsOffset));
    try {
      const data = await apiFetch("/v1/admin/telemetry/ips?" + params.toString(), { signal: abort.signal });
      if (seq !== state.ipsSeq) return;
      state.ipsData = data;
      renderIps();
    } catch (err) {
      if (err && err.name === "AbortError") return;
      throw err;
    }
  }

  function renderIps() {
    const data = state.ipsData;
    const tbody = $("ips-body");
    clearNode(tbody);
    if (!data) {
      $("ip-total-label").textContent = "";
      $("ip-summary").textContent = "尚未加载 IP 数据";
      $("ip-prev").disabled = true;
      $("ip-next").disabled = true;
      return;
    }
    const all = Array.isArray(data.ips) ? data.ips : [];
    const total = Number(data.total || 0);
    const query = state.ipSearch.trim().toLowerCase();
    let rows = all.filter((r) => {
      if (!query) return true;
      return [r.ip, r.country, r.region, r.city, r.as_org, r.asn ? "as" + r.asn : ""].some((v) => String(v || "").toLowerCase().includes(query));
    });
    if (state.ipSort === "error_count") rows = rows.slice().sort((a, b) => Number(b.error_count || 0) - Number(a.error_count || 0) || Number(b.event_count || 0) - Number(a.event_count || 0));
    else if (state.ipSort === "last_seen_at") rows = rows.slice().sort((a, b) => String(b.last_seen_at || "").localeCompare(String(a.last_seen_at || "")));
    else rows = rows.slice().sort((a, b) => Number(b.event_count || 0) - Number(a.event_count || 0));

    $("ip-total-label").textContent = "共 " + fmtNum(total) + " 个 IP" + (query ? " · 当前页匹配 " + rows.length + " 个" : "");
    $("ip-summary").textContent = "当前第 " + (total === 0 ? 0 : state.ipsOffset + 1) + "–" + Math.min(state.ipsOffset + all.length, total) + " 个，共 " + fmtNum(total) + " 个";
    $("ip-prev").disabled = state.ipsOffset <= 0;
    $("ip-next").disabled = state.ipsOffset + state.ipsLimit >= total;
    if (rows.length === 0) {
      const tr = el("tr");
      tr.appendChild(el("td", { colspan: "7", className: "muted small" }, all.length ? "当前页没有符合筛选条件的 IP" : "所选范围内暂无 IP 数据"));
      tbody.appendChild(tr);
      return;
    }
    for (const r of rows) {
      const tr = el("tr");
      const ipTd = el("td");
      const ipBtn = el("button", { type: "button", className: "link-btn mono", title: "查看该 IP 的原始事件" }, r.ip || "unknown");
      ipBtn.addEventListener("click", async () => {
        $("ev-name").value = "";
        $("ev-ip").value = r.ip || "";
        $("ev-install").value = "";
        state.eventsOffset = 0;
        setView("inspect");
        setSubtab("events");
        try {
          await loadEvents();
          $("inspect-heading").scrollIntoView({ behavior: "smooth", block: "start" });
        } catch (err) { showLoadError(err); }
      });
      ipTd.appendChild(ipBtn);
      tr.appendChild(ipTd);
      tr.appendChild(el("td", { className: "small" }, [r.country, r.region, r.city].filter(Boolean).join(" / ") || "-"));
      tr.appendChild(el("td", { className: "small col-optional" }, [r.asn ? "AS" + r.asn : "", r.as_org].filter(Boolean).join(" ") || "-"));
      tr.appendChild(el("td", { className: "num" }, fmtNum(r.unique_installs)));
      tr.appendChild(el("td", { className: "num" }, fmtNum(r.event_count)));
      const errTd = el("td", { className: "num" + (Number(r.error_count || 0) > 0 ? " text-bad" : "") }, fmtNum(r.error_count));
      tr.appendChild(errTd);
      const seen = el("td", { className: "small col-optional" });
      seen.appendChild(el("div", null, fmtLocalTime(r.last_seen_at)));
      seen.appendChild(el("div", { className: "muted", title: shortIso(r.last_seen_at) }, relativeTime(r.last_seen_at)));
      tr.appendChild(seen);
      tbody.appendChild(tr);
    }
  }

  function renderEventsFromState() {
    if (state.eventsData) renderEvents();
  }

  async function loadAll() {
    if (!state.authenticated) return;
    if (state.abort) state.abort.abort();
    const abort = new AbortController();
    state.abort = abort;
    const seq = ++state.reqSeq;
    setLoading(true);
    setError("global-error", "");
    updateFilterNote();
    $("status-text").textContent = "正在更新数据…";

    try {
      const params = baseParams();
      const qs = "?" + params.toString();
      const [overviewRes, featuresRes] = await Promise.allSettled([
        apiFetch("/v1/admin/telemetry/overview" + qs, { signal: abort.signal }),
        apiFetch("/v1/admin/telemetry/features" + qs, { signal: abort.signal }),
      ]);
      if (seq !== state.reqSeq || !state.authenticated) return;

      const failures = [];
      if (overviewRes.status === "fulfilled") state.overviewData = overviewRes.value;
      else failures.push("概览：" + (overviewRes.reason?.message || "加载失败"));
      if (featuresRes.status === "fulfilled") state.featuresData = featuresRes.value;
      else failures.push("功能指标：" + (featuresRes.reason?.message || "加载失败"));

      if (state.overviewData) renderHealth(state.overviewData, state.featuresData || {});
      if (state.overviewData && state.featuresData) renderAllFromState();
      renderFeaturesFromState();
      renderDistributionsFromState();

      if (state.ipsOffset === 0) {
        loadIps().catch(() => {});
      }

      state.eventsOffset = 0;
      if (state.eventsLoaded) {
        await loadEvents().catch((err) => { if (err?.name !== "AbortError") failures.push("事件列表：" + err.message); });
      }

      if (failures.length > 0) {
        setError("global-error", "部分数据更新失败（页面可能保留上次成功数据）：" + failures.join("；"));
      }
      state.lastSuccessAt = new Date();
      const hms = state.lastSuccessAt.toLocaleTimeString("zh-CN", { hour12: false });
      $("status-text").textContent = "更新于 " + hms + (failures.length ? "（部分失败）" : "");
    } catch (err) {
      if (err && err.name === "AbortError") return;
      if (!state.authenticated) return;
      const msg = (err && err.message) || String(err);
      setError("global-error", "数据加载失败：" + msg + (state.lastSuccessAt ? "（最后成功于 " + state.lastSuccessAt.toLocaleTimeString("zh-CN", { hour12: false }) + "）" : ""));
      $("status-text").textContent = "连接失败";
    } finally {
      if (seq === state.reqSeq) setLoading(false);
    }
  }

  // Event wiring
  $("login-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    setError("login-error", "");
    const password = $("admin-password-input").value.trim();
    if (!password) {
      setError("login-error", "请输入管理密码");
      return;
    }
    const submitBtn = $("login-submit");
    submitBtn.disabled = true;
    submitBtn.textContent = "登录中…";
    try {
      const res = await fetch("/v1/admin/telemetry/login", {
        method: "POST",
        credentials: "same-origin",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ password }),
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) {
        setError("login-error", data.error || "登录失败 (" + res.status + ")");
        return;
      }
      $("admin-password-input").value = "";
      showAuth(true);
      await loadAll();
    } catch (err) {
      setError("login-error", err && err.message ? err.message : "网络错误");
    } finally {
      submitBtn.disabled = false;
      submitBtn.textContent = "登录看板";
    }
  });

  $("logout-btn").addEventListener("click", async () => {
    state.authenticated = false;
    if (state.abort) state.abort.abort();
    if (state.eventsAbort) state.eventsAbort.abort();
    if (state.ipsAbort) state.ipsAbort.abort();
    await fetch("/v1/admin/telemetry/logout", { method: "POST", credentials: "same-origin" }).catch(() => {});
    showAuth(false);
  });

  $("refresh-btn").addEventListener("click", () => {
    state.ipsOffset = 0;
    loadAll();
  });

  for (const id of ["filter-days", "filter-platform", "filter-channel"]) {
    $(id).addEventListener("change", () => {
      updateFilterNote();
      state.ipsOffset = 0;
      state.ipsData = null;
      state.trendIndex = -1;
      loadAll();
    });
  }

  for (const tab of document.querySelectorAll(".nav-tab")) {
    tab.addEventListener("click", () => setView(tab.getAttribute("data-view")));
  }
  for (const btn of document.querySelectorAll("[data-goto]")) {
    btn.addEventListener("click", () => setView(btn.getAttribute("data-goto")));
  }
  for (const btn of document.querySelectorAll(".subtab")) {
    btn.addEventListener("click", () => setSubtab(btn.getAttribute("data-subtab")));
  }

  $("trend-metric-switch").addEventListener("click", (ev) => {
    const btn = ev.target.closest("button[data-metric]");
    if (!btn) return;
    state.trendMetric = btn.getAttribute("data-metric");
    renderTrend();
  });

  $("trend-chart").addEventListener("keydown", (ev) => {
    const series = (state.overviewData && state.overviewData.daily_trend) || [];
    if (!series.length) return;
    const current = state.trendIndex < 0 || state.trendIndex >= series.length ? series.length - 1 : state.trendIndex;
    if (ev.key === "ArrowRight") {
      ev.preventDefault();
      state.trendIndex = Math.min(series.length - 1, current + 1);
      state.trendHover = true;
      renderTrend();
    } else if (ev.key === "ArrowLeft") {
      ev.preventDefault();
      state.trendIndex = Math.max(0, current - 1);
      state.trendHover = true;
      renderTrend();
    } else if (ev.key === "Escape") {
      state.trendIndex = -1;
      state.trendHover = false;
      renderTrend();
    }
  });

  if (typeof ResizeObserver === "function") {
    let rafId = 0;
    const ro = new ResizeObserver(() => {
      if (state.view !== "overview" || !state.overviewData) return;
      cancelAnimationFrame(rafId);
      rafId = requestAnimationFrame(() => renderTrend());
    });
    ro.observe($("trend-chart"));
  }

  $("dist-dims").addEventListener("click", (ev) => {
    const btn = ev.target.closest("button[data-dim]");
    if (!btn) return;
    state.distDim = btn.getAttribute("data-dim");
    if (state.overviewData) renderDistributions(state.overviewData);
  });

  function applyEventFilters() {
    state.eventsOffset = 0;
    loadEvents().catch(showLoadError);
  }
  $("ev-apply").addEventListener("click", applyEventFilters);
  $("ev-reset").addEventListener("click", () => {
    $("ev-name").value = "";
    $("ev-ip").value = "";
    $("ev-install").value = "";
    applyEventFilters();
  });
  for (const id of ["ev-ip", "ev-install"]) {
    $(id).addEventListener("keydown", (ev) => {
      if (ev.key === "Enter") {
        ev.preventDefault();
        applyEventFilters();
      }
    });
  }
  $("ev-prev").addEventListener("click", () => {
    state.eventsOffset = Math.max(0, state.eventsOffset - state.eventsLimit);
    loadEvents().catch(showLoadError);
  });
  $("ev-next").addEventListener("click", () => {
    if (state.eventsOffset + state.eventsLimit < state.eventsTotal) {
      state.eventsOffset += state.eventsLimit;
      loadEvents().catch(showLoadError);
    }
  });
  $("ip-search").addEventListener("input", (ev) => {
    state.ipSearch = ev.target.value;
    renderIps();
  });
  $("ip-sort").addEventListener("change", (ev) => {
    state.ipSort = ev.target.value;
    renderIps();
  });
  $("ip-prev").addEventListener("click", () => {
    state.ipsOffset = Math.max(0, state.ipsOffset - state.ipsLimit);
    loadIps().catch(showLoadError);
  });
  $("ip-next").addEventListener("click", () => {
    if (state.ipsData && state.ipsOffset + state.ipsLimit < Number(state.ipsData.total || 0)) {
      state.ipsOffset += state.ipsLimit;
      loadIps().catch(showLoadError);
    }
  });

  updateFilterNote();
  if (state.authenticated) {
    loadAll();
  } else {
    $("status-text").textContent = "等待登录";
  }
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
