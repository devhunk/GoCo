export const CLIENT_MAIN_JS = String.raw`
  function setView(view) {
    state.view = view;
    document.querySelectorAll(".nav-tab").forEach(function (tab) {
      const active = tab.getAttribute("data-view") === view;
      tab.setAttribute("aria-selected", active ? "true" : "false");
    });
    document.querySelectorAll(".view-panel").forEach(function (panel) {
      panel.classList.toggle("active", panel.getAttribute("data-panel") === view);
    });
    const filterBar = document.querySelector(".filter-bar");
    if (filterBar) filterBar.classList.toggle("hidden", view === "sponsor");
    syncUrlFromState();

    if (!state.authenticated) return;
    if (view === "overview") renderOverview();
    if (view === "releases") {
      if (state.releasesData) renderReleases();
      else loadReleases().catch(showLoadError);
    }
    if (view === "stability") renderStability();
    if (view === "users") {
      renderUsers();
      if (!state.geoData) loadGeo().catch(showLoadError);
    }
    if (view === "inspect") {
      setSubtab(state.subtab);
    }
    if (view === "sponsor") {
      setSponsorSubtab(state.sponsorSubtab);
    }
  }

  function setSubtab(subtab) {
    state.subtab = subtab;
    document.querySelectorAll(".subtab").forEach(function (b) {
      const on = b.getAttribute("data-subtab") === subtab;
      b.classList.toggle("active", on);
      b.setAttribute("aria-selected", on ? "true" : "false");
    });
    $("subview-events").classList.toggle("hidden", subtab !== "events");
    $("subview-installs").classList.toggle("hidden", subtab !== "installs");
    $("subview-ips").classList.toggle("hidden", subtab !== "ips");
    syncUrlFromState();
    if (!state.authenticated) return;
    if (subtab === "events") {
      if (state.eventsData) renderEvents();
      else loadEvents().catch(showLoadError);
    } else if (subtab === "installs") {
      if (state.installsData) renderInstalls();
      else loadInstalls().catch(showLoadError);
    } else if (subtab === "ips") {
      if (state.ipsData) renderIps();
      else loadIps().catch(showLoadError);
    }
  }

  async function loadReleases() {
    if (!state.authenticated) return;
    if (state.releasesAbort) state.releasesAbort.abort();
    const abort = new AbortController();
    state.releasesAbort = abort;
    const seq = ++state.releasesSeq;
    const tbody = $("releases-body");
    if (!state.releasesData) {
      clearNode(tbody);
      tbody.appendChild(el("tr")).appendChild(el("td", { colspan: "8", className: "skeleton" }, "正在加载版本数据…"));
    }
    try {
      const data = await apiFetch("/v1/admin/telemetry/releases?" + baseParams().toString(), { signal: abort.signal });
      if (seq !== state.releasesSeq) return;
      state.releasesData = data;
      renderReleases();
    } catch (err) {
      if (err && err.name === "AbortError") return;
      throw err;
    }
  }

  async function loadGeo() {
    if (!state.authenticated) return;
    if (state.geoAbort) state.geoAbort.abort();
    const abort = new AbortController();
    state.geoAbort = abort;
    const seq = ++state.geoSeq;
    const params = baseParams();
    params.set("mode", state.geoMode);
    if (state.selectedProvince) params.set("province", state.selectedProvince);
    try {
      const data = await apiFetch("/v1/admin/telemetry/geo?" + params.toString(), { signal: abort.signal });
      if (seq !== state.geoSeq) return;
      state.geoData = data;
      renderGeoSection();
    } catch (err) {
      if (err && err.name === "AbortError") return;
      throw err;
    }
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
    if (!state.eventsData) {
      clearNode(tbody);
      tbody.appendChild(el("tr")).appendChild(el("td", { colspan: "6", className: "skeleton" }, "正在加载事件…"));
    }
    try {
      const data = await apiFetch("/v1/admin/telemetry/events?" + params.toString(), { signal: abort.signal });
      if (seq !== state.eventsSeq) return;
      state.eventsData = data;
      state.eventsTotal = Number(data.total || 0);
      renderEvents();
    } catch (err) {
      if (err && err.name === "AbortError") return;
      throw err;
    }
  }

  async function loadInstalls() {
    if (!state.authenticated) return;
    if (state.installsAbort) state.installsAbort.abort();
    const abort = new AbortController();
    state.installsAbort = abort;
    const seq = ++state.installsSeq;
    const params = baseParams();
    params.set("limit", String(state.installsLimit));
    params.set("offset", String(state.installsOffset));
    params.set("sort", $("inst-sort").value);
    const q = $("inst-search").value.trim();
    if (q) params.set("q", q);
    const tbody = $("installs-body");
    if (!state.installsData) {
      clearNode(tbody);
      tbody.appendChild(el("tr")).appendChild(el("td", { colspan: "6", className: "skeleton" }, "正在加载设备档案…"));
    }
    try {
      const data = await apiFetch("/v1/admin/telemetry/installs?" + params.toString(), { signal: abort.signal });
      if (seq !== state.installsSeq) return;
      state.installsData = data;
      state.installsTotal = Number(data.total || 0);
      renderInstalls();
    } catch (err) {
      if (err && err.name === "AbortError") return;
      throw err;
    }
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

  async function loadAll() {
    if (!state.authenticated) return;
    if (state.abort) state.abort.abort();
    const abort = new AbortController();
    state.abort = abort;
    const seq = ++state.reqSeq;
    setLoading(true);
    setError("global-error", "");
    $("status-text").textContent = "同步中…";

    try {
      const qs = "?" + baseParams().toString();
      const results = await Promise.allSettled([
        apiFetch("/v1/admin/telemetry/overview" + qs, { signal: abort.signal }),
        apiFetch("/v1/admin/telemetry/features" + qs, { signal: abort.signal }),
      ]);
      if (seq !== state.reqSeq || !state.authenticated) return;

      const failures = [];
      if (results[0].status === "fulfilled") {
        state.overviewData = results[0].value;
        updateVersionOptions(results[0].value.available_versions);
      } else {
        failures.push("概览：" + ((results[0].reason && results[0].reason.message) || "加载失败"));
      }
      if (results[1].status === "fulfilled") {
        state.featuresData = results[1].value;
      } else {
        failures.push("功能：" + ((results[1].reason && results[1].reason.message) || "加载失败"));
      }

      updateFilterNote();
      renderOverview();
      if (state.featuresData) renderStability();
      if (state.overviewData) {
        renderEcosystem(state.overviewData);
        renderDistributions(state.overviewData);
      }

      // Lazy refresh only active view extras
      if (state.view === "releases") {
        await loadReleases().catch(function (err) { if (err && err.name !== "AbortError") failures.push("版本：" + err.message); });
      }
      if (state.view === "users") {
        await loadGeo().catch(function (err) { if (err && err.name !== "AbortError") failures.push("地域：" + err.message); });
      }
      if (state.view === "inspect") {
        if (state.subtab === "events") await loadEvents().catch(function (err) { if (err && err.name !== "AbortError") failures.push("事件：" + err.message); });
        if (state.subtab === "installs") await loadInstalls().catch(function (err) { if (err && err.name !== "AbortError") failures.push("设备：" + err.message); });
        if (state.subtab === "ips") await loadIps().catch(function (err) { if (err && err.name !== "AbortError") failures.push("IP：" + err.message); });
      }

      if (failures.length > 0) {
        setError("global-error", "部分数据加载失败：" + failures.join("；"));
      }
      state.lastSuccessAt = new Date();
      $("status-text").textContent = "已更新 " + state.lastSuccessAt.toLocaleTimeString("zh-CN", { hour12: false, hour: "2-digit", minute: "2-digit" });

      if (state.pendingInstallDrawer) {
        const id = state.pendingInstallDrawer;
        state.pendingInstallDrawer = "";
        openInstallDrawer(id);
      }
    } catch (err) {
      if (err && err.name === "AbortError") return;
      if (!state.authenticated) return;
      setError("global-error", "数据加载失败：" + ((err && err.message) || String(err)));
      $("status-text").textContent = "连接异常";
    } finally {
      if (seq === state.reqSeq) setLoading(false);
    }
  }

  function onGlobalFilterChange() {
    state.releasesData = null;
    state.geoData = null;
    state.eventsData = null;
    state.installsData = null;
    state.ipsData = null;
    state.eventsOffset = 0;
    state.installsOffset = 0;
    state.ipsOffset = 0;
    state.trendIndex = -1;
    updateFilterNote();
    syncUrlFromState();
    loadAll();
  }

  // Event bindings
  $("login-form").addEventListener("submit", async function (e) {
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
        body: JSON.stringify({ password: password }),
      });
      const data = await res.json().catch(function () { return {}; });
      if (!res.ok) {
        setError("login-error", data.error || ("登录失败 (" + res.status + ")"));
        return;
      }
      $("admin-password-input").value = "";
      showAuth(true);
      setView(state.view);
      await loadAll();
    } catch (err) {
      setError("login-error", (err && err.message) || "网络错误");
    } finally {
      submitBtn.disabled = false;
      submitBtn.textContent = "登录看板";
    }
  });

  $("logout-btn").addEventListener("click", async function () {
    state.authenticated = false;
    [state.abort, state.releasesAbort, state.geoAbort, state.eventsAbort, state.installsAbort, state.ipsAbort, state.drawerAbort].forEach(function (a) {
      if (a) a.abort();
    });
    closeDrawer();
    await fetch("/v1/admin/telemetry/logout", { method: "POST", credentials: "same-origin" }).catch(function () {});
    showAuth(false);
  });

  $("refresh-btn").addEventListener("click", function () {
    if (state.view === "sponsor") loadSponsor().catch(showSponsorErr);
    else onGlobalFilterChange();
  });

  ["filter-days", "filter-platform", "filter-channel", "filter-version"].forEach(function (id) {
    $(id).addEventListener("change", onGlobalFilterChange);
  });

  document.querySelectorAll(".nav-tab").forEach(function (tab) {
    tab.addEventListener("click", function () { setView(tab.getAttribute("data-view")); });
  });
  document.querySelectorAll("[data-goto]").forEach(function (btn) {
    btn.addEventListener("click", function () { setView(btn.getAttribute("data-goto")); });
  });
  document.querySelectorAll(".subtab").forEach(function (btn) {
    btn.addEventListener("click", function () { setSubtab(btn.getAttribute("data-subtab")); });
  });

  $("theme-switch").addEventListener("click", function (ev) {
    const btn = ev.target.closest("button[data-theme]");
    if (!btn) return;
    applyTheme(btn.getAttribute("data-theme"));
  });

  $("drawer-close").addEventListener("click", closeDrawer);
  $("drawer-backdrop").addEventListener("click", closeDrawer);
  document.addEventListener("keydown", function (ev) {
    if (ev.key === "Escape" && $("inspector-drawer").classList.contains("open")) {
      closeDrawer();
    }
  });

  $("trend-metric-switch").addEventListener("click", function (ev) {
    const btn = ev.target.closest("button[data-metric]");
    if (!btn) return;
    state.trendMetric = btn.getAttribute("data-metric");
    if (state.overviewData) renderTrendChart(state.overviewData);
  });

  $("trend-overlay-btn").addEventListener("click", function () {
    state.trendOverlayErrors = !state.trendOverlayErrors;
    if (state.overviewData) renderTrendChart(state.overviewData);
  });

  $("trend-chart").addEventListener("keydown", function (ev) {
    const series = (state.overviewData && state.overviewData.daily_trend) || [];
    if (!series.length) return;
    const current = state.trendIndex < 0 || state.trendIndex >= series.length ? series.length - 1 : state.trendIndex;
    if (ev.key === "ArrowRight") {
      ev.preventDefault();
      state.trendIndex = Math.min(series.length - 1, current + 1);
      state.trendHover = true;
      renderTrendChart(state.overviewData);
    } else if (ev.key === "ArrowLeft") {
      ev.preventDefault();
      state.trendIndex = Math.max(0, current - 1);
      state.trendHover = true;
      renderTrendChart(state.overviewData);
    } else if (ev.key === "Escape") {
      state.trendIndex = -1;
      state.trendHover = false;
      renderTrendChart(state.overviewData);
    }
  });

  $("geo-mode-switch").addEventListener("click", function (ev) {
    const btn = ev.target.closest("button[data-geo-mode]");
    if (!btn) return;
    state.geoMode = btn.getAttribute("data-geo-mode");
    syncUrlFromState();
    loadGeo().catch(showLoadError);
  });

  $("geo-clear-province").addEventListener("click", function () {
    state.selectedProvince = "";
    syncUrlFromState();
    loadGeo().catch(showLoadError);
  });

  $("dist-dims").addEventListener("click", function (ev) {
    const btn = ev.target.closest("button[data-dim]");
    if (!btn) return;
    state.distDim = btn.getAttribute("data-dim");
    if (state.overviewData) renderDistributions(state.overviewData);
  });

  // Events controls
  function applyEventFilters() { state.eventsOffset = 0; loadEvents().catch(showLoadError); }
  $("ev-apply").addEventListener("click", applyEventFilters);
  $("ev-reset").addEventListener("click", function () {
    $("ev-name").value = "";
    $("ev-ip").value = "";
    $("ev-install").value = "";
    applyEventFilters();
  });
  ["ev-ip", "ev-install"].forEach(function (id) {
    $(id).addEventListener("keydown", function (ev) {
      if (ev.key === "Enter") { ev.preventDefault(); applyEventFilters(); }
    });
  });
  $("ev-prev").addEventListener("click", function () { state.eventsOffset = Math.max(0, state.eventsOffset - state.eventsLimit); loadEvents().catch(showLoadError); });
  $("ev-next").addEventListener("click", function () { if (state.eventsOffset + state.eventsLimit < state.eventsTotal) { state.eventsOffset += state.eventsLimit; loadEvents().catch(showLoadError); } });

  // Installs controls
  function applyInstallFilters() { state.installsOffset = 0; loadInstalls().catch(showLoadError); }
  $("inst-apply").addEventListener("click", applyInstallFilters);
  $("inst-sort").addEventListener("change", applyInstallFilters);
  $("inst-search").addEventListener("keydown", function (ev) {
    if (ev.key === "Enter") { ev.preventDefault(); applyInstallFilters(); }
  });
  $("inst-prev").addEventListener("click", function () { state.installsOffset = Math.max(0, state.installsOffset - state.installsLimit); loadInstalls().catch(showLoadError); });
  $("inst-next").addEventListener("click", function () { if (state.installsOffset + state.installsLimit < state.installsTotal) { state.installsOffset += state.installsLimit; loadInstalls().catch(showLoadError); } });

  // IP controls
  $("ip-search").addEventListener("input", function (ev) { state.ipSearch = ev.target.value; renderIps(); });
  $("ip-sort").addEventListener("change", function (ev) { state.ipSort = ev.target.value; renderIps(); });
  $("ip-prev").addEventListener("click", function () { state.ipsOffset = Math.max(0, state.ipsOffset - state.ipsLimit); loadIps().catch(showLoadError); });
  $("ip-next").addEventListener("click", function () {
    if (state.ipsData && state.ipsOffset + state.ipsLimit < Number(state.ipsData.total || 0)) {
      state.ipsOffset += state.ipsLimit;
      loadIps().catch(showLoadError);
    }
  });

  if (typeof ResizeObserver === "function") {
    let rafId = 0;
    const ro = new ResizeObserver(function () {
      cancelAnimationFrame(rafId);
      rafId = requestAnimationFrame(function () {
        if (state.view === "overview" && state.overviewData) renderTrendChart(state.overviewData);
        if (state.view === "releases" && state.releasesData) renderAdoptionChart($("adoption-chart"), $("adoption-legend"), state.releasesData.daily_adoption || {});
      });
    });
    ro.observe($("trend-chart"));
    ro.observe($("adoption-chart"));
  }

  // Boot
  loadStoredTheme();
  restoreStateFromUrl();
  updateFilterNote();
  document.querySelectorAll(".nav-tab").forEach(function (tab) {
    tab.setAttribute("aria-selected", tab.getAttribute("data-view") === state.view ? "true" : "false");
  });
  document.querySelectorAll(".view-panel").forEach(function (panel) {
    panel.classList.toggle("active", panel.getAttribute("data-panel") === state.view);
  });
  const bootFilterBar = document.querySelector(".filter-bar");
  if (bootFilterBar) bootFilterBar.classList.toggle("hidden", state.view === "sponsor");
  if (state.authenticated) {
    if (state.view === "sponsor") setSponsorSubtab(state.sponsorSubtab);
    loadAll();
  } else {
    $("status-text").textContent = "等待登录";
  }
`;
