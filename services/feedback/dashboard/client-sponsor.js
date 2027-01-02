export const CLIENT_SPONSOR_JS = String.raw`
  const SPONSOR_PLAN_LABELS = {
    subscription: "赞助订阅",
    trial: "新用户试用",
    legacy_grace: "老用户过渡",
  };

  const SPONSOR_STATUS_LABELS = {
    active: "有效",
    expired: "已到期",
    revoked: "已停用",
    unused: "未使用",
    redeemed: "已兑换",
  };

  const SPONSOR_AUDIT_LABELS = {
    config_updated: "更新云控配置",
    codes_generated: "批量生成激活码",
    code_revoked: "作废激活码",
    code_redeemed: "兑换激活码",
    trial_started: "开启试用",
    legacy_grace_claimed: "领取老用户过渡",
    subscriber_extended: "调整订阅时长",
    subscriber_devices_updated: "设备/上限调整",
    subscriber_revoked: "停用订阅",
    subscriber_restored: "恢复订阅",
  };

  const SPONSOR_SWITCH_FIELDS = [
    { key: "gate_enabled", label: "全局闸门总开关", desc: "关闭后所有客户端门禁将立即放行", group: "gates" },
    { key: "gate_plugins_enabled", label: "限制插件安装与运行", desc: "仅赞助或试用用户可使用插件", group: "gates" },
    { key: "gate_icloud_sync_enabled", label: "限制 iCloud 同步", desc: "不限制赞助凭据本身的 Keychain 同步", group: "gates" },
    { key: "gate_downloaded_tracks_enabled", label: "限制已下载插件曲目", desc: "未解锁时禁止播放已缓存插件音源", group: "gates" },
    { key: "gate_watch_account_sync_enabled", label: "限制手表账号同步", desc: "控制 Apple Watch 在线账号同步", group: "gates" },
    { key: "gate_watch_local_transfer_enabled", label: "限制本地传表", desc: "默认关闭，不限制本地文件传表", group: "gates" },
    { key: "plugin_feed_require_token", label: "插件源强制 Lease 鉴权", desc: "开启后插件源仅响应有效 Bearer lease", group: "gates", danger: true },
    { key: "new_user_trial_enabled", label: "开放新用户试用", desc: "每台设备仅限领取一次", group: "trial" },
    { key: "new_user_trial_auto_start", label: "自动开启新用户试用", desc: "首次启动自动领取试用（默认手动）", group: "trial" },
    { key: "legacy_grace_enabled", label: "开放老用户过渡体验", desc: "仅限磁盘已有插件设备且与试用互斥", group: "trial" },
    { key: "show_about_sponsor_entry", label: "在关于页显示赞助入口", desc: "控制关于页独立入口显示", group: "display" },
    { key: "show_unlock_community_hint", label: "解锁弹窗显示群号提示", desc: "在未解锁提示中展示 QQ 群号", group: "display" },
    { key: "default_free_tab_library", label: "未解锁默认落到资料库 Tab", desc: "改善免费用户体验", group: "display" },
  ];

  const SPONSOR_NUMBER_FIELDS = [
    { key: "new_user_trial_days", label: "新用户试用天数", min: 1, max: 90, group: "trial" },
    { key: "legacy_grace_days", label: "老用户过渡天数", min: 1, max: 90, group: "trial" },
    { key: "default_max_devices", label: "默认最大设备数", min: 1, max: 20, group: "policy" },
    { key: "offline_grace_days", label: "离线宽限天数", min: 1, max: 30, group: "policy" },
    { key: "lease_refresh_interval_hours", label: "Lease 刷新间隔(小时)", min: 1, max: 168, group: "policy" },
    { key: "expiry_reminder_days", label: "到期提醒提前天数", min: 0, max: 30, group: "policy" },
  ];

  function fmtUnix(sec) {
    const n = Number(sec || 0);
    if (!Number.isFinite(n) || n <= 0) return "-";
    return new Intl.DateTimeFormat("zh-CN", {
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      hour12: false,
    }).format(new Date(n * 1000));
  }

  function unixToLocalInputValue(sec) {
    const n = Number(sec || 0);
    if (!Number.isFinite(n) || n <= 0) return "";
    const d = new Date(n * 1000);
    const pad = function (v) { return String(v).padStart(2, "0"); };
    return d.getFullYear() + "-" + pad(d.getMonth() + 1) + "-" + pad(d.getDate()) + "T" + pad(d.getHours()) + ":" + pad(d.getMinutes());
  }

  function showSponsorNotice(msg, isError) {
    const node = $("sponsor-notice");
    if (!node) return;
    if (!msg) {
      node.textContent = "";
      node.classList.add("hidden");
      return;
    }
    node.textContent = msg;
    node.className = isError ? "error-banner" : "sponsor-toast";
  }

  function setSponsorSubtab(subtab) {
    const allowed = ["config", "generate", "codes", "subscribers"];
    state.sponsorSubtab = allowed.includes(subtab) ? subtab : "config";
    document.querySelectorAll(".sponsor-subtab").forEach(function (btn) {
      const on = btn.getAttribute("data-sponsor-tab") === state.sponsorSubtab;
      btn.classList.toggle("active", on);
      btn.setAttribute("aria-selected", on ? "true" : "false");
    });
    allowed.forEach(function (key) {
      const panel = $("sponsor-panel-" + key);
      if (panel) panel.classList.toggle("hidden", key !== state.sponsorSubtab);
    });
    syncUrlFromState();
    if (!state.authenticated) return;
    if (state.sponsorSubtab === "config") {
      if (state.sponsorOverviewData && state.sponsorConfigData) renderSponsorConfig();
      else loadSponsorOverviewAndConfig().catch(showSponsorErr);
    } else if (state.sponsorSubtab === "codes") {
      if (state.sponsorCodesData) renderSponsorCodes();
      else loadSponsorCodes().catch(showSponsorErr);
    } else if (state.sponsorSubtab === "subscribers") {
      if (state.sponsorSubscribersData) renderSponsorSubscribers();
      else loadSponsorSubscribers().catch(showSponsorErr);
    }
  }

  function showSponsorErr(err) {
    if (err && err.name === "AbortError") return;
    showSponsorNotice((err && err.message) || String(err), true);
  }

  async function loadSponsor() {
    if (!state.authenticated) return;
    showSponsorNotice("", false);
    if (state.sponsorSubtab === "config" || !state.sponsorConfigData) {
      await loadSponsorOverviewAndConfig();
    }
    if (state.sponsorSubtab === "codes") {
      await loadSponsorCodes();
    } else if (state.sponsorSubtab === "subscribers") {
      await loadSponsorSubscribers();
    }
  }

  async function loadSponsorOverviewAndConfig() {
    const seq = ++state.sponsorSeq;
    const results = await Promise.all([
      apiFetch("/v1/admin/sponsor/overview"),
      apiFetch("/v1/admin/sponsor/config"),
    ]);
    if (seq !== state.sponsorSeq) return;
    state.sponsorOverviewData = results[0];
    state.sponsorConfigData = results[1];
    renderSponsorConfig();
  }

  async function loadSponsorCodes() {
    const params = new URLSearchParams();
    params.set("status", $("sp-codes-status").value || "all");
    const q = $("sp-codes-q").value.trim();
    if (q) params.set("q", q);
    params.set("limit", String(state.sponsorCodesLimit));
    params.set("offset", String(state.sponsorCodesOffset));
    const data = await apiFetch("/v1/admin/sponsor/codes?" + params.toString());
    state.sponsorCodesData = data;
    state.sponsorCodesTotal = Number(data.total || 0);
    renderSponsorCodes();
  }

  async function loadSponsorSubscribers() {
    const params = new URLSearchParams();
    params.set("status", $("sp-subs-status").value || "all");
    const q = $("sp-subs-q").value.trim();
    if (q) params.set("q", q);
    params.set("limit", String(state.sponsorSubsLimit));
    params.set("offset", String(state.sponsorSubsOffset));
    const data = await apiFetch("/v1/admin/sponsor/subscribers?" + params.toString());
    state.sponsorSubscribersData = data;
    state.sponsorSubsTotal = Number(data.total || 0);
    renderSponsorSubscribers();
  }

  function renderSponsorConfig() {
    const ov = state.sponsorOverviewData;
    const cfgDoc = state.sponsorConfigData;
    const kpiHost = $("sponsor-kpi-grid");
    clearNode(kpiHost);
    if (ov && ov.stats) {
      const s = ov.stats;
      const cards = [
        { label: "有效订阅", val: fmtNum(s.active_subscribers), sub: "正式 " + fmtNum(s.active_paid) + " · 试用 " + fmtNum(s.active_trial) + " · 过渡 " + fmtNum(s.active_legacy_grace) },
        { label: "已绑定设备", val: fmtNum(s.total_devices), sub: "7日内到期 " + fmtNum(s.expiring_soon_7d) },
        { label: "可用激活码", val: fmtNum(s.codes_unused), sub: "已兑 " + fmtNum(s.codes_redeemed) + " · 作废 " + fmtNum(s.codes_revoked) },
        { label: "配置版本", val: "v" + fmtNum(ov.config_version), sub: (ov.signing_configured ? "Ed25519 已就绪" : "⚠ 缺少签名密钥") + (ov.kv_configured ? " · KV 已绑定" : " · ⚠ 无 KV") },
      ];
      cards.forEach(function (c) {
        const card = el("div", { className: "card sponsor-kpi" });
        card.appendChild(el("div", { className: "sponsor-kpi-label" }, c.label));
        card.appendChild(el("div", { className: "sponsor-kpi-val" }, c.val));
        card.appendChild(el("div", { className: "small muted" }, c.sub));
        kpiHost.appendChild(card);
      });
    }

    const formHost = $("sponsor-config-form-body");
    clearNode(formHost);
    if (!cfgDoc || !cfgDoc.config) {
      formHost.appendChild(el("div", { className: "skeleton" }, "暂无配置数据"));
      return;
    }
    const cfg = cfgDoc.config;
    $("sponsor-config-meta").textContent = "版本 v" + cfgDoc.version + (cfgDoc.updated_at ? " · 更新于 " + fmtUnix(cfgDoc.updated_at) : " · 默认配置");

    const switchGroups = [
      { key: "gates", title: "功能闸门开关" },
      { key: "trial", title: "试用与老用户过渡策略" },
      { key: "display", title: "界面与引导展示" },
    ];

    switchGroups.forEach(function (grp) {
      const box = el("div", { className: "sponsor-group" });
      box.appendChild(el("h3", { className: "sponsor-group-title" }, grp.title));
      const grid = el("div", { className: "sponsor-switch-grid" });
      SPONSOR_SWITCH_FIELDS.filter(function (f) { return f.group === grp.key; }).forEach(function (f) {
        const label = el("label", { className: "sponsor-switch-item" + (f.danger ? " is-danger" : "") });
        const input = el("input", {
          type: "checkbox",
          id: "sp-cfg-" + f.key,
          "data-cfg-key": f.key,
          "data-cfg-type": "bool",
        });
        input.checked = Boolean(cfg[f.key]);
        const copy = el("div", { className: "sponsor-switch-copy" });
        copy.appendChild(el("span", { className: "sponsor-switch-label" }, f.label));
        copy.appendChild(el("span", { className: "small muted" }, f.desc));
        label.appendChild(input);
        label.appendChild(copy);
        grid.appendChild(label);
      });
      box.appendChild(grid);

      if (grp.key === "trial") {
        const numRow = el("div", { className: "sponsor-field-grid" });
        SPONSOR_NUMBER_FIELDS.filter(function (f) { return f.group === "trial"; }).forEach(function (f) {
          numRow.appendChild(buildSponsorNumberField(f, cfg[f.key]));
        });
        const cutoffWrap = el("label", { className: "sponsor-field" });
        cutoffWrap.appendChild(el("span", { className: "field-label" }, "老用户过渡截止时间（留空表示不限）"));
        const cutoffInput = el("input", {
          type: "datetime-local",
          id: "sp-cfg-legacy_grace_cutoff_at",
          className: "sponsor-input",
        });
        cutoffInput.value = unixToLocalInputValue(cfg.legacy_grace_cutoff_at);
        cutoffWrap.appendChild(cutoffInput);
        numRow.appendChild(cutoffWrap);
        box.appendChild(numRow);
      }

      formHost.appendChild(box);
    });

    const policyBox = el("div", { className: "sponsor-group" });
    policyBox.appendChild(el("h3", { className: "sponsor-group-title" }, "租约与设备参数"));
    const policyGrid = el("div", { className: "sponsor-field-grid" });
    SPONSOR_NUMBER_FIELDS.filter(function (f) { return f.group === "policy"; }).forEach(function (f) {
      policyGrid.appendChild(buildSponsorNumberField(f, cfg[f.key]));
    });
    policyBox.appendChild(policyGrid);
    formHost.appendChild(policyBox);

    const textBox = el("div", { className: "sponsor-group" });
    textBox.appendChild(el("h3", { className: "sponsor-group-title" }, "文案与社群提示"));
    const qqWrap = el("label", { className: "sponsor-field" });
    qqWrap.appendChild(el("span", { className: "field-label" }, "QQ 群号"));
    const qqInput = el("input", { type: "text", id: "sp-cfg-community_qq_group", className: "sponsor-input", maxlength: "64" });
    qqInput.value = cfg.community_qq_group || "";
    qqWrap.appendChild(qqInput);

    const titleWrap = el("label", { className: "sponsor-field" });
    titleWrap.appendChild(el("span", { className: "field-label" }, "解锁通知标题（可选）"));
    const titleInput = el("input", { type: "text", id: "sp-cfg-unlock_notice_title", className: "sponsor-input", maxlength: "120" });
    titleInput.value = cfg.unlock_notice_title || "";
    titleWrap.appendChild(titleInput);

    const bodyWrap = el("label", { className: "sponsor-field sponsor-field-full" });
    bodyWrap.appendChild(el("span", { className: "field-label" }, "解锁通知正文（可选）"));
    const bodyInput = el("textarea", { id: "sp-cfg-unlock_notice_body", className: "sponsor-textarea", rows: "3", maxlength: "1000" });
    bodyInput.value = cfg.unlock_notice_body || "";
    bodyWrap.appendChild(bodyInput);

    const textGrid = el("div", { className: "sponsor-field-grid" });
    textGrid.appendChild(qqWrap);
    textGrid.appendChild(titleWrap);
    textGrid.appendChild(bodyWrap);
    textBox.appendChild(textGrid);
    formHost.appendChild(textBox);

    const auditHost = $("sponsor-audit-list");
    clearNode(auditHost);
    const logs = (ov && ov.recent_audit) || [];
    if (!logs.length) {
      auditHost.appendChild(el("div", { className: "empty-inline" }, "暂无操作日志"));
    } else {
      logs.forEach(function (item) {
        const row = el("div", { className: "sponsor-audit-row" });
        const left = el("div");
        left.appendChild(el("span", { className: "sponsor-audit-action" }, SPONSOR_AUDIT_LABELS[item.action] || item.action));
        left.appendChild(el("span", { className: "small muted", style: "margin-left:8px" }, item.target_type + " · " + item.target_id));
        row.appendChild(left);
        row.appendChild(el("span", { className: "small muted mono" }, fmtUnix(item.created_at)));
        auditHost.appendChild(row);
      });
    }
  }

  function buildSponsorNumberField(field, val) {
    const wrap = el("label", { className: "sponsor-field" });
    wrap.appendChild(el("span", { className: "field-label" }, field.label));
    const input = el("input", {
      type: "number",
      id: "sp-cfg-" + field.key,
      className: "sponsor-input",
      min: String(field.min),
      max: String(field.max),
      step: "1",
      "data-cfg-key": field.key,
      "data-cfg-type": "int",
    });
    input.value = String(val ?? "");
    wrap.appendChild(input);
    return wrap;
  }

  async function saveSponsorConfig() {
    const payload = {};
    SPONSOR_SWITCH_FIELDS.forEach(function (f) {
      const node = $("sp-cfg-" + f.key);
      if (node) payload[f.key] = Boolean(node.checked);
    });
    for (const f of SPONSOR_NUMBER_FIELDS) {
      const node = $("sp-cfg-" + f.key);
      if (!node) continue;
      const n = Number.parseInt(node.value, 10);
      if (!Number.isFinite(n) || n < f.min || n > f.max) {
        showSponsorNotice(f.label + " 必须是 " + f.min + " 到 " + f.max + " 的整数", true);
        return;
      }
      payload[f.key] = n;
    }
    const cutoffRaw = $("sp-cfg-legacy_grace_cutoff_at").value.trim();
    if (!cutoffRaw) {
      payload.legacy_grace_cutoff_at = null;
    } else {
      const ms = Date.parse(cutoffRaw);
      if (!Number.isFinite(ms)) {
        showSponsorNotice("过渡截止时间格式无效", true);
        return;
      }
      payload.legacy_grace_cutoff_at = Math.floor(ms / 1000);
    }
    payload.community_qq_group = $("sp-cfg-community_qq_group").value;
    payload.unlock_notice_title = $("sp-cfg-unlock_notice_title").value;
    payload.unlock_notice_body = $("sp-cfg-unlock_notice_body").value;

    const btn = $("sp-cfg-save-btn");
    btn.disabled = true;
    btn.textContent = "保存中…";
    try {
      const res = await apiFetch("/v1/admin/sponsor/config", {
        method: "PUT",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(payload),
      });
      state.sponsorConfigData = res;
      showSponsorNotice("云控配置已保存（v" + res.version + (res.kv_synced ? "，已同步 KV" : "，⚠ 未同步 KV") + "）", false);
      await loadSponsorOverviewAndConfig();
    } catch (err) {
      showSponsorErr(err);
    } finally {
      btn.disabled = false;
      btn.textContent = "保存并发布";
    }
  }

  async function generateSponsorCodes() {
    const durationDays = Number.parseInt($("sp-gen-days").value, 10);
    const count = Number.parseInt($("sp-gen-count").value, 10);
    const batchLabel = $("sp-gen-batch").value.trim();
    const note = $("sp-gen-note").value.trim();
    if (!Number.isFinite(durationDays) || durationDays < 1 || durationDays > 3650) {
      showSponsorNotice("时长必须是 1-3650 天", true);
      return;
    }
    if (!Number.isFinite(count) || count < 1 || count > 50) {
      showSponsorNotice("生成数量必须是 1-50", true);
      return;
    }
    const btn = $("sp-gen-submit");
    btn.disabled = true;
    btn.textContent = "生成中…";
    try {
      const res = await apiFetch("/v1/admin/sponsor/codes/generate", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ duration_days: durationDays, count: count, batch_label: batchLabel, note: note }),
      });
      const lines = (res.codes || []).map(function (c) { return c.code; });
      $("sp-gen-output").value = lines.join("\n");
      $("sp-gen-result-card").classList.remove("hidden");
      $("sp-gen-summary").textContent = "已生成 " + res.count + " 枚 " + res.duration_days + " 天激活码" + (res.batch_label ? "（批次：" + res.batch_label + "）" : "") + "。明文仅本次显示，请立即复制保存。";
      state.sponsorCodesData = null;
      state.sponsorOverviewData = null;
      showSponsorNotice("成功生成 " + res.count + " 枚激活码", false);
    } catch (err) {
      showSponsorErr(err);
    } finally {
      btn.disabled = false;
      btn.textContent = "生成激活码";
    }
  }

  function renderSponsorCodes() {
    const data = state.sponsorCodesData;
    const tbody = $("sp-codes-body");
    clearNode(tbody);
    if (!data || !Array.isArray(data.codes) || data.codes.length === 0) {
      const tr = el("tr");
      tr.appendChild(el("td", { colspan: "7", className: "empty-inline" }, "没有匹配的激活码"));
      tbody.appendChild(tr);
      $("sp-codes-total").textContent = "0 枚";
      $("sp-codes-summary").textContent = "共 0 枚";
      return;
    }
    const total = Number(data.total || 0);
    $("sp-codes-total").textContent = "共 " + fmtNum(total) + " 枚";
    $("sp-codes-summary").textContent = "显示 " + (state.sponsorCodesOffset + 1) + "–" + Math.min(total, state.sponsorCodesOffset + data.codes.length) + " / " + fmtNum(total);
    $("sp-codes-prev").disabled = state.sponsorCodesOffset <= 0;
    $("sp-codes-next").disabled = state.sponsorCodesOffset + state.sponsorCodesLimit >= total;

    data.codes.forEach(function (c) {
      const tr = el("tr");
      tr.appendChild(el("td", { className: "mono" }, "****-" + c.code_last4));
      tr.appendChild(el("td", { className: "num" }, c.duration_days + " 天"));
      const tone = c.status === "unused" ? "ok" : c.status === "redeemed" ? "info" : "bad";
      const stTd = el("td");
      stTd.appendChild(tag(SPONSOR_STATUS_LABELS[c.status] || c.status, tone));
      tr.appendChild(stTd);
      tr.appendChild(el("td", null, c.batch_label || "-"));
      tr.appendChild(el("td", { className: "small muted" }, c.note || "-"));
      tr.appendChild(el("td", { className: "small mono" }, c.redeemed_by_subscriber_id ? (c.redeemed_by_subscriber_id + " · " + fmtUnix(c.redeemed_at)) : fmtUnix(c.created_at)));
      const actTd = el("td");
      if (c.status === "unused") {
        const revBtn = el("button", { type: "button", className: "btn ghost small" }, "作废");
        revBtn.addEventListener("click", async function () {
          revBtn.disabled = true;
          try {
            await apiFetch("/v1/admin/sponsor/codes/" + encodeURIComponent(c.id) + "/revoke", { method: "POST" });
            showSponsorNotice("已作废末四位 " + c.code_last4 + " 的激活码", false);
            await loadSponsorCodes();
          } catch (err) {
            showSponsorErr(err);
            revBtn.disabled = false;
          }
        });
        actTd.appendChild(revBtn);
      } else {
        actTd.appendChild(el("span", { className: "small muted" }, "-"));
      }
      tr.appendChild(actTd);
      tbody.appendChild(tr);
    });
  }

  function renderSponsorSubscribers() {
    const data = state.sponsorSubscribersData;
    const host = $("sp-subs-list");
    clearNode(host);
    if (!data || !Array.isArray(data.subscribers) || data.subscribers.length === 0) {
      host.appendChild(el("div", { className: "empty-inline" }, "没有匹配的订阅记录"));
      $("sp-subs-total").textContent = "0 条";
      $("sp-subs-summary").textContent = "共 0 条";
      return;
    }
    const total = Number(data.total || 0);
    $("sp-subs-total").textContent = "共 " + fmtNum(total) + " 条";
    $("sp-subs-summary").textContent = "显示 " + (state.sponsorSubsOffset + 1) + "–" + Math.min(total, state.sponsorSubsOffset + data.subscribers.length) + " / " + fmtNum(total);
    $("sp-subs-prev").disabled = state.sponsorSubsOffset <= 0;
    $("sp-subs-next").disabled = state.sponsorSubsOffset + state.sponsorSubsLimit >= total;

    data.subscribers.forEach(function (sub) {
      const card = el("div", { className: "card sponsor-sub-card" });
      const head = el("div", { className: "sponsor-sub-head" });
      const left = el("div", { className: "sponsor-sub-id-row" });
      left.appendChild(el("span", { className: "mono sponsor-sub-id" }, sub.id));
      left.appendChild(tag(SPONSOR_PLAN_LABELS[sub.plan_type] || sub.plan_type, "info"));
      const stTone = sub.status === "active" ? "ok" : sub.status === "revoked" ? "bad" : "warn";
      left.appendChild(tag(SPONSOR_STATUS_LABELS[sub.status] || sub.status, stTone));
      head.appendChild(left);

      const meta = el("div", { className: "small muted" }, "到期：" + fmtUnix(sub.expires_at) + " · 设备：" + (sub.devices ? sub.devices.length : 0) + " / " + sub.max_devices + (sub.note ? " · 备注：" + sub.note : ""));
      head.appendChild(meta);
      card.appendChild(head);

      const actions = el("div", { className: "sponsor-sub-actions" });
      [30, 90, 365].forEach(function (days) {
        const btn = el("button", { type: "button", className: "btn secondary small" }, "+" + days + " 天");
        btn.addEventListener("click", function () { extendSponsorSub(sub.id, days, btn); });
        actions.appendChild(btn);
      });

      const limitInput = el("input", {
        type: "number",
        className: "sponsor-input sponsor-limit-input",
        min: "1",
        max: "50",
        placeholder: "上限",
      });
      limitInput.value = sub.max_devices_override ? String(sub.max_devices_override) : "";
      const limitBtn = el("button", { type: "button", className: "btn ghost small" }, "设上限");
      limitBtn.addEventListener("click", async function () {
        const raw = limitInput.value.trim();
        const override = raw === "" ? null : Number.parseInt(raw, 10);
        if (override !== null && (!Number.isFinite(override) || override < 1 || override > 50)) {
          showSponsorNotice("设备上限需留空或为 1-50 的整数", true);
          return;
        }
        limitBtn.disabled = true;
        try {
          await apiFetch("/v1/admin/sponsor/subscribers/" + encodeURIComponent(sub.id) + "/devices/unbind", {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify({ max_devices_override: override }),
          });
          showSponsorNotice("已更新 " + sub.id + " 的设备上限", false);
          await loadSponsorSubscribers();
        } catch (err) {
          showSponsorErr(err);
          limitBtn.disabled = false;
        }
      });
      actions.appendChild(limitInput);
      actions.appendChild(limitBtn);

      const revBtn = el("button", {
        type: "button",
        className: sub.revoked ? "btn secondary small" : "btn ghost small",
      }, sub.revoked ? "恢复订阅" : "停用订阅");
      revBtn.addEventListener("click", async function () {
        revBtn.disabled = true;
        try {
          await apiFetch("/v1/admin/sponsor/subscribers/" + encodeURIComponent(sub.id) + "/revoke", {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify({ revoked: !sub.revoked }),
          });
          showSponsorNotice((sub.revoked ? "已恢复 " : "已停用 ") + sub.id, false);
          await loadSponsorSubscribers();
        } catch (err) {
          showSponsorErr(err);
          revBtn.disabled = false;
        }
      });
      actions.appendChild(revBtn);
      card.appendChild(actions);

      const devs = sub.devices || [];
      if (devs.length > 0) {
        const devList = el("div", { className: "sponsor-dev-list" });
        devs.forEach(function (d) {
          const row = el("div", { className: "sponsor-dev-row" });
          const info = el("div");
          info.appendChild(el("span", { className: "sponsor-dev-name" }, d.device_name || "未命名设备"));
          info.appendChild(el("span", { className: "small muted mono", style: "margin-left:8px" }, d.device_id.slice(0, 12) + "…"));
          info.appendChild(el("span", { className: "small muted", style: "margin-left:8px" }, [d.os_version, d.app_version ? "v" + d.app_version : ""].filter(Boolean).join(" · ") + " · 最近 " + fmtUnix(d.last_seen_at)));
          row.appendChild(info);
          const unbindBtn = el("button", { type: "button", className: "btn ghost small" }, "解绑");
          unbindBtn.addEventListener("click", async function () {
            unbindBtn.disabled = true;
            try {
              await apiFetch("/v1/admin/sponsor/subscribers/" + encodeURIComponent(sub.id) + "/devices/unbind", {
                method: "POST",
                headers: { "content-type": "application/json" },
                body: JSON.stringify({ device_id: d.device_id }),
              });
              showSponsorNotice("已解绑设备 " + d.device_id.slice(0, 8), false);
              await loadSponsorSubscribers();
            } catch (err) {
              showSponsorErr(err);
              unbindBtn.disabled = false;
            }
          });
          row.appendChild(unbindBtn);
          devList.appendChild(row);
        });
        card.appendChild(devList);
      }

      host.appendChild(card);
    });
  }

  async function extendSponsorSub(subId, days, btn) {
    btn.disabled = true;
    try {
      await apiFetch("/v1/admin/sponsor/subscribers/" + encodeURIComponent(subId) + "/extend", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ add_days: days }),
      });
      showSponsorNotice("已为 " + subId + " 增加 " + days + " 天", false);
      await loadSponsorSubscribers();
    } catch (err) {
      showSponsorErr(err);
      btn.disabled = false;
    }
  }

  // Sponsor event bindings
  document.querySelectorAll(".sponsor-subtab").forEach(function (btn) {
    btn.addEventListener("click", function () {
      setSponsorSubtab(btn.getAttribute("data-sponsor-tab"));
    });
  });

  $("sp-cfg-save-btn").addEventListener("click", saveSponsorConfig);
  $("sp-cfg-reload-btn").addEventListener("click", function () {
    loadSponsorOverviewAndConfig().catch(showSponsorErr);
  });

  document.querySelectorAll("[data-gen-preset]").forEach(function (btn) {
    btn.addEventListener("click", function () {
      document.querySelectorAll("[data-gen-preset]").forEach(function (b) { b.classList.remove("active"); });
      btn.classList.add("active");
      const val = btn.getAttribute("data-gen-preset");
      if (val !== "custom") $("sp-gen-days").value = val;
      else $("sp-gen-days").focus();
    });
  });

  $("sp-gen-submit").addEventListener("click", generateSponsorCodes);
  $("sp-gen-copy").addEventListener("click", async function () {
    const text = $("sp-gen-output").value;
    if (!text) return;
    try {
      await navigator.clipboard.writeText(text);
      showSponsorNotice("已复制全部激活码到剪贴板", false);
    } catch {
      $("sp-gen-output").select();
      showSponsorNotice("请按 Cmd/Ctrl+C 复制选中的激活码", false);
    }
  });

  function applySponsorCodeFilters() { state.sponsorCodesOffset = 0; loadSponsorCodes().catch(showSponsorErr); }
  $("sp-codes-apply").addEventListener("click", applySponsorCodeFilters);
  $("sp-codes-status").addEventListener("change", applySponsorCodeFilters);
  $("sp-codes-q").addEventListener("keydown", function (ev) { if (ev.key === "Enter") { ev.preventDefault(); applySponsorCodeFilters(); } });
  $("sp-codes-prev").addEventListener("click", function () { state.sponsorCodesOffset = Math.max(0, state.sponsorCodesOffset - state.sponsorCodesLimit); loadSponsorCodes().catch(showSponsorErr); });
  $("sp-codes-next").addEventListener("click", function () { if (state.sponsorCodesOffset + state.sponsorCodesLimit < state.sponsorCodesTotal) { state.sponsorCodesOffset += state.sponsorCodesLimit; loadSponsorCodes().catch(showSponsorErr); } });

  function applySponsorSubFilters() { state.sponsorSubsOffset = 0; loadSponsorSubscribers().catch(showSponsorErr); }
  $("sp-subs-apply").addEventListener("click", applySponsorSubFilters);
  $("sp-subs-status").addEventListener("change", applySponsorSubFilters);
  $("sp-subs-q").addEventListener("keydown", function (ev) { if (ev.key === "Enter") { ev.preventDefault(); applySponsorSubFilters(); } });
  $("sp-subs-prev").addEventListener("click", function () { state.sponsorSubsOffset = Math.max(0, state.sponsorSubsOffset - state.sponsorSubsLimit); loadSponsorSubscribers().catch(showSponsorErr); });
  $("sp-subs-next").addEventListener("click", function () { if (state.sponsorSubsOffset + state.sponsorSubsLimit < state.sponsorSubsTotal) { state.sponsorSubsOffset += state.sponsorSubsLimit; loadSponsorSubscribers().catch(showSponsorErr); } });
`;
