export const CLIENT_DRAWER_JS = String.raw`
  function openDrawer(title, sub) {
    $("drawer-title").textContent = title || "详情";
    $("drawer-sub").textContent = sub || "";
    $("drawer-backdrop").classList.add("open");
    $("inspector-drawer").classList.add("open");
    $("drawer-backdrop").setAttribute("aria-hidden", "false");
    $("inspector-drawer").setAttribute("aria-hidden", "false");
    $("drawer-close").focus({ preventScroll: true });
  }

  function closeDrawer() {
    if (state.drawerAbort) state.drawerAbort.abort();
    $("drawer-backdrop").classList.remove("open");
    $("inspector-drawer").classList.remove("open");
    $("drawer-backdrop").setAttribute("aria-hidden", "true");
    $("inspector-drawer").setAttribute("aria-hidden", "true");
  }

  function kvGrid(pairs) {
    const grid = el("div", { className: "kv-grid" });
    pairs.forEach(function (pair) {
      const card = el("div", { className: "kv-card" });
      card.appendChild(el("span", { className: "kv-key" }, pair[0]));
      card.appendChild(el("span", { className: "kv-val" + (pair[2] ? " mono" : "") }, pair[1] === undefined || pair[1] === null || pair[1] === "" ? "—" : String(pair[1])));
      grid.appendChild(card);
    });
    return grid;
  }

  function openEventDrawer(ev) {
    const body = $("drawer-body");
    clearNode(body);
    const err = isErrorEvent(ev);
    const title = eventLabel(ev.event_name) + (err ? "（异常）" : "");
    openDrawer(title, shortIso(ev.received_at) + " · " + relativeTime(ev.received_at));

    const actions = el("div", { className: "drawer-actions" });
    if (ev.install_id) {
      const btnInst = el("button", { type: "button", className: "btn secondary small" }, "查看设备档案");
      btnInst.addEventListener("click", function () { openInstallDrawer(ev.install_id); });
      actions.appendChild(btnInst);
    }
    if (ev.ip && ev.ip !== "unknown") {
      const btnIp = el("button", { type: "button", className: "btn secondary small" }, "按此 IP 过滤事件");
      btnIp.addEventListener("click", function () {
        closeDrawer();
        $("ev-ip").value = ev.ip;
        $("ev-install").value = "";
        state.eventsOffset = 0;
        setView("inspect");
        setSubtab("events");
        loadEvents().catch(showLoadError);
      });
      actions.appendChild(btnIp);
    }
    if (actions.firstChild) body.appendChild(actions);

    body.appendChild(el("h4", { style: "font-size:13px;margin:4px 0 0" }, "事件元数据"));
    body.appendChild(kvGrid([
      ["事件 ID", ev.event_id, true],
      ["会话 ID", ev.session_id, true],
      ["安装 ID", ev.install_id, true],
      ["端上时间", shortIso(ev.occurred_at), true],
      ["版本 / Build", (ev.app_version || "-") + (ev.app_build ? " (" + ev.app_build + ")" : ""), true],
      ["平台 / 渠道", labelOf(ev.platform) + " · " + (CHANNEL_LABELS[ev.distribution_channel] || ev.distribution_channel || "未知")],
      ["设备型号", ev.device_model || "-", true],
      ["系统版本", ev.os_version || "-", true],
      ["IP 地址", ev.ip || "-", true],
      ["地理位置", [ev.country, ev.region, ev.city].filter(Boolean).join(" / ") || "未知"],
      ["ASN / 运营商", [ev.asn ? "AS" + ev.asn : "", ev.as_org].filter(Boolean).join(" ") || "-"],
      ["Locale / 时区", (ev.locale || "-") + " / " + (ev.timezone || "-")],
    ]));

    const props = ev.properties || {};
    const propPairs = Object.entries(props).map(function (entry) {
      return [PROP_LABELS[entry[0]] || entry[0], formatPropValue(entry[0], entry[1]), false];
    });
    if (propPairs.length > 0) {
      body.appendChild(el("h4", { style: "font-size:13px;margin:6px 0 0" }, "事件属性"));
      body.appendChild(kvGrid(propPairs));
    }

    const raw = el("details", { className: "data-details", open: false });
    raw.appendChild(el("summary", null, "查看原始 JSON"));
    raw.appendChild(el("pre", { className: "props-pre" }, JSON.stringify(props, null, 2)));
    body.appendChild(raw);
  }

  function openReleaseDrawer(verRow) {
    const body = $("drawer-body");
    clearNode(body);
    const verName = verRow.version || "未知版本";
    openDrawer("版本 v" + verName, verRow.last_seen_at ? ("最近活跃：" + fmtLocalTime(verRow.last_seen_at) + "（" + relativeTime(verRow.last_seen_at) + "）") : "版本质量摘要");

    const actions = el("div", { className: "drawer-actions" });
    if (verRow.version) {
      const btnFilter = el("button", { type: "button", className: "btn small" }, "按此版本筛选全站");
      btnFilter.addEventListener("click", function () {
        closeDrawer();
        state.pendingVersion = verRow.version;
        const sel = $("filter-version");
        let exists = false;
        Array.from(sel.options).forEach(function (opt) { if (opt.value === verRow.version) exists = true; });
        if (!exists) sel.appendChild(el("option", { value: verRow.version }, verRow.version));
        sel.value = verRow.version;
        state.pendingVersion = "";
        onGlobalFilterChange();
      });
      actions.appendChild(btnFilter);

      const btnErr = el("button", { type: "button", className: "btn secondary small" }, "查看播放报错事件");
      btnErr.addEventListener("click", function () {
        closeDrawer();
        const sel = $("filter-version");
        let exists = false;
        Array.from(sel.options).forEach(function (opt) { if (opt.value === verRow.version) exists = true; });
        if (!exists) sel.appendChild(el("option", { value: verRow.version }, verRow.version));
        sel.value = verRow.version;
        $("ev-name").value = "playback_error";
        $("ev-ip").value = "";
        $("ev-install").value = "";
        state.eventsOffset = 0;
        setView("inspect");
        setSubtab("events");
        onGlobalFilterChange();
      });
      actions.appendChild(btnErr);
    }
    if (actions.firstChild) body.appendChild(actions);

    body.appendChild(kvGrid([
      ["累计安装", fmtNum(verRow.total_installs), true],
      ["区间活跃", fmtNum(verRow.active_users), true],
      ["事件总量", fmtNum(verRow.events), true],
      ["起播 / 报错", fmtNum(verRow.playback_starts) + " / " + fmtNum(verRow.playback_errors), true],
      ["播放报错率", verRow.playback_starts > 0 ? fmtPct(verRow.playback_error_rate) : "—", true],
      ["传表成功 / 总计", fmtNum(verRow.watch_transfer_stored) + " / " + fmtNum(verRow.watch_transfer_total), true],
      ["传表成功率", verRow.watch_transfer_total > 0 ? fmtPct(verRow.watch_transfer_success_rate) : "—", true],
      ["同步失败 / 总计", fmtNum(verRow.sync_failed) + " / " + fmtNum(verRow.sync_total), true],
    ]));
  }

  async function openInstallDrawer(installId) {
    const cleanId = String(installId || "").trim().toLowerCase();
    if (!cleanId) return;
    if (state.drawerAbort) state.drawerAbort.abort();
    const abort = new AbortController();
    state.drawerAbort = abort;
    const seq = ++state.drawerSeq;

    const body = $("drawer-body");
    clearNode(body);
    body.appendChild(el("div", { className: "skeleton" }, "正在加载设备档案与会话时间线…"));
    openDrawer("设备档案", cleanId);

    try {
      const data = await apiFetch("/v1/admin/telemetry/install?install_id=" + encodeURIComponent(cleanId) + "&limit=100", { signal: abort.signal });
      if (seq !== state.drawerSeq) return;
      clearNode(body);
      const inst = data.install || {};
      $("drawer-title").textContent = (inst.last_device_model || "未知设备") + " · " + labelOf(inst.platform);
      $("drawer-sub").textContent = inst.install_id || cleanId;

      const actions = el("div", { className: "drawer-actions" });
      const btnEvents = el("button", { type: "button", className: "btn secondary small" }, "在事件表中过滤");
      btnEvents.addEventListener("click", function () {
        closeDrawer();
        $("ev-name").value = "";
        $("ev-ip").value = "";
        $("ev-install").value = inst.install_id || cleanId;
        state.eventsOffset = 0;
        setView("inspect");
        setSubtab("events");
        loadEvents().catch(showLoadError);
      });
      actions.appendChild(btnEvents);
      body.appendChild(actions);

      const watchText = inst.watch_paired === true
        ? ("已配对" + (inst.watch_app_installed === true ? "（已装手表 App）" : (inst.watch_app_installed === false ? "（未装手表 App）" : "")))
        : (inst.watch_paired === false ? "未配对" : "未上报");
      const plats = Array.isArray(inst.connected_platforms) && inst.connected_platforms.length
        ? inst.connected_platforms.map(function (p) { return labelOf(p); }).join("、")
        : "无 / 未上报";

      body.appendChild(kvGrid([
        ["应用版本", (inst.last_app_version || "-") + (inst.last_app_build ? " (" + inst.last_app_build + ")" : ""), true],
        ["分发渠道", CHANNEL_LABELS[inst.last_distribution_channel] || inst.last_distribution_channel || "未知"],
        ["系统版本", inst.last_os_version || "-", true],
        ["地区", [inst.last_country, inst.last_region, inst.last_city].filter(Boolean).join(" / ") || "未知"],
        ["最近 IP", inst.last_ip || "-", true],
        ["运营商", [inst.last_asn ? "AS" + inst.last_asn : "", inst.last_as_org].filter(Boolean).join(" ") || "-"],
        ["手表状态", watchText],
        ["插件数量", inst.installed_plugin_count !== null && inst.installed_plugin_count !== undefined ? (inst.installed_plugin_count + " 个") : "未上报"],
        ["已连音乐平台", plats],
        ["累计事件数", fmtNum(inst.event_count), true],
        ["首次出现", shortIso(inst.first_seen_at), true],
        ["最近活跃", shortIso(inst.last_seen_at), true],
      ]));

      const daily = Array.isArray(data.daily_activity) ? data.daily_activity : [];
      if (daily.length > 0) {
        body.appendChild(el("h4", { style: "font-size:13px;margin:4px 0 0" }, "近期活跃日（最近 " + daily.length + " 天）"));
        const actWrap = el("div", { style: "display:flex;flex-wrap:wrap;gap:6px" });
        daily.slice(0, 14).forEach(function (d) {
          actWrap.appendChild(el("span", { className: "pill neutral" }, shortDay(d.day) + " · " + d.events_count + " 条"));
        });
        body.appendChild(actWrap);
      }

      const events = Array.isArray(data.events) ? data.events : [];
      body.appendChild(el("h4", { style: "font-size:13px;margin:4px 0 0" }, "会话时间线（最新 " + events.length + " 条事件）"));
      if (events.length === 0) {
        body.appendChild(el("div", { className: "empty-inline" }, "暂无事件明细"));
      } else {
        const groups = [];
        const bySession = {};
        events.forEach(function (ev) {
          const sid = ev.session_id || "unknown";
          if (!bySession[sid]) {
            const g = { sid: sid, events: [] };
            bySession[sid] = g;
            groups.push(g);
          }
          bySession[sid].events.push(ev);
        });
        groups.forEach(function (g) {
          const box = el("div", { className: "session-group" });
          const head = el("div", { className: "session-head" });
          head.appendChild(el("span", { className: "mono small" }, "会话 " + g.sid.slice(0, 10) + "…"));
          head.appendChild(el("span", { className: "muted small" }, g.events.length + " 条 · " + fmtLocalTime(g.events[0].received_at)));
          box.appendChild(head);

          const list = el("div", { className: "session-ev-list" });
          g.events.forEach(function (ev) {
            const btn = el("button", { type: "button", className: "session-ev-item" });
            const left = el("div", { style: "display:flex;align-items:center;gap:8px;min-width:0" });
            const err = isErrorEvent(ev);
            const good = !err && isGoodEvent(ev);
            left.appendChild(el("span", { className: "pill" + (err ? " bad" : good ? " good" : "") }, eventLabel(ev.event_name)));
            const hint = (ev.properties && (ev.properties.error_category || ev.properties.failure_reason || ev.properties.source_platform || ev.properties.sync_type || ev.properties.resolved_source)) || "";
            if (hint) left.appendChild(el("span", { className: "small muted" }, labelOf(hint)));
            btn.appendChild(left);
            btn.appendChild(el("span", { className: "mono small muted" }, fmtLocalTime(ev.received_at).slice(6)));
            btn.addEventListener("click", function () { openEventDrawer(ev); });
            list.appendChild(btn);
          });
          box.appendChild(list);
          body.appendChild(box);
        });
      }
    } catch (err) {
      if (err && err.name === "AbortError") return;
      clearNode(body);
      body.appendChild(el("div", { className: "error-banner" }, (err && err.message) || String(err)));
    }
  }
`;
