export const DASHBOARD_CSS = `
:root {
  color-scheme: light;
  --bg: #f5f5f7;
  --bg-elevated: rgba(255, 255, 255, 0.78);
  --sidebar-bg: rgba(246, 247, 249, 0.84);
  --surface: #ffffff;
  --surface-subtle: #f7f8fa;
  --surface-muted: #eceef1;
  --surface-hover: #f2f4f7;
  --border: rgba(15, 23, 22, 0.08);
  --border-strong: rgba(15, 23, 22, 0.14);
  --text: #16181d;
  --text-secondary: #4c5560;
  --muted: #6e7781;
  --accent: #0a8475;
  --accent-bright: #10a390;
  --accent-soft: rgba(10, 132, 117, 0.11);
  --accent-ring: rgba(10, 132, 117, 0.28);
  --good: #0d7a5f;
  --good-soft: rgba(13, 122, 95, 0.11);
  --warn: #a15c07;
  --warn-soft: rgba(217, 119, 6, 0.12);
  --bad: #c9342b;
  --bad-soft: rgba(220, 38, 38, 0.1);
  --info: #2563eb;
  --info-soft: rgba(37, 99, 235, 0.1);
  --map-empty: #e9edf0;
  --map-stroke: #ffffff;
  --map-c1: #b8ebe2;
  --map-c2: #75d4c4;
  --map-c3: #2eb49f;
  --map-c4: #108a78;
  --map-c5: #08594e;
  --map-hover-stroke: #0a8475;
  --map-selected-stroke: #16181d;
  --shadow-sm: 0 1px 2px rgba(0, 0, 0, 0.04), 0 0 0 0.5px rgba(0, 0, 0, 0.03);
  --shadow-card: 0 2px 10px rgba(0, 0, 0, 0.035), 0 1px 2px rgba(0, 0, 0, 0.03);
  --shadow-float: 0 14px 36px rgba(15, 23, 22, 0.14), 0 2px 8px rgba(15, 23, 22, 0.06);
  --radius-xl: 20px;
  --radius-lg: 16px;
  --radius-md: 12px;
  --radius-sm: 9px;
  --sidebar-w: 228px;
  --mono: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
}

@media (prefers-color-scheme: dark) {
  :root:not([data-theme="light"]) {
    color-scheme: dark;
    --bg: #0c100f;
    --bg-elevated: rgba(20, 25, 24, 0.78);
    --sidebar-bg: rgba(16, 20, 19, 0.86);
    --surface: #151a19;
    --surface-subtle: #1b2220;
    --surface-muted: #222b28;
    --surface-hover: #1f2725;
    --border: rgba(255, 255, 255, 0.085);
    --border-strong: rgba(255, 255, 255, 0.16);
    --text: #eef3f2;
    --text-secondary: #bcc8c5;
    --muted: #8b9a96;
    --accent: #38d9c0;
    --accent-bright: #28bfa8;
    --accent-soft: rgba(56, 217, 192, 0.14);
    --accent-ring: rgba(56, 217, 192, 0.32);
    --good: #4ade9f;
    --good-soft: rgba(74, 222, 159, 0.14);
    --warn: #fbbf24;
    --warn-soft: rgba(251, 191, 36, 0.14);
    --bad: #ff8780;
    --bad-soft: rgba(255, 135, 128, 0.15);
    --info: #7ab3ff;
    --info-soft: rgba(122, 179, 255, 0.15);
    --map-empty: #222a28;
    --map-stroke: #121716;
    --map-c1: #164e46;
    --map-c2: #197466;
    --map-c3: #1fa08c;
    --map-c4: #2cc7b0;
    --map-c5: #6ee7d4;
    --map-hover-stroke: #eef3f2;
    --map-selected-stroke: #ffffff;
    --shadow-sm: 0 1px 2px rgba(0, 0, 0, 0.35);
    --shadow-card: 0 4px 18px rgba(0, 0, 0, 0.25);
    --shadow-float: 0 18px 46px rgba(0, 0, 0, 0.52);
  }
}

html[data-theme="dark"] {
  color-scheme: dark;
  --bg: #0c100f;
  --bg-elevated: rgba(20, 25, 24, 0.78);
  --sidebar-bg: rgba(16, 20, 19, 0.86);
  --surface: #151a19;
  --surface-subtle: #1b2220;
  --surface-muted: #222b28;
  --surface-hover: #1f2725;
  --border: rgba(255, 255, 255, 0.085);
  --border-strong: rgba(255, 255, 255, 0.16);
  --text: #eef3f2;
  --text-secondary: #bcc8c5;
  --muted: #8b9a96;
  --accent: #38d9c0;
  --accent-bright: #28bfa8;
  --accent-soft: rgba(56, 217, 192, 0.14);
  --accent-ring: rgba(56, 217, 192, 0.32);
  --good: #4ade9f;
  --good-soft: rgba(74, 222, 159, 0.14);
  --warn: #fbbf24;
  --warn-soft: rgba(251, 191, 36, 0.14);
  --bad: #ff8780;
  --bad-soft: rgba(255, 135, 128, 0.15);
  --info: #7ab3ff;
  --info-soft: rgba(122, 179, 255, 0.15);
  --map-empty: #222a28;
  --map-stroke: #121716;
  --map-c1: #164e46;
  --map-c2: #197466;
  --map-c3: #1fa08c;
  --map-c4: #2cc7b0;
  --map-c5: #6ee7d4;
  --map-hover-stroke: #eef3f2;
  --map-selected-stroke: #ffffff;
  --shadow-sm: 0 1px 2px rgba(0, 0, 0, 0.35);
  --shadow-card: 0 4px 18px rgba(0, 0, 0, 0.25);
  --shadow-float: 0 18px 46px rgba(0, 0, 0, 0.52);
}

* { box-sizing: border-box; }
html { min-width: 320px; background: var(--bg); }
body {
  margin: 0;
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "SF Pro Display", "PingFang SC", "Hiragino Sans GB", sans-serif;
  background: var(--bg);
  color: var(--text);
  font-size: 14px;
  line-height: 1.5;
  -webkit-font-smoothing: antialiased;
}
button, input, select { font: inherit; color: inherit; }
button { cursor: pointer; }
button:disabled { cursor: not-allowed; opacity: 0.45; }
:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
h1, h2, h3, h4, p { margin-top: 0; }
.hidden { display: none !important; }
.mono { font-family: var(--mono); font-variant-numeric: tabular-nums; }
.num { font-variant-numeric: tabular-nums; }
.muted { color: var(--muted); }
.small { font-size: 12px; }
.text-bad { color: var(--bad); font-weight: 600; }
.text-good { color: var(--good); font-weight: 600; }
.text-warn { color: var(--warn); font-weight: 600; }

/* Surfaces & Controls */
.card {
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: var(--radius-lg);
  box-shadow: var(--shadow-card);
}
.btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 6px;
  min-height: 34px;
  border: 1px solid transparent;
  border-radius: var(--radius-sm);
  padding: 6px 14px;
  background: var(--accent);
  color: #ffffff;
  font-size: 13px;
  font-weight: 600;
  white-space: nowrap;
  transition: transform 0.12s ease, opacity 0.12s ease, background 0.12s ease;
}
html[data-theme="dark"] .btn:not(.secondary):not(.ghost) { color: #051613; }
@media (prefers-color-scheme: dark) {
  :root:not([data-theme="light"]) .btn:not(.secondary):not(.ghost) { color: #051613; }
}
.btn:hover:not(:disabled) { opacity: 0.92; }
.btn:active:not(:disabled) { transform: scale(0.985); }
.btn.secondary {
  background: var(--surface);
  color: var(--text);
  border-color: var(--border-strong);
  box-shadow: var(--shadow-sm);
}
.btn.secondary:hover:not(:disabled) { background: var(--surface-subtle); }
.btn.ghost {
  background: transparent;
  color: var(--muted);
  border-color: transparent;
}
.btn.ghost:hover:not(:disabled) { background: var(--surface-muted); color: var(--text); }
.btn.small { min-height: 30px; padding: 4px 10px; font-size: 12px; border-radius: 8px; }
.btn.icon-only { width: 32px; min-height: 32px; padding: 0; border-radius: 999px; }

.link-btn {
  background: none;
  border: 0;
  padding: 3px 0;
  display: inline-flex;
  align-items: center;
  gap: 4px;
  color: var(--accent);
  font-weight: 600;
  text-align: left;
}
.link-btn:hover { text-decoration: underline; }

select, input[type="text"], input[type="password"] {
  min-height: 34px;
  background: var(--surface);
  border: 1px solid var(--border-strong);
  border-radius: var(--radius-sm);
  padding: 5px 11px;
  font-size: 13px;
  box-shadow: var(--shadow-sm);
}
select { padding-right: 26px; }
input::placeholder { color: var(--muted); opacity: 0.85; }

.segmented {
  display: inline-flex;
  padding: 3px;
  background: var(--surface-muted);
  border-radius: 10px;
  gap: 2px;
  flex-wrap: wrap;
}
.segmented button {
  min-height: 28px;
  padding: 3px 10px;
  border: 0;
  border-radius: 7px;
  background: transparent;
  color: var(--muted);
  font-size: 12px;
  font-weight: 600;
  transition: background 0.14s ease, color 0.14s ease, box-shadow 0.14s ease;
}
.segmented button:hover:not(.active) { color: var(--text); }
.segmented button.active {
  background: var(--surface);
  color: var(--text);
  box-shadow: 0 1px 3px rgba(0, 0, 0, 0.1);
}

/* Login */
.login-shell {
  min-height: 100vh;
  display: grid;
  place-items: center;
  padding: 24px;
  background:
    radial-gradient(640px circle at 20% 10%, var(--accent-soft), transparent 60%),
    radial-gradient(520px circle at 85% 90%, rgba(37, 99, 235, 0.07), transparent 65%),
    var(--bg);
}
.login-card {
  width: 100%;
  max-width: 400px;
  padding: 34px 32px;
  border-radius: var(--radius-xl);
  box-shadow: var(--shadow-float);
}
.login-card h1 { font-size: 23px; font-weight: 700; margin-bottom: 5px; letter-spacing: -0.02em; }
.field-label { display: block; margin: 22px 0 7px; font-size: 13px; font-weight: 600; color: var(--text-secondary); }
.login-input { width: 100%; min-height: 40px; }
.login-submit { width: 100%; margin-top: 14px; min-height: 40px; border-radius: 10px; }
.error-banner {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  padding: 11px 14px;
  border: 1px solid rgba(220, 38, 38, 0.25);
  border-radius: var(--radius-md);
  background: var(--bad-soft);
  color: var(--bad);
  font-size: 13px;
}
.login-card .error-banner { margin-top: 14px; }

/* App Shell: Sidebar + Main Workspace */
.app-shell {
  min-height: 100vh;
  display: grid;
  grid-template-columns: var(--sidebar-w) minmax(0, 1fr);
}
.sidebar {
  position: sticky;
  top: 0;
  height: 100vh;
  display: flex;
  flex-direction: column;
  padding: 18px 14px;
  background: var(--sidebar-bg);
  border-right: 1px solid var(--border);
  backdrop-filter: saturate(180%) blur(20px);
  -webkit-backdrop-filter: saturate(180%) blur(20px);
  z-index: 25;
}
.brand {
  display: flex;
  align-items: center;
  padding: 6px 11px 18px;
}
.brand-title { font-size: 16px; font-weight: 700; letter-spacing: -0.015em; line-height: 1.2; }
.brand-sub { font-size: 11.5px; color: var(--muted); margin-top: 2px; display: flex; align-items: center; gap: 5px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.live-dot { width: 7px; height: 7px; border-radius: 50%; background: var(--good); flex: none; }

.nav-list {
  display: flex;
  flex-direction: column;
  gap: 3px;
  flex: 1;
}
.nav-tab {
  width: 100%;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  min-height: 38px;
  padding: 7px 11px;
  border: 0;
  border-radius: 10px;
  background: transparent;
  color: var(--text-secondary);
  font-size: 13.5px;
  font-weight: 550;
  text-align: left;
  white-space: nowrap;
  transition: background 0.12s ease, color 0.12s ease;
}
.nav-tab-inner { display: inline-flex; align-items: center; gap: 9px; min-width: 0; }
.nav-ico { width: 17px; height: 17px; flex: none; opacity: 0.78; }
.nav-tab:hover { background: var(--surface-muted); color: var(--text); }
.nav-tab[aria-selected="true"] {
  background: var(--surface);
  color: var(--accent);
  font-weight: 650;
  box-shadow: var(--shadow-sm);
}
.nav-tab[aria-selected="true"] .nav-ico { opacity: 1; }
.nav-badge {
  display: inline-flex;
  min-width: 19px;
  height: 19px;
  padding: 0 6px;
  align-items: center;
  justify-content: center;
  border-radius: 999px;
  font-size: 11px;
  font-weight: 700;
  background: var(--warn-soft);
  color: var(--warn);
}

.sidebar-foot {
  margin-top: auto;
  padding-top: 14px;
  border-top: 1px solid var(--border);
  display: flex;
  flex-direction: column;
  gap: 10px;
}
.theme-switch { width: 100%; display: grid; grid-template-columns: repeat(3, 1fr); }
.theme-switch button { padding: 3px 4px; font-size: 11.5px; }
.sidebar-logout { width: 100%; justify-content: flex-start; padding: 6px 10px; font-size: 13px; }

.main-area {
  min-width: 0;
  display: flex;
  flex-direction: column;
}
.topbar {
  position: sticky;
  top: 0;
  z-index: 20;
  background: var(--bg-elevated);
  border-bottom: 1px solid var(--border);
  backdrop-filter: saturate(180%) blur(20px);
  -webkit-backdrop-filter: saturate(180%) blur(20px);
}
.topbar-inner {
  max-width: 1320px;
  margin: 0 auto;
  padding: 12px 26px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  flex-wrap: wrap;
}
.filter-bar {
  display: flex;
  align-items: center;
  gap: 8px;
  flex-wrap: wrap;
}
.filter-item {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-size: 12px;
  color: var(--muted);
}
.filter-item select {
  min-height: 32px;
  padding: 3px 26px 3px 9px;
  font-size: 12.5px;
  color: var(--text);
  border-radius: 8px;
}
.top-right {
  display: flex;
  align-items: center;
  gap: 8px;
  margin-left: auto;
}
.filter-note {
  font-size: 11.5px;
  color: var(--muted);
}

.wrap {
  max-width: 1320px;
  width: 100%;
  margin: 0 auto;
  padding: 22px 26px 56px;
}
.view-panel { display: none; }
.view-panel.active { display: block; animation: fadeIn 0.16s ease; }
@keyframes fadeIn {
  from { opacity: 0.45; transform: translateY(3px); }
  to { opacity: 1; transform: translateY(0); }
}
.view-stack { display: flex; flex-direction: column; gap: 18px; }
#app-view.is-loading .view-panel.active { opacity: 0.62; transition: opacity 0.15s ease; }

.page-head {
  display: flex;
  align-items: flex-end;
  justify-content: space-between;
  gap: 16px;
  flex-wrap: wrap;
}
.page-head h1 { font-size: 22px; font-weight: 700; letter-spacing: -0.025em; margin: 0 0 3px; }
.page-head p { margin: 0; font-size: 13px; color: var(--muted); }

/* Overview: Health banner & core cards */
.health-banner {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 18px;
  padding: 18px 22px;
  border-radius: var(--radius-lg);
  border: 1px solid var(--border);
  background: var(--surface);
  box-shadow: var(--shadow-card);
  position: relative;
  overflow: hidden;
}
.health-banner::before {
  content: "";
  position: absolute;
  left: 0;
  top: 0;
  bottom: 0;
  width: 4px;
  background: var(--info);
}
.health-banner.good { background: linear-gradient(95deg, var(--good-soft), var(--surface) 48%); }
.health-banner.good::before { background: var(--good); }
.health-banner.warn { background: linear-gradient(95deg, var(--warn-soft), var(--surface) 48%); }
.health-banner.warn::before { background: var(--warn); }
.health-banner.bad { background: linear-gradient(95deg, var(--bad-soft), var(--surface) 48%); }
.health-banner.bad::before { background: var(--bad); }
.health-copy h2 { font-size: 17px; font-weight: 700; margin: 0 0 3px; letter-spacing: -0.015em; }
.health-copy p { margin: 0; font-size: 13px; color: var(--muted); }

.health-grid { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 14px; }
.health-card {
  padding: 16px 18px;
  display: flex;
  flex-direction: column;
  gap: 9px;
  text-align: left;
  border: 1px solid var(--border);
  border-radius: var(--radius-lg);
  background: var(--surface);
  box-shadow: var(--shadow-card);
  transition: transform 0.14s ease, border-color 0.14s ease;
}
.health-card:hover { transform: translateY(-1px); border-color: var(--border-strong); }
.health-card-head { display: flex; align-items: center; justify-content: space-between; gap: 8px; font-weight: 600; font-size: 13px; }
.status-tag {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  padding: 2px 8px;
  border-radius: 999px;
  font-size: 11px;
  font-weight: 650;
  white-space: nowrap;
  background: var(--surface-muted);
  color: var(--muted);
}
.status-tag::before { content: ""; width: 6px; height: 6px; border-radius: 50%; background: currentColor; }
.status-tag.ok { background: var(--good-soft); color: var(--good); }
.status-tag.warn, .status-tag.insufficient { background: var(--warn-soft); color: var(--warn); }
.status-tag.bad { background: var(--bad-soft); color: var(--bad); }
.health-value { display: flex; align-items: baseline; gap: 7px; }
.health-value .big { font-size: 28px; font-weight: 720; letter-spacing: -0.03em; line-height: 1.1; font-variant-numeric: tabular-nums; }
.health-value .unit { font-size: 12px; color: var(--muted); }
.meter { height: 6px; border-radius: 999px; background: var(--surface-muted); overflow: hidden; }
.meter-fill { height: 100%; border-radius: 999px; background: var(--accent-bright); }
.meter-fill.good { background: var(--good); }
.meter-fill.warn { background: #d97706; }
.meter-fill.bad { background: var(--bad); }
.meter-fill.insufficient { background: var(--border-strong); }
.health-foot { font-size: 12px; color: var(--muted); }

/* KPI cards with Sparkline & Delta */
.kpi-grid { display: grid; grid-template-columns: repeat(5, minmax(0, 1fr)); gap: 12px; }
.kpi-card {
  padding: 15px 16px 12px;
  display: flex;
  flex-direction: column;
  gap: 6px;
}
.kpi-top { display: flex; align-items: center; justify-content: space-between; gap: 6px; }
.kpi-label { font-size: 12px; color: var(--muted); font-weight: 550; }
.delta-badge {
  display: inline-flex;
  align-items: center;
  padding: 1px 6px;
  border-radius: 999px;
  font-size: 10.5px;
  font-weight: 650;
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
  background: var(--surface-muted);
  color: var(--muted);
}
.delta-badge.up { background: var(--good-soft); color: var(--good); }
.delta-badge.down { background: var(--bad-soft); color: var(--bad); }
.delta-badge.up-bad { background: var(--bad-soft); color: var(--bad); }
.delta-badge.down-good { background: var(--good-soft); color: var(--good); }
.kpi-val-row { display: flex; align-items: baseline; justify-content: space-between; gap: 8px; }
.kpi-value { font-size: 24px; font-weight: 720; letter-spacing: -0.025em; font-variant-numeric: tabular-nums; line-height: 1.15; }
.kpi-sub { font-size: 11.5px; color: var(--muted); }
.sparkline-box { height: 28px; width: 100%; margin-top: 2px; }
.sparkline-box svg { width: 100%; height: 28px; display: block; }

/* Panels & charts */
.panel-pad { padding: 20px 22px; }
.section-head { display: flex; align-items: flex-start; justify-content: space-between; gap: 12px; margin-bottom: 14px; flex-wrap: wrap; }
.section-head h2, .section-head h3 { margin: 0; font-size: 16px; font-weight: 700; letter-spacing: -0.015em; }
.section-desc { font-size: 12px; color: var(--muted); margin: 3px 0 0; }
.two-col { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 16px; }
.overview-bottom { display: grid; grid-template-columns: 1.1fr 1fr; gap: 16px; }

.trend-controls { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
.toggle-chip {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  min-height: 30px;
  padding: 4px 10px;
  border-radius: 999px;
  border: 1px solid var(--border-strong);
  background: var(--surface);
  color: var(--text-secondary);
  font-size: 12px;
  font-weight: 600;
}
.toggle-chip.active {
  background: var(--bad-soft);
  border-color: rgba(201, 52, 43, 0.35);
  color: var(--bad);
}
.trend-kpis { display: flex; gap: 20px; margin: 2px 0 8px; font-size: 12px; color: var(--muted); flex-wrap: wrap; }
.trend-kpis strong { color: var(--text); font-size: 13.5px; margin-left: 4px; font-variant-numeric: tabular-nums; }
.trend-readout { font-size: 12px; color: var(--muted); min-height: 20px; margin-bottom: 4px; }
.trend-readout strong { color: var(--text); }
.chart-host { width: 100%; position: relative; }
.chart-host svg { width: 100%; height: auto; display: block; overflow: visible; touch-action: pan-y; }
.chart-tip {
  position: absolute;
  top: 8px;
  z-index: 5;
  padding: 8px 11px;
  border-radius: 10px;
  border: 1px solid var(--border-strong);
  background: var(--surface);
  box-shadow: var(--shadow-float);
  pointer-events: none;
  white-space: nowrap;
  font-size: 12px;
}
.chart-tip .tip-day { color: var(--muted); font-size: 11px; margin-bottom: 2px; }
.chart-tip .tip-val { font-weight: 650; }
.data-details { margin-top: 12px; border-top: 1px solid var(--border); padding-top: 10px; font-size: 12px; color: var(--muted); }
.data-details summary { cursor: pointer; width: fit-content; font-weight: 550; }

/* Bars & issues */
.bar-list { display: flex; flex-direction: column; gap: 10px; }
.bar-row { display: grid; grid-template-columns: minmax(76px, 1.05fr) minmax(52px, 1.15fr) auto; gap: 10px; align-items: center; font-size: 13px; }
.bar-key { overflow-wrap: anywhere; min-width: 0; }
.bar-track { height: 7px; border-radius: 999px; background: var(--surface-muted); overflow: hidden; }
.bar-fill { height: 100%; border-radius: 999px; background: var(--accent-bright); transition: width 0.2s ease; }
.bar-fill.bad { background: var(--bad); }
.bar-fill.warn { background: #d97706; }
.bar-fill.good { background: var(--good); }
.bar-fill.insufficient { background: var(--border-strong); }
.bar-val { font-variant-numeric: tabular-nums; color: var(--muted); font-size: 12px; min-width: 56px; text-align: right; white-space: nowrap; }

.issue-list { display: flex; flex-direction: column; gap: 8px; }
.issue-row {
  display: flex;
  width: 100%;
  justify-content: space-between;
  align-items: center;
  gap: 10px;
  padding: 11px 13px;
  border-radius: var(--radius-md);
  background: var(--surface-subtle);
  border: 1px solid transparent;
  color: inherit;
  font-size: 13px;
  text-align: left;
  transition: border-color 0.12s ease, background 0.12s ease;
}
.issue-row:hover { border-color: var(--border-strong); background: var(--surface-hover); }
.issue-row-detail { font-size: 12px; color: var(--muted); margin-top: 2px; }

/* Donut charts */
.donut-wrap { display: flex; align-items: center; gap: 18px; flex-wrap: wrap; }
.donut-svg-box { width: 128px; height: 128px; flex: none; position: relative; }
.donut-svg-box svg { width: 128px; height: 128px; display: block; }
.donut-center {
  position: absolute;
  inset: 0;
  display: grid;
  place-items: center;
  text-align: center;
  pointer-events: none;
}
.donut-center strong { display: block; font-size: 19px; font-weight: 720; line-height: 1.1; font-variant-numeric: tabular-nums; }
.donut-center span { display: block; font-size: 10.5px; color: var(--muted); }
.donut-legend { flex: 1; min-width: 140px; display: flex; flex-direction: column; gap: 7px; }
.legend-item { display: flex; align-items: center; justify-content: space-between; gap: 8px; font-size: 12.5px; }
.legend-left { display: inline-flex; align-items: center; gap: 7px; min-width: 0; color: var(--text-secondary); }
.legend-dot { width: 9px; height: 9px; border-radius: 3px; flex: none; }
.legend-right { font-variant-numeric: tabular-nums; font-weight: 600; white-space: nowrap; }

/* Releases & Cohort Heatmap */
.retention-cards { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 14px; }
.ret-card { padding: 16px 18px; }
.ret-card-head { display: flex; justify-content: space-between; align-items: baseline; margin-bottom: 8px; }
.ret-card-val { font-size: 26px; font-weight: 720; font-variant-numeric: tabular-nums; }
.cohort-table th, .cohort-table td { text-align: center; padding: 9px 10px; }
.cohort-table th:first-child, .cohort-table td:first-child { text-align: left; }
.cohort-cell {
  border-radius: 8px;
  padding: 6px 8px;
  font-variant-numeric: tabular-nums;
  font-size: 12px;
  font-weight: 600;
  min-width: 68px;
  display: inline-block;
}
.cohort-cell.empty { color: var(--muted); font-weight: 400; background: transparent; }
.cohort-cell small { display: block; font-size: 10px; font-weight: 400; opacity: 0.78; }
.chart-legend { display: flex; flex-wrap: wrap; gap: 12px; margin-top: 10px; font-size: 12px; color: var(--muted); }
.chart-legend-item { display: inline-flex; align-items: center; gap: 5px; }

/* Stability master-detail */
.summary-chips { display: flex; gap: 8px; flex-wrap: wrap; }
.chip-stat {
  padding: 5px 11px;
  border-radius: 999px;
  background: var(--surface);
  border: 1px solid var(--border);
  font-size: 12px;
  color: var(--muted);
  box-shadow: var(--shadow-sm);
}
.chip-stat strong { color: var(--text); margin-right: 4px; }
.stability-layout { display: grid; grid-template-columns: 260px minmax(0, 1fr); gap: 16px; align-items: start; }
.feature-rail { padding: 8px; position: sticky; top: 72px; }
.feature-item {
  width: 100%;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  border: 0;
  background: transparent;
  padding: 10px 11px;
  border-radius: 11px;
  text-align: left;
  min-height: 50px;
}
.feature-item:hover { background: var(--surface-subtle); }
.feature-item.active { background: var(--accent-soft); }
.feature-item-left { display: flex; gap: 9px; min-width: 0; }
.feature-item-title { font-weight: 600; font-size: 13px; }
.feature-item-sub { font-size: 11px; color: var(--muted); margin-top: 1px; }
.dot { width: 8px; height: 8px; border-radius: 50%; display: inline-block; flex: none; margin-top: 5px; background: var(--muted); }
.dot.ok { background: var(--good); }
.dot.warn, .dot.insufficient { background: #d97706; }
.dot.bad { background: var(--bad); }
.feature-detail { padding: 22px; min-height: 440px; }
.detail-hero { display: flex; align-items: flex-start; justify-content: space-between; gap: 16px; padding-bottom: 16px; border-bottom: 1px solid var(--border); }
.detail-hero h2 { font-size: 19px; margin: 0 0 3px; }
.stat-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(126px, 1fr)); gap: 10px; margin: 16px 0; grid-column: 1 / -1; }
.stat-box { background: var(--surface-subtle); border: 1px solid var(--border); border-radius: var(--radius-md); padding: 12px 14px; }
.stat-box .lbl { font-size: 12px; color: var(--muted); }
.stat-box .val { font-size: 22px; font-weight: 720; margin-top: 2px; font-variant-numeric: tabular-nums; }
.detail-grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 18px; }
.subsection { min-width: 0; }
.subsection h3 { font-size: 13px; font-weight: 650; margin: 0 0 10px; }
.detail-full { grid-column: 1 / -1; }

/* China Geo Heatmap */
.geo-layout {
  display: grid;
  grid-template-columns: minmax(0, 1.45fr) minmax(290px, 1fr);
  gap: 20px;
  align-items: start;
}
.map-stage {
  position: relative;
  border-radius: var(--radius-md);
  background: var(--surface-subtle);
  border: 1px solid var(--border);
  padding: 12px;
}
.map-stage svg {
  width: 100%;
  height: auto;
  display: block;
  user-select: none;
}
.china-province {
  stroke: var(--map-stroke);
  stroke-width: 0.9;
  stroke-linejoin: round;
  cursor: pointer;
  transition: fill 0.16s ease, stroke 0.12s ease, stroke-width 0.12s ease;
}
.china-province:hover {
  stroke: var(--map-hover-stroke);
  stroke-width: 1.8;
}
.china-province.selected {
  stroke: var(--map-selected-stroke);
  stroke-width: 2.2;
}
.map-marker {
  cursor: pointer;
  stroke: var(--map-stroke);
  stroke-width: 1.2;
  transition: r 0.12s ease, stroke-width 0.12s ease;
}
.map-marker:hover, .map-marker.selected {
  stroke: var(--map-selected-stroke);
  stroke-width: 2;
}
.map-inset-box {
  fill: var(--surface);
  stroke: var(--border-strong);
  stroke-width: 1;
}
.map-inset-land {
  fill: var(--map-empty);
  stroke: var(--map-stroke);
  stroke-width: 0.5;
  pointer-events: none;
}
.map-inset-dash {
  fill: none;
  stroke: var(--text-secondary);
  stroke-width: 1.25;
  stroke-linecap: round;
  opacity: 0.72;
  pointer-events: none;
}
.map-inset-label {
  fill: var(--muted);
  font-size: 9.5px;
  font-weight: 600;
  pointer-events: none;
}
.map-tooltip {
  position: absolute;
  z-index: 8;
  padding: 8px 11px;
  border-radius: 10px;
  border: 1px solid var(--border-strong);
  background: var(--surface);
  box-shadow: var(--shadow-float);
  pointer-events: none;
  font-size: 12px;
  min-width: 120px;
}
.map-tooltip strong { display: block; font-size: 12.5px; margin-bottom: 2px; }
.map-legend {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  margin-top: 10px;
  flex-wrap: wrap;
  font-size: 11.5px;
  color: var(--muted);
}
.map-scale { display: inline-flex; align-items: center; gap: 4px; }
.map-swatch { width: 16px; height: 9px; border-radius: 3px; border: 1px solid var(--border); }

.quick-regions {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
  margin-top: 12px;
}
.region-pill {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  min-height: 28px;
  padding: 3px 9px;
  border-radius: 999px;
  border: 1px solid var(--border);
  background: var(--surface);
  font-size: 12px;
  color: var(--text-secondary);
  transition: background 0.12s ease, border-color 0.12s ease;
}
.region-pill:hover { border-color: var(--border-strong); background: var(--surface-hover); }
.region-pill.active {
  background: var(--accent-soft);
  border-color: var(--accent);
  color: var(--accent);
  font-weight: 650;
}
.region-pill-count {
  font-size: 11px;
  font-variant-numeric: tabular-nums;
  color: var(--muted);
}
.region-pill.active .region-pill-count { color: var(--accent); }

.geo-side {
  display: flex;
  flex-direction: column;
  gap: 16px;
  min-width: 0;
}
.geo-side-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  padding-bottom: 10px;
  border-bottom: 1px solid var(--border);
}
.geo-summary-nums {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 8px;
}
.geo-mini-stat {
  background: var(--surface-subtle);
  border: 1px solid var(--border);
  border-radius: 10px;
  padding: 9px 10px;
}
.geo-mini-stat span { display: block; font-size: 11px; color: var(--muted); }
.geo-mini-stat strong { display: block; font-size: 16px; font-weight: 720; font-variant-numeric: tabular-nums; margin-top: 2px; }
.geo-rank-btn {
  display: grid;
  grid-template-columns: minmax(0, 1fr) minmax(44px, 0.9fr) auto;
  gap: 8px;
  align-items: center;
  width: 100%;
  border: 0;
  background: transparent;
  padding: 5px 6px;
  border-radius: 8px;
  text-align: left;
  font-size: 12.5px;
}
.geo-rank-btn:hover { background: var(--surface-subtle); }
.geo-rank-btn.active { background: var(--accent-soft); }

/* Ecosystem & Distributions */
.eco-grid { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 16px; }
.dist-list { display: flex; flex-direction: column; margin-top: 8px; }
.dist-row {
  display: grid;
  grid-template-columns: minmax(110px, 1.1fr) minmax(60px, 2fr) minmax(88px, auto);
  gap: 12px;
  align-items: center;
  padding: 10px 0;
  border-bottom: 1px solid var(--border);
}
.dist-row:last-child { border-bottom: 0; }
.dist-name { overflow-wrap: anywhere; font-size: 13px; }
.dist-count { text-align: right; font-variant-numeric: tabular-nums; font-size: 13px; white-space: nowrap; }
.dist-count span { color: var(--muted); font-size: 12px; margin-left: 6px; }

/* Tables & Inspect */
.toolbar {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 8px;
  padding: 14px 18px;
  border-bottom: 1px solid var(--border);
}
.active-filters { display: flex; flex-wrap: wrap; gap: 6px; padding: 0 18px; }
.active-filters:not(:empty) { padding-top: 10px; }
.filter-chip {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  background: var(--accent-soft);
  color: var(--accent);
  border-radius: 999px;
  padding: 3px 9px;
  font-size: 12px;
  font-weight: 600;
}
.filter-chip button { border: 0; padding: 0 2px; background: none; color: inherit; font-size: 14px; line-height: 1; }
.table-meta { margin-left: auto; font-size: 12px; color: var(--muted); }
.table-scroll { overflow-x: auto; width: 100%; }
table { width: 100%; border-collapse: collapse; font-size: 13px; }
th, td { padding: 11px 14px; text-align: left; border-bottom: 1px solid var(--border); vertical-align: middle; }
th {
  font-size: 11.5px;
  font-weight: 600;
  color: var(--muted);
  background: var(--surface-subtle);
  white-space: nowrap;
}
tbody tr:last-child td { border-bottom: 0; }
tbody tr.clickable { cursor: pointer; transition: background 0.1s ease; }
tbody tr.clickable:hover td { background: var(--surface-hover); }
td.num, th.num { text-align: right; font-variant-numeric: tabular-nums; }
.pill {
  display: inline-flex;
  align-items: center;
  padding: 2px 8px;
  border-radius: 7px;
  font-size: 11.5px;
  font-weight: 650;
  background: var(--accent-soft);
  color: var(--accent);
  white-space: nowrap;
}
.pill.bad { background: var(--bad-soft); color: var(--bad); }
.pill.good { background: var(--good-soft); color: var(--good); }
.pill.warn { background: var(--warn-soft); color: var(--warn); }
.pill.neutral { background: var(--surface-muted); color: var(--text-secondary); }
.pager {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  padding: 12px 18px;
  font-size: 12px;
  color: var(--muted);
  border-top: 1px solid var(--border);
  flex-wrap: wrap;
}
.pager-btns { display: flex; gap: 8px; }
.skeleton { padding: 28px; color: var(--muted); text-align: center; font-size: 13px; }
.empty-state {
  padding: 28px 18px;
  text-align: center;
  color: var(--muted);
  background: var(--surface-subtle);
  border-radius: var(--radius-md);
  font-size: 13px;
}
.empty-state strong { display: block; color: var(--text); font-size: 14px; margin-bottom: 4px; }
.empty-inline { font-size: 12px; color: var(--muted); padding: 6px 0; }

/* Inspector Drawer */
.drawer-backdrop {
  position: fixed;
  inset: 0;
  z-index: 40;
  background: rgba(10, 14, 13, 0.34);
  backdrop-filter: blur(2px);
  -webkit-backdrop-filter: blur(2px);
  opacity: 0;
  pointer-events: none;
  transition: opacity 0.18s ease;
}
.drawer-backdrop.open { opacity: 1; pointer-events: auto; }
.inspector-drawer {
  position: fixed;
  top: 10px;
  right: 10px;
  bottom: 10px;
  z-index: 50;
  width: min(560px, calc(100vw - 20px));
  display: flex;
  flex-direction: column;
  background: var(--surface);
  border: 1px solid var(--border-strong);
  border-radius: var(--radius-xl);
  box-shadow: var(--shadow-float);
  transform: translateX(calc(100% + 24px));
  transition: transform 0.22s cubic-bezier(0.22, 1, 0.36, 1);
  overflow: hidden;
}
.inspector-drawer.open { transform: translateX(0); }
.drawer-head {
  padding: 18px 20px;
  border-bottom: 1px solid var(--border);
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 12px;
  background: var(--surface-subtle);
}
.drawer-head h3 { font-size: 16px; font-weight: 700; margin: 0 0 2px; }
.drawer-sub { font-size: 12px; color: var(--muted); overflow-wrap: anywhere; }
.drawer-body {
  flex: 1;
  overflow-y: auto;
  padding: 18px 20px 26px;
  display: flex;
  flex-direction: column;
  gap: 16px;
}
.drawer-actions { display: flex; flex-wrap: wrap; gap: 8px; }
.kv-grid {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 10px 14px;
}
.kv-card {
  background: var(--surface-subtle);
  border: 1px solid var(--border);
  border-radius: 10px;
  padding: 9px 11px;
  min-width: 0;
}
.kv-card .kv-key { display: block; font-size: 11px; color: var(--muted); margin-bottom: 2px; }
.kv-card .kv-val { display: block; font-size: 12.5px; font-weight: 550; overflow-wrap: anywhere; }
.props-pre {
  margin: 8px 0 0;
  padding: 12px;
  border-radius: 10px;
  background: var(--surface-muted);
  font-family: var(--mono);
  font-size: 11.5px;
  white-space: pre-wrap;
  word-break: break-word;
  max-height: 280px;
  overflow: auto;
}
.session-group {
  border: 1px solid var(--border);
  border-radius: var(--radius-md);
  overflow: hidden;
}
.session-head {
  padding: 8px 12px;
  background: var(--surface-subtle);
  border-bottom: 1px solid var(--border);
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  font-size: 12px;
}
.session-ev-list { display: flex; flex-direction: column; }
.session-ev-item {
  width: 100%;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  padding: 9px 12px;
  border: 0;
  border-bottom: 1px solid var(--border);
  background: transparent;
  text-align: left;
  font-size: 12.5px;
}
.session-ev-item:last-child { border-bottom: 0; }
.session-ev-item:hover { background: var(--surface-hover); }

/* Responsive */
@media (max-width: 1140px) {
  .kpi-grid { grid-template-columns: repeat(3, minmax(0, 1fr)); }
  .health-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
  .eco-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
  .geo-layout { grid-template-columns: 1fr; }
  .overview-bottom, .two-col { grid-template-columns: 1fr; }
}

@media (max-width: 920px) {
  .app-shell { grid-template-columns: 1fr; }
  .sidebar {
    position: sticky;
    top: 0;
    height: auto;
    flex-direction: row;
    flex-wrap: wrap;
    align-items: center;
    padding: 10px 12px 8px;
    border-right: 0;
    border-bottom: 1px solid var(--border);
    gap: 8px 10px;
  }
  .brand { padding: 0; flex: none; }
  .brand-sub { display: none; }
  .nav-list { order: 3; width: 100%; flex-direction: row; flex: none; gap: 4px; overflow-x: auto; padding-bottom: 2px; }
  .nav-tab { width: auto; min-height: 32px; padding: 4px 10px; font-size: 12.5px; }
  .nav-ico { display: none; }
  .sidebar-foot {
    order: 2;
    margin-top: 0;
    margin-left: auto;
    padding-top: 0;
    border-top: 0;
    flex-direction: row;
    align-items: center;
    gap: 6px;
    flex: none;
  }
  .theme-switch { width: auto; display: inline-flex; }
  .sidebar-logout { width: auto; }
  .topbar { position: static; }
  .topbar-inner { padding: 10px 14px; }
  .wrap { padding: 14px 12px 44px; }
  .stability-layout { grid-template-columns: 1fr; }
  .feature-rail { position: static; display: flex; overflow-x: auto; gap: 6px; padding: 6px; }
  .feature-item { width: auto; min-width: 142px; flex: 1 0 auto; }
}

@media (max-width: 640px) {
  .kpi-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
  .health-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 9px; }
  .health-card { padding: 13px; }
  .health-card-head { flex-direction: column; align-items: flex-start; gap: 4px; }
  .health-value { flex-direction: column; align-items: flex-start; gap: 2px; }
  .health-value .big { font-size: 24px; }
  .eco-grid, .retention-cards, .detail-grid, .kv-grid { grid-template-columns: 1fr; }
  .filter-item span { display: none; }
  .filter-note { display: none; }
  .col-optional { display: none; }
  .dist-row { grid-template-columns: minmax(86px, 1fr) 1fr 72px; gap: 8px; }
  .health-banner { flex-direction: column; align-items: flex-start; }
  th, td { padding: 10px 9px; }
}

/* Sponsor management */
.status-tag.info { background: var(--info-soft); color: var(--info); }
.sponsor-toast {
  padding: 10px 14px;
  border-radius: var(--radius-md);
  background: var(--good-soft);
  color: var(--good);
  font-size: 13px;
  font-weight: 550;
  border: 1px solid var(--border);
}
.sponsor-kpi-grid {
  display: grid;
  grid-template-columns: repeat(4, minmax(0, 1fr));
  gap: 12px;
}
.sponsor-kpi {
  padding: 16px;
  display: flex;
  flex-direction: column;
  gap: 4px;
}
.sponsor-kpi-label { font-size: 12px; color: var(--muted); font-weight: 550; }
.sponsor-kpi-val { font-size: 26px; font-weight: 700; letter-spacing: -0.02em; }
.sponsor-config-body { display: flex; flex-direction: column; gap: 18px; }
.sponsor-group {
  border-top: 1px solid var(--border);
  padding-top: 14px;
  display: flex;
  flex-direction: column;
  gap: 12px;
}
.sponsor-group:first-child { border-top: 0; padding-top: 0; }
.sponsor-group-title { font-size: 14px; font-weight: 650; margin: 0; }
.sponsor-switch-grid {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 10px;
}
.sponsor-switch-item {
  display: flex;
  align-items: flex-start;
  gap: 10px;
  padding: 10px 12px;
  border: 1px solid var(--border);
  border-radius: var(--radius-md);
  background: var(--surface-subtle);
  cursor: pointer;
}
.sponsor-switch-item.is-danger {
  border-color: var(--bad-soft);
  background: var(--bad-soft);
}
.sponsor-switch-item input[type="checkbox"] {
  margin-top: 2px;
  width: 16px;
  height: 16px;
  accent-color: var(--accent);
  flex: none;
}
.sponsor-switch-copy { display: flex; flex-direction: column; gap: 2px; min-width: 0; }
.sponsor-switch-label { font-size: 13px; font-weight: 600; color: var(--text); }
.sponsor-field-grid {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 12px;
}
.sponsor-field { display: flex; flex-direction: column; gap: 4px; min-width: 0; }
.sponsor-field-full { grid-column: 1 / -1; }
.sponsor-input,
.sponsor-textarea,
.sponsor-code-sheet {
  width: 100%;
  box-sizing: border-box;
  border: 1px solid var(--border-strong);
  border-radius: var(--radius-sm);
  background: var(--surface);
  color: var(--text);
  padding: 8px 10px;
  font-size: 13px;
  font-family: inherit;
}
.sponsor-code-sheet {
  font-family: var(--mono);
  font-size: 13px;
  line-height: 1.7;
  background: var(--surface-subtle);
}
.sponsor-preset-row { margin-bottom: 14px; }
.sponsor-audit-list { display: flex; flex-direction: column; gap: 8px; }
.sponsor-audit-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  padding: 8px 10px;
  border-radius: var(--radius-sm);
  background: var(--surface-subtle);
  font-size: 12.5px;
}
.sponsor-audit-action { font-weight: 600; }
.sponsor-subs-list { display: flex; flex-direction: column; gap: 12px; }
.sponsor-sub-card { padding: 14px 16px; display: flex; flex-direction: column; gap: 10px; }
.sponsor-sub-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  flex-wrap: wrap;
  gap: 8px;
}
.sponsor-sub-id-row { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
.sponsor-sub-id { font-size: 15px; font-weight: 700; }
.sponsor-sub-actions { display: flex; align-items: center; gap: 6px; flex-wrap: wrap; }
.sponsor-limit-input { width: 76px; padding: 5px 8px; font-size: 12px; }
.sponsor-dev-list {
  border-top: 1px solid var(--border);
  padding-top: 8px;
  display: flex;
  flex-direction: column;
  gap: 6px;
}
.sponsor-dev-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  padding: 6px 10px;
  border-radius: var(--radius-sm);
  background: var(--surface-subtle);
  font-size: 12.5px;
}
.sponsor-dev-name { font-weight: 600; }
@media (max-width: 920px) {
  .sponsor-kpi-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
  .sponsor-switch-grid,
  .sponsor-field-grid { grid-template-columns: 1fr; }
}
`;
