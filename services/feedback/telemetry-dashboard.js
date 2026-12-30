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
<title>GoCo Telemetry</title>
<style>
:root {
  --bg: #f5f7fb;
  --surface: #ffffff;
  --surface-alt: #eef2f7;
  --border: #d7dee8;
  --text: #151b26;
  --muted: #5a6679;
  --accent: #2563eb;
  --accent-soft: rgba(37, 99, 235, 0.12);
  --good: #059669;
  --warn: #d97706;
  --bad: #dc2626;
  --shadow: 0 1px 2px rgba(15, 23, 42, 0.06);
  --radius: 12px;
  --mono: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg: #0c111a;
    --surface: #141b27;
    --surface-alt: #1b2434;
    --border: #2a3548;
    --text: #e6ecf5;
    --muted: #93a1b8;
    --accent: #60a5fa;
    --accent-soft: rgba(96, 165, 250, 0.16);
    --good: #34d399;
    --warn: #fbbf24;
    --bad: #f87171;
    --shadow: 0 1px 3px rgba(0, 0, 0, 0.35);
  }
}
* { box-sizing: border-box; }
body {
  margin: 0;
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Hiragino Sans GB", sans-serif;
  background: var(--bg);
  color: var(--text);
  line-height: 1.45;
}
.hidden { display: none !important; }
.wrap {
  max-width: 1320px;
  margin: 0 auto;
  padding: 20px 16px 48px;
}
.card {
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: var(--radius);
  box-shadow: var(--shadow);
  padding: 16px;
}
.login-shell {
  min-height: 100vh;
  display: flex;
  align-items: center;
  justify-content: center;
  padding: 16px;
}
.login-card {
  width: 100%;
  max-width: 400px;
  padding: 28px;
}
.login-card h1 {
  margin: 0 0 6px;
  font-size: 22px;
}
.muted { color: var(--muted); }
.small { font-size: 12px; }
.mono { font-family: var(--mono); }
label.field-label {
  display: block;
  margin: 16px 0 6px;
  font-size: 13px;
  color: var(--muted);
}
input, select, button {
  font: inherit;
  color: inherit;
}
input[type="password"], input[type="text"], select {
  background: var(--surface-alt);
  border: 1px solid var(--border);
  border-radius: 8px;
  padding: 8px 10px;
  outline: none;
}
input:focus, select:focus {
  border-color: var(--accent);
}
.btn {
  background: var(--accent);
  color: #ffffff;
  border: 1px solid transparent;
  border-radius: 8px;
  padding: 8px 14px;
  cursor: pointer;
  font-weight: 600;
}
.btn:hover { opacity: 0.92; }
.btn.secondary {
  background: var(--surface-alt);
  color: var(--text);
  border-color: var(--border);
}
.btn.full { width: 100%; margin-top: 14px; }
.error-banner {
  margin-top: 12px;
  padding: 10px 12px;
  border-radius: 8px;
  border: 1px solid var(--bad);
  color: var(--bad);
  background: rgba(220, 38, 38, 0.08);
  font-size: 13px;
}
.topbar {
  display: flex;
  flex-wrap: wrap;
  gap: 12px;
  align-items: center;
  justify-content: space-between;
  margin-bottom: 16px;
}
.brand {
  display: flex;
  align-items: baseline;
  gap: 10px;
}
.brand h1 { margin: 0; font-size: 20px; }
.controls {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  align-items: center;
}
.kpi-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(160px, 1fr));
  gap: 12px;
  margin-bottom: 16px;
}
.kpi-card .label { font-size: 12px; color: var(--muted); }
.kpi-card .value { font-size: 26px; font-weight: 700; margin-top: 4px; font-variant-numeric: tabular-nums; }
.kpi-card .sub { font-size: 12px; color: var(--muted); margin-top: 2px; }
.grid-2 {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 14px;
  margin-bottom: 16px;
}
.grid-4 {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(260px, 1fr));
  gap: 12px;
  margin-bottom: 16px;
}
@media (max-width: 900px) {
  .grid-2 { grid-template-columns: 1fr; }
}
.section-title {
  margin: 0 0 12px;
  font-size: 15px;
  font-weight: 600;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
}
.chart-wrap {
  width: 100%;
  overflow-x: auto;
}
.chart-svg {
  width: 100%;
  min-width: 480px;
  height: 220px;
  display: block;
}
.legend {
  display: flex;
  gap: 14px;
  font-size: 12px;
  color: var(--muted);
  margin-top: 8px;
}
.legend-dot {
  display: inline-block;
  width: 9px;
  height: 9px;
  border-radius: 50%;
  margin-right: 4px;
}
table {
  width: 100%;
  border-collapse: collapse;
  font-size: 13px;
}
th, td {
  text-align: left;
  padding: 8px 10px;
  border-bottom: 1px solid var(--border);
  vertical-align: top;
}
th {
  color: var(--muted);
  font-weight: 600;
  font-size: 12px;
  white-space: nowrap;
}
.table-scroll {
  width: 100%;
  overflow-x: auto;
}
.bar-list {
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.bar-row {
  display: grid;
  grid-template-columns: minmax(90px, 1.2fr) 2fr auto;
  gap: 8px;
  align-items: center;
  font-size: 12px;
}
.bar-key {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.bar-track {
  height: 8px;
  border-radius: 999px;
  background: var(--surface-alt);
  overflow: hidden;
}
.bar-fill {
  height: 100%;
  border-radius: 999px;
  background: var(--accent);
}
.bar-val {
  font-variant-numeric: tabular-nums;
  color: var(--muted);
  min-width: 34px;
  text-align: right;
}
.stat-row {
  display: flex;
  flex-wrap: wrap;
  gap: 12px;
  margin-bottom: 10px;
  font-size: 13px;
}
.pill {
  display: inline-block;
  padding: 2px 8px;
  border-radius: 999px;
  background: var(--accent-soft);
  color: var(--accent);
  font-size: 12px;
  font-weight: 600;
}
.pill.good { background: rgba(5, 150, 105, 0.14); color: var(--good); }
.pill.bad { background: rgba(220, 38, 38, 0.14); color: var(--bad); }
.link-btn {
  background: none;
  border: none;
  color: var(--accent);
  padding: 0;
  cursor: pointer;
  font-family: var(--mono);
  font-size: 12px;
  text-decoration: underline;
}
.props-pre {
  margin: 6px 0 0;
  padding: 10px;
  border-radius: 8px;
  background: var(--surface-alt);
  font-family: var(--mono);
  font-size: 12px;
  white-space: pre-wrap;
  word-break: break-word;
  max-height: 220px;
  overflow: auto;
}
.pager {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin-top: 10px;
  font-size: 12px;
  color: var(--muted);
}
.filter-inline {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  margin-bottom: 12px;
  align-items: center;
}
.spacer { margin-bottom: 16px; }
</style>
</head>
<body>
<section id="login-view" class="login-shell${authenticated ? " hidden" : ""}">
  <form id="login-form" class="card login-card" autocomplete="on">
    <h1>GoCo Telemetry</h1>
    <p class="muted small">请输入管理密码以查看匿名聚合遥测与稳定性看板。</p>
    <label class="field-label" for="admin-password-input">管理密码</label>
    <input id="admin-password-input" type="password" name="password" autocomplete="current-password" placeholder="请输入管理密码" style="width:100%" required>
    <button type="submit" class="btn full">登录</button>
    <div id="login-error" class="error-banner hidden" role="alert"></div>
  </form>
</section>

<main id="app-view" class="wrap${authenticated ? "" : " hidden"}">
  <header class="topbar">
    <div class="brand">
      <h1>GoCo Telemetry</h1>
      <span id="status-text" class="small muted"></span>
    </div>
    <div class="controls">
      <select id="filter-days" aria-label="时间范围">
        <option value="7">近 7 天</option>
        <option value="14">近 14 天</option>
        <option value="30" selected>近 30 天</option>
        <option value="90">近 90 天</option>
        <option value="365">近 365 天</option>
      </select>
      <select id="filter-platform" aria-label="平台">
        <option value="all" selected>全部平台</option>
        <option value="ios">iOS</option>
        <option value="watchos">watchOS</option>
      </select>
      <select id="filter-channel" aria-label="分发渠道">
        <option value="prod" selected>正式 (prod)</option>
        <option value="all">全部渠道</option>
        <option value="appstore">App Store</option>
        <option value="testflight">TestFlight</option>
        <option value="unknown">未知</option>
        <option value="debug">Debug</option>
      </select>
      <button id="refresh-btn" type="button" class="btn secondary">刷新</button>
      <button id="logout-btn" type="button" class="btn secondary">退出</button>
    </div>
  </header>

  <div id="global-error" class="error-banner hidden spacer" role="alert"></div>

  <section id="kpi-grid" class="kpi-grid"></section>

  <section class="grid-2">
    <div class="card">
      <h2 class="section-title">日活与事件趋势</h2>
      <div id="trend-chart" class="chart-wrap"></div>
      <div class="legend">
        <span><span class="legend-dot" style="background:var(--accent)"></span>活跃安装</span>
        <span><span class="legend-dot" style="background:var(--good)"></span>新增安装</span>
        <span><span class="legend-dot" style="background:var(--warn)"></span>事件量</span>
      </div>
    </div>
    <div class="card">
      <h2 class="section-title">队列留存（D1 / D7 / D30）</h2>
      <div class="table-scroll">
        <table>
          <thead>
            <tr><th>窗口</th><th>符合条件</th><th>留存安装</th><th>留存率</th></tr>
          </thead>
          <tbody id="retention-body"></tbody>
        </table>
      </div>
    </div>
  </section>

  <section class="spacer">
    <h2 class="section-title">环境与地理分布</h2>
    <div id="distributions-grid" class="grid-4"></div>
  </section>

  <section class="spacer">
    <h2 class="section-title">功能稳定性面板</h2>
    <div id="features-grid" class="grid-2"></div>
  </section>

  <section class="card spacer">
    <h2 class="section-title">IP 与运营商聚合</h2>
    <div class="table-scroll">
      <table>
        <thead>
          <tr>
            <th>IP</th>
            <th>地理</th>
            <th>ASN / 运营商</th>
            <th>独立安装</th>
            <th>事件数</th>
            <th>错误数</th>
            <th>最近上报</th>
          </tr>
        </thead>
        <tbody id="ips-body"></tbody>
      </table>
    </div>
  </section>

  <section class="card">
    <h2 class="section-title">原始事件浏览器</h2>
    <div class="filter-inline">
      <select id="ev-name" aria-label="事件类型">
        <option value="">全部事件</option>
        <option value="app_launch">app_launch</option>
        <option value="session_end">session_end</option>
        <option value="playback_start">playback_start</option>
        <option value="playback_complete">playback_complete</option>
        <option value="playback_error">playback_error</option>
        <option value="watch_transfer_result">watch_transfer_result</option>
        <option value="sync_result">sync_result</option>
        <option value="plugin_action">plugin_action</option>
        <option value="search_executed">search_executed</option>
        <option value="lyrics_loaded">lyrics_loaded</option>
        <option value="update_prompt">update_prompt</option>
        <option value="feedback_funnel">feedback_funnel</option>
      </select>
      <input id="ev-ip" type="text" placeholder="按 IP 过滤">
      <input id="ev-install" type="text" placeholder="按 install_id 过滤">
      <button id="ev-apply" type="button" class="btn secondary">筛选</button>
      <button id="ev-reset" type="button" class="btn secondary">重置</button>
    </div>
    <div class="table-scroll">
      <table>
        <thead>
          <tr>
            <th>接收时间</th>
            <th>事件</th>
            <th>平台 / 版本 / 渠道</th>
            <th>IP / 地区</th>
            <th>安装 ID</th>
            <th>详情</th>
          </tr>
        </thead>
        <tbody id="events-body"></tbody>
      </table>
    </div>
    <div class="pager">
      <span id="ev-summary">0 条记录</span>
      <div>
        <button id="ev-prev" type="button" class="btn secondary">上一页</button>
        <button id="ev-next" type="button" class="btn secondary">下一页</button>
      </div>
    </div>
  </section>
</main>

<script nonce="${nonce}">
(() => {
  "use strict";

  const state = {
    authenticated: ${initialAuth},
    eventsOffset: 0,
    eventsLimit: 50,
    eventsTotal: 0,
  };

  function $(id) { return document.getElementById(id); }

  function fmtNum(n) {
    const v = Number(n || 0);
    return Number.isFinite(v) ? v.toLocaleString("zh-CN") : "0";
  }

  function fmtPct(r) {
    const v = Number(r || 0);
    if (!Number.isFinite(v)) return "0.0%";
    return (v * 100).toFixed(1) + "%";
  }

  function shortTime(iso) {
    if (!iso) return "-";
    return String(iso).replace("T", " ").replace(/\\.\\d+Z$/, "Z");
  }

  function showAuth(authenticated) {
    state.authenticated = authenticated;
    $("login-view").classList.toggle("hidden", authenticated);
    $("app-view").classList.toggle("hidden", !authenticated);
  }

  function setError(id, msg) {
    const el = $(id);
    if (!msg) {
      el.textContent = "";
      el.classList.add("hidden");
    } else {
      el.textContent = msg;
      el.classList.remove("hidden");
    }
  }

  function clearNode(node) {
    while (node.firstChild) node.removeChild(node.firstChild);
  }

  function el(tag, attrs, text) {
    const node = document.createElement(tag);
    if (attrs) {
      for (const [k, v] of Object.entries(attrs)) {
        if (k === "className") node.className = v;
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
        node.setAttribute(k, String(v));
      }
    }
    return node;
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

  function renderKpis(overview, features) {
    const grid = $("kpi-grid");
    clearNode(grid);
    const k = overview.kpis || {};
    const pb = features.playback || {};
    const wt = features.watch_transfer || {};
    const items = [
      { label: "今日活跃 (DAU)", value: fmtNum(k.dau), sub: "当前筛选渠道" },
      { label: "近 7 日活跃 (WAU)", value: fmtNum(k.wau), sub: "去重安装数" },
      { label: "近 30 日活跃 (MAU)", value: fmtNum(k.mau), sub: "去重安装数" },
      { label: "累计安装", value: fmtNum(k.total_installs), sub: "区间新增 " + fmtNum(k.new_installs_in_range) },
      { label: "区间事件量", value: fmtNum(k.total_events), sub: overview.filters.start_day + " ~ " + overview.filters.end_day },
      { label: "播放成功率", value: pb.starts > 0 ? fmtPct(1 - (pb.error_rate || 0)) : "-", sub: "起播 " + fmtNum(pb.starts) + " / 报错 " + fmtNum(pb.errors) },
      { label: "手表传输成功率", value: wt.total > 0 ? fmtPct(wt.success_rate) : "-", sub: "成功 " + fmtNum(wt.stored) + " / 总计 " + fmtNum(wt.total) },
    ];
    for (const item of items) {
      const card = el("div", { className: "card kpi-card" });
      card.appendChild(el("div", { className: "label" }, item.label));
      card.appendChild(el("div", { className: "value" }, item.value));
      card.appendChild(el("div", { className: "sub" }, item.sub));
      grid.appendChild(card);
    }
  }

  function renderTrend(series) {
    const container = $("trend-chart");
    clearNode(container);
    if (!Array.isArray(series) || series.length === 0) {
      container.appendChild(el("p", { className: "muted small" }, "暂无趋势数据"));
      return;
    }
    const width = 640;
    const height = 220;
    const padL = 36;
    const padR = 36;
    const padT = 16;
    const padB = 28;
    const plotW = width - padL - padR;
    const plotH = height - padT - padB;
    const maxUsers = Math.max(1, ...series.map((d) => Math.max(d.active_users || 0, d.new_installs || 0)));
    const maxEvents = Math.max(1, ...series.map((d) => d.events || 0));

    const svg = svgEl("svg", { viewBox: "0 0 " + width + " " + height, class: "chart-svg", role: "img", "aria-label": "日活与事件趋势图" });

    for (let i = 0; i <= 4; i += 1) {
      const y = padT + (plotH * i) / 4;
      svg.appendChild(svgEl("line", { x1: padL, y1: y, x2: width - padR, y2: y, stroke: "var(--border)", "stroke-width": 1, "stroke-dasharray": "3 3" }));
      const label = svgEl("text", { x: padL - 6, y: y + 4, "text-anchor": "end", fill: "var(--muted)", "font-size": 10 });
      label.textContent = String(Math.round(maxUsers * (1 - i / 4)));
      svg.appendChild(label);
    }

    const stepX = series.length > 1 ? plotW / (series.length - 1) : 0;
    const barW = Math.max(2, Math.min(18, (plotW / series.length) * 0.6));

    series.forEach((d, idx) => {
      const x = series.length > 1 ? padL + idx * stepX : padL + plotW / 2;
      const evH = ((d.events || 0) / maxEvents) * plotH;
      const bar = svgEl("rect", {
        x: x - barW / 2,
        y: padT + plotH - evH,
        width: barW,
        height: Math.max(0, evH),
        fill: "var(--warn)",
        opacity: "0.28",
        rx: 2,
      });
      const title = svgEl("title");
      title.textContent = d.day + " | 活跃: " + (d.active_users || 0) + " | 新增: " + (d.new_installs || 0) + " | 事件: " + (d.events || 0);
      bar.appendChild(title);
      svg.appendChild(bar);
    });

    function buildPath(getter, maxVal) {
      return series.map((d, idx) => {
        const x = series.length > 1 ? padL + idx * stepX : padL + plotW / 2;
        const y = padT + plotH - ((getter(d) || 0) / maxVal) * plotH;
        return (idx === 0 ? "M" : "L") + x.toFixed(1) + "," + y.toFixed(1);
      }).join(" ");
    }

    svg.appendChild(svgEl("path", { d: buildPath((d) => d.active_users, maxUsers), fill: "none", stroke: "var(--accent)", "stroke-width": 2.2 }));
    svg.appendChild(svgEl("path", { d: buildPath((d) => d.new_installs, maxUsers), fill: "none", stroke: "var(--good)", "stroke-width": 1.8, "stroke-dasharray": "4 2" }));

    const labelIdxs = series.length <= 5 ? series.map((_, i) => i) : [0, Math.floor((series.length - 1) / 2), series.length - 1];
    for (const idx of labelIdxs) {
      const x = series.length > 1 ? padL + idx * stepX : padL + plotW / 2;
      const t = svgEl("text", { x, y: height - 8, "text-anchor": "middle", fill: "var(--muted)", "font-size": 10 });
      t.textContent = String(series[idx].day).slice(5);
      svg.appendChild(t);
    }

    const rMax = svgEl("text", { x: width - padR + 6, y: padT + 4, fill: "var(--warn)", "font-size": 10 });
    rMax.textContent = String(maxEvents);
    svg.appendChild(rMax);

    container.appendChild(svg);
  }

  function renderRetention(ret) {
    const tbody = $("retention-body");
    clearNode(tbody);
    for (const [label, key] of [["D1（次日）", "d1"], ["D7（第 7 日）", "d7"], ["D30（第 30 日）", "d30"]]) {
      const r = (ret && ret[key]) || { eligible: 0, retained: 0, rate: 0 };
      const tr = el("tr");
      tr.appendChild(el("td", null, label));
      tr.appendChild(el("td", null, fmtNum(r.eligible)));
      tr.appendChild(el("td", null, fmtNum(r.retained)));
      tr.appendChild(el("td", null, r.eligible > 0 ? fmtPct(r.rate) : "-"));
      tbody.appendChild(tr);
    }
  }

  function buildBarList(rows) {
    const wrap = el("div", { className: "bar-list" });
    if (!Array.isArray(rows) || rows.length === 0) {
      wrap.appendChild(el("div", { className: "small muted" }, "暂无数据"));
      return wrap;
    }
    const maxVal = Math.max(1, ...rows.map((r) => Number(r.count || 0)));
    for (const r of rows.slice(0, 10)) {
      const row = el("div", { className: "bar-row" });
      const keyLabel = r.key ? String(r.key) : "(空)";
      row.appendChild(el("span", { className: "bar-key mono", title: keyLabel }, keyLabel));
      const track = el("div", { className: "bar-track" });
      const fill = el("div", { className: "bar-fill" });
      fill.style.width = Math.max(2, Math.round((Number(r.count || 0) / maxVal) * 100)) + "%";
      track.appendChild(fill);
      row.appendChild(track);
      row.appendChild(el("span", { className: "bar-val" }, fmtNum(r.count)));
      wrap.appendChild(row);
    }
    return wrap;
  }

  function renderDistributions(dist) {
    const grid = $("distributions-grid");
    clearNode(grid);
    const sections = [
      ["平台", dist.platform],
      ["应用版本", dist.version],
      ["系统版本", dist.os_version],
      ["设备型号", dist.device_model],
      ["分发渠道", dist.channel],
      ["国家/地区", dist.country],
      ["省份/州", dist.region],
      ["运营商 (AS Org)", dist.as_org],
    ];
    for (const [title, rows] of sections) {
      const card = el("div", { className: "card" });
      card.appendChild(el("h3", { className: "section-title" }, title));
      card.appendChild(buildBarList(rows || []));
      grid.appendChild(card);
    }
  }

  function renderFeatureCard(title, pills, subsections) {
    const card = el("div", { className: "card" });
    card.appendChild(el("h3", { className: "section-title" }, title));
    if (pills && pills.length > 0) {
      const row = el("div", { className: "stat-row" });
      for (const p of pills) {
        row.appendChild(el("span", { className: "pill" + (p.cls ? " " + p.cls : "") }, p.text));
      }
      card.appendChild(row);
    }
    for (const sub of subsections) {
      card.appendChild(el("div", { className: "small muted", style: "margin:10px 0 6px;font-weight:600" }, sub.title));
      card.appendChild(sub.node);
    }
    return card;
  }

  function renderFeatures(f) {
    const grid = $("features-grid");
    clearNode(grid);
    const pb = f.playback || {};
    grid.appendChild(renderFeatureCard(
      "播放稳定性",
      [
        { text: "起播 " + fmtNum(pb.starts) },
        { text: "完成 " + fmtNum(pb.completes), cls: "good" },
        { text: "错误 " + fmtNum(pb.errors) + " (" + fmtPct(pb.error_rate) + ")", cls: pb.error_rate > 0.05 ? "bad" : "" },
      ],
      [
        { title: "按来源平台", node: buildBarList(pb.by_source_platform) },
        { title: "按传输模式", node: buildBarList(pb.by_delivery_mode) },
        { title: "按实际音质", node: buildBarList(pb.by_served_quality) },
        { title: "高频错误分类", node: buildBarList(pb.top_error_categories) },
      ],
    ));

    const wt = f.watch_transfer || {};
    const wtTbl = el("table");
    const wtHead = el("tr");
    ["通道", "总计", "成功", "失败"].forEach((h) => wtHead.appendChild(el("th", null, h)));
    wtTbl.appendChild(el("thead")).appendChild(wtHead);
    const wtBody = el("tbody");
    for (const row of (wt.by_channel || [])) {
      const tr = el("tr");
      tr.appendChild(el("td", { className: "mono" }, row.key || "-"));
      tr.appendChild(el("td", null, fmtNum(row.total)));
      tr.appendChild(el("td", null, fmtNum(row.stored)));
      tr.appendChild(el("td", null, fmtNum(row.failed)));
      wtBody.appendChild(tr);
    }
    if ((wt.by_channel || []).length === 0) {
      const tr = el("tr");
      tr.appendChild(el("td", { colspan: 4, className: "muted small" }, "暂无数据"));
      wtBody.appendChild(tr);
    }
    wtTbl.appendChild(wtBody);
    grid.appendChild(renderFeatureCard(
      "手表传输",
      [
        { text: "总计 " + fmtNum(wt.total) },
        { text: "成功 " + fmtNum(wt.stored) + " (" + fmtPct(wt.success_rate) + ")", cls: "good" },
        { text: "失败 " + fmtNum(wt.failed), cls: wt.failed > 0 ? "bad" : "" },
      ],
      [
        { title: "按通道", node: el("div", { className: "table-scroll" }) },
        { title: "失败原因", node: buildBarList(wt.by_failure_reason) },
      ],
    ));
    grid.lastChild.querySelector(".table-scroll").appendChild(wtTbl);

    const sy = f.sync || {};
    grid.appendChild(renderFeatureCard(
      "同步结果",
      [{ text: "总计 " + fmtNum(sy.total) }],
      [
        { title: "按同步类型", node: buildBarList(sy.by_sync_type) },
        { title: "按结果", node: buildBarList(sy.by_outcome) },
        { title: "错误分类", node: buildBarList(sy.by_error_category) },
      ],
    ));

    const pl = f.plugins || {};
    const plTbl = el("table");
    const plHead = el("tr");
    ["插件", "版本", "来源", "总计", "失败"].forEach((h) => plHead.appendChild(el("th", null, h)));
    plTbl.appendChild(el("thead")).appendChild(plHead);
    const plBody = el("tbody");
    for (const p of (pl.top_plugins || [])) {
      const tr = el("tr");
      tr.appendChild(el("td", { className: "mono" }, p.plugin_id || "-"));
      tr.appendChild(el("td", { className: "mono" }, p.plugin_version || "-"));
      tr.appendChild(el("td", null, p.plugin_origin || "-"));
      tr.appendChild(el("td", null, fmtNum(p.count)));
      tr.appendChild(el("td", null, fmtNum(p.failed_count)));
      plBody.appendChild(tr);
    }
    if ((pl.top_plugins || []).length === 0) {
      const tr = el("tr");
      tr.appendChild(el("td", { colspan: 5, className: "muted small" }, "暂无数据"));
      plBody.appendChild(tr);
    }
    plTbl.appendChild(plBody);
    grid.appendChild(renderFeatureCard(
      "插件操作",
      [{ text: "总计 " + fmtNum(pl.total) }],
      [
        { title: "按动作", node: buildBarList(pl.by_action) },
        { title: "热门插件", node: el("div", { className: "table-scroll" }) },
      ],
    ));
    grid.lastChild.querySelector(".table-scroll").appendChild(plTbl);

    const sr = f.search || {};
    grid.appendChild(renderFeatureCard(
      "搜索",
      [{ text: "总计 " + fmtNum(sr.total) }],
      [
        { title: "结果状态", node: buildBarList(sr.by_result_status) },
        { title: "耗时分桶", node: buildBarList(sr.by_latency_bucket) },
      ],
    ));

    const ly = f.lyrics || {};
    grid.appendChild(renderFeatureCard(
      "歌词加载",
      [{ text: "总计 " + fmtNum(ly.total) }],
      [
        { title: "结果", node: buildBarList(ly.by_outcome) },
        { title: "命中来源", node: buildBarList(ly.by_resolved_source) },
      ],
    ));

    const up = f.update_prompt || {};
    grid.appendChild(renderFeatureCard(
      "更新提示漏斗",
      [{ text: "总计 " + fmtNum(up.total) }],
      [
        { title: "动作分布", node: buildBarList(up.by_action) },
        { title: "渠道分布", node: buildBarList(up.by_channel) },
      ],
    ));

    const fb = f.feedback_funnel || {};
    grid.appendChild(renderFeatureCard(
      "反馈漏斗",
      [{ text: "总计 " + fmtNum(fb.total) }],
      [
        { title: "动作分布", node: buildBarList(fb.by_action) },
        { title: "分类分布", node: buildBarList(fb.by_category) },
      ],
    ));
  }

  function renderIps(data) {
    const tbody = $("ips-body");
    clearNode(tbody);
    const rows = data.ips || [];
    if (rows.length === 0) {
      const tr = el("tr");
      tr.appendChild(el("td", { colspan: 7, className: "muted small" }, "暂无 IP 数据"));
      tbody.appendChild(tr);
      return;
    }
    for (const r of rows) {
      const tr = el("tr");
      const ipTd = el("td");
      const ipBtn = el("button", { type: "button", className: "link-btn" }, r.ip || "unknown");
      ipBtn.addEventListener("click", () => {
        $("ev-ip").value = r.ip || "";
        state.eventsOffset = 0;
        loadEvents();
        $("ev-ip").scrollIntoView({ behavior: "smooth", block: "center" });
      });
      ipTd.appendChild(ipBtn);
      tr.appendChild(ipTd);
      const geo = [r.country, r.region, r.city].filter(Boolean).join(" / ") || "-";
      tr.appendChild(el("td", null, geo));
      const isp = [r.asn ? "AS" + r.asn : "", r.as_org].filter(Boolean).join(" ") || "-";
      tr.appendChild(el("td", null, isp));
      tr.appendChild(el("td", null, fmtNum(r.unique_installs)));
      tr.appendChild(el("td", null, fmtNum(r.event_count)));
      tr.appendChild(el("td", null, fmtNum(r.error_count)));
      tr.appendChild(el("td", { className: "mono small" }, shortTime(r.last_seen_at)));
      tbody.appendChild(tr);
    }
  }

  function renderEvents(data) {
    const tbody = $("events-body");
    clearNode(tbody);
    state.eventsTotal = Number(data.total || 0);
    const rows = data.events || [];
    $("ev-summary").textContent = "共 " + fmtNum(state.eventsTotal) + " 条，当前 " + (rows.length ? (state.eventsOffset + 1) + "-" + (state.eventsOffset + rows.length) : "0");
    $("ev-prev").disabled = state.eventsOffset <= 0;
    $("ev-next").disabled = state.eventsOffset + state.eventsLimit >= state.eventsTotal;

    if (rows.length === 0) {
      const tr = el("tr");
      tr.appendChild(el("td", { colspan: 6, className: "muted small" }, "暂无匹配事件"));
      tbody.appendChild(tr);
      return;
    }

    for (const ev of rows) {
      const tr = el("tr");
      tr.appendChild(el("td", { className: "mono small" }, shortTime(ev.received_at)));
      tr.appendChild(el("td", null)).appendChild(el("span", { className: "pill" }, ev.event_name));
      tr.appendChild(el("td", { className: "small" }, [ev.platform, ev.app_version, ev.distribution_channel].filter(Boolean).join(" / ")));
      const loc = [ev.ip, ev.country].filter(Boolean).join(" · ");
      tr.appendChild(el("td", { className: "mono small" }, loc));
      tr.appendChild(el("td", { className: "mono small", title: ev.install_id || "" }, (ev.install_id || "").slice(0, 10) + "…"));
      const detailTd = el("td");
      const btn = el("button", { type: "button", className: "btn secondary small" }, "查看");
      const pre = el("pre", { className: "props-pre hidden" }, JSON.stringify({
        event_id: ev.event_id,
        session_id: ev.session_id,
        occurred_at: ev.occurred_at,
        device_model: ev.device_model,
        os_version: ev.os_version,
        locale: ev.locale,
        timezone: ev.timezone,
        as_org: ev.as_org,
        properties: ev.properties,
      }, null, 2));
      btn.addEventListener("click", () => {
        const hidden = pre.classList.toggle("hidden");
        btn.textContent = hidden ? "查看" : "收起";
      });
      detailTd.appendChild(btn);
      detailTd.appendChild(pre);
      tr.appendChild(detailTd);
      tbody.appendChild(tr);
    }
  }

  async function loadEvents() {
    const params = baseParams();
    params.set("limit", String(state.eventsLimit));
    params.set("offset", String(state.eventsOffset));
    const evName = $("ev-name").value;
    const evIp = $("ev-ip").value.trim();
    const evInstall = $("ev-install").value.trim();
    if (evName) params.set("event_name", evName);
    if (evIp) params.set("ip", evIp);
    if (evInstall) params.set("install_id", evInstall);
    const data = await apiFetch("/v1/admin/telemetry/events?" + params.toString());
    renderEvents(data);
  }

  async function loadAll() {
    if (!state.authenticated) return;
    setError("global-error", "");
    $("status-text").textContent = "加载中…";
    try {
      const params = baseParams();
      const [overview, features, ips] = await Promise.all([
        apiFetch("/v1/admin/telemetry/overview?" + params.toString()),
        apiFetch("/v1/admin/telemetry/features?" + params.toString()),
        apiFetch("/v1/admin/telemetry/ips?" + params.toString()),
      ]);
      renderKpis(overview, features);
      renderTrend(overview.daily_trend || []);
      renderRetention(overview.retention || {});
      renderDistributions(overview.distributions || {});
      renderFeatures(features);
      renderIps(ips);
      await loadEvents();
      $("status-text").textContent = "更新于 " + new Date().toLocaleTimeString("zh-CN");
    } catch (err) {
      setError("global-error", err && err.message ? err.message : String(err));
      $("status-text").textContent = "加载失败";
    }
  }

  $("login-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    setError("login-error", "");
    const password = $("admin-password-input").value.trim();
    if (!password) {
      setError("login-error", "请输入管理密码");
      return;
    }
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
    }
  });

  $("logout-btn").addEventListener("click", async () => {
    await fetch("/v1/admin/telemetry/logout", { method: "POST", credentials: "same-origin" }).catch(() => {});
    showAuth(false);
  });

  $("refresh-btn").addEventListener("click", () => {
    state.eventsOffset = 0;
    loadAll();
  });

  for (const id of ["filter-days", "filter-platform", "filter-channel"]) {
    $(id).addEventListener("change", () => {
      state.eventsOffset = 0;
      loadAll();
    });
  }

  $("ev-apply").addEventListener("click", () => {
    state.eventsOffset = 0;
    loadEvents().catch((err) => setError("global-error", err.message));
  });

  $("ev-reset").addEventListener("click", () => {
    $("ev-name").value = "";
    $("ev-ip").value = "";
    $("ev-install").value = "";
    state.eventsOffset = 0;
    loadEvents().catch((err) => setError("global-error", err.message));
  });

  $("ev-prev").addEventListener("click", () => {
    state.eventsOffset = Math.max(0, state.eventsOffset - state.eventsLimit);
    loadEvents().catch((err) => setError("global-error", err.message));
  });

  $("ev-next").addEventListener("click", () => {
    if (state.eventsOffset + state.eventsLimit < state.eventsTotal) {
      state.eventsOffset += state.eventsLimit;
      loadEvents().catch((err) => setError("global-error", err.message));
    }
  });

  if (state.authenticated) {
    loadAll();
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
