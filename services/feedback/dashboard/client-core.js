export const CLIENT_CORE_JS = String.raw`
  const state = {
    authenticated: __INITIAL_AUTH__,
    view: "overview",
    subtab: "events",
    theme: "system",
    trendMetric: "active_users",
    trendOverlayErrors: false,
    trendIndex: -1,
    trendHover: false,
    distDim: "version",
    selectedFeature: null,
    geoMode: "installs",
    selectedProvince: "",
    overviewData: null,
    featuresData: null,
    releasesData: null,
    geoData: null,
    eventsData: null,
    installsData: null,
    ipsData: null,
    eventsOffset: 0,
    eventsLimit: 50,
    eventsTotal: 0,
    installsOffset: 0,
    installsLimit: 50,
    installsTotal: 0,
    ipsOffset: 0,
    ipsLimit: 100,
    ipSearch: "",
    ipSort: "event_count",
    lastSuccessAt: null,
    reqSeq: 0,
    releasesSeq: 0,
    geoSeq: 0,
    eventsSeq: 0,
    installsSeq: 0,
    ipsSeq: 0,
    drawerSeq: 0,
    abort: null,
    releasesAbort: null,
    geoAbort: null,
    eventsAbort: null,
    installsAbort: null,
    ipsAbort: null,
    drawerAbort: null,
    pendingVersion: "",
    pendingInstallDrawer: "",
    sponsorSubtab: "config",
    sponsorSeq: 0,
    sponsorOverviewData: null,
    sponsorConfigData: null,
    sponsorCodesData: null,
    sponsorSubscribersData: null,
    sponsorCodesOffset: 0,
    sponsorCodesLimit: 50,
    sponsorCodesTotal: 0,
    sponsorSubsOffset: 0,
    sponsorSubsLimit: 50,
    sponsorSubsTotal: 0,
  };

  const METRIC_META = {
    active_users: { label: "活跃安装", unit: "台", isRate: false },
    new_installs: { label: "新增安装", unit: "台", isRate: false },
    events: { label: "事件量", unit: "条", isRate: false },
    sessions: { label: "会话数", unit: "次", isRate: false },
    error_events: { label: "报错事件", unit: "条", isRate: false, isBad: true },
    playback_error_rate: { label: "播放错误率", unit: "%", isRate: true, isBad: true },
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
    songs_tab: "单曲", single_platform: "指定平台",
    bluetooth_external: "蓝牙耳机/音箱",
    speaker_longform: "扬声器（长音频）",
    speaker_compat: "扬声器（兼容）",
    amll: "AMLL 歌词库", netease: "网易云", qq: "QQ 音乐", kugou: "酷狗",
    qishui: "汽水音乐", bodian: "波点音乐", plugin: "插件", lrclib: "LRCLIB",
    embedded: "内嵌歌词", offline_cache: "本地缓存", bilibili: "哔哩哔哩", netease_cloud: "网易云",
    standard: "标准音质", high: "高品质", lossless: "无损", hires: "Hi-Res",
    push: "推送", pull: "拉取", bidirectional: "双向",
    "0": "0 个", "1": "1 个", "2-3": "2–3 个", "4+": "4 个及以上", unknown: "未上报",
  };

  const EVENT_LABELS = {
    app_launch: "启动应用", session_end: "结束会话", playback_start: "开始播放",
    playback_complete: "播放完成", playback_error: "播放报错",
    watch_transfer_result: "手表传输", sync_result: "同步结果",
    plugin_action: "插件操作", search_executed: "搜索", lyrics_loaded: "歌词加载",
    update_prompt: "更新提示", feedback_funnel: "反馈漏斗",
  };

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
    watch_app_installed: "已装手表 App", icloud_sync_enabled: "开启 iCloud 同步",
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

  const FEATURE_EVENT_MAP = {
    playback: "playback_error", watch_transfer: "watch_transfer_result", sync: "sync_result",
    plugins: "plugin_action", search: "search_executed", lyrics: "lyrics_loaded",
    update_prompt: "update_prompt", feedback_funnel: "feedback_funnel",
  };

  const DONUT_COLORS = ["#10a390", "#3b82f6", "#f59e0b", "#8b5cf6", "#ec4899", "#64748b"];
  const MIN_SAMPLE = 10;

  function $(id) { return document.getElementById(id); }

  function clearNode(node) {
    while (node && node.firstChild) node.removeChild(node.firstChild);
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

  function fmtNum(n) {
    const v = Number(n || 0);
    return Number.isFinite(v) ? v.toLocaleString("zh-CN") : "0";
  }

  function fmtPct(r, digits) {
    const d = digits === undefined ? 1 : digits;
    const v = Number(r || 0);
    if (!Number.isFinite(v)) return "0%";
    return (v * 100).toFixed(d) + "%";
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
    if (diff < 60000) return "刚刚";
    if (diff < 3600000) return Math.floor(diff / 60000) + " 分钟前";
    if (diff < 86400000) return Math.floor(diff / 3600000) + " 小时前";
    return Math.floor(diff / 86400000) + " 天前";
  }

  function labelOf(key, rawFallback) {
    const k = key === null || key === undefined || key === "" ? "" : String(key);
    if (!k) return "未填写";
    if (Object.prototype.hasOwnProperty.call(LABELS, k)) return LABELS[k];
    if (Object.prototype.hasOwnProperty.call(CHANNEL_LABELS, k)) return CHANNEL_LABELS[k];
    if (rawFallback && Object.prototype.hasOwnProperty.call(LABELS, rawFallback)) return LABELS[rawFallback];
    return k;
  }

  function eventLabel(name) {
    return Object.prototype.hasOwnProperty.call(EVENT_LABELS, name) ? EVENT_LABELS[name] : (name || "未知事件");
  }

  function formatPropValue(key, value) {
    if (typeof value === "boolean") return value ? "是" : "否";
    if (Array.isArray(value)) {
      return value.length ? value.map((v) => (PROP_VALUE_KEYS.has(key) ? labelOf(v) : String(v))).join("、") : "无";
    }
    if (value === null || value === undefined || value === "") return "未填写";
    if (PROP_VALUE_KEYS.has(key)) return labelOf(value, String(value));
    return String(value);
  }

  function countFor(rows, key) {
    if (!Array.isArray(rows)) return 0;
    const hit = rows.find((r) => String(r.key || "") === key);
    return hit ? Number(hit.count || 0) : 0;
  }

  function tag(text, cls) {
    return el("span", { className: ("status-tag " + (cls || "")).trim() }, text);
  }

  function meter(rate, cls) {
    const track = el("div", { className: "meter" });
    const fill = el("div", { className: "meter-fill " + (cls || "good") });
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

  function failStatus(failures, sample) {
    if (!sample || sample <= 0) return { level: "insufficient", label: "暂无样本", rank: 0 };
    const s = statusFor(failures, sample);
    return s.level === "ok" ? { level: "ok", label: "无失败", rank: 0 } : s;
  }

  function rateMeter(rate) {
    const v = Number(rate);
    if (!Number.isFinite(v)) return "insufficient";
    return v >= 0.95 ? "good" : v >= 0.85 ? "warn" : "bad";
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

  function showLoadError(err) {
    setError("global-error", (err && err.message) || String(err));
  }

  function setLoading(on) {
    $("app-view").classList.toggle("is-loading", on);
    $("app-view").setAttribute("aria-busy", on ? "true" : "false");
    $("refresh-btn").disabled = on;
    $("refresh-btn").textContent = on ? "加载中…" : "刷新";
  }

  async function apiFetch(path, options) {
    const res = await fetch(path, Object.assign({ credentials: "same-origin" }, options || {}));
    if (res.status === 401) {
      showAuth(false);
      throw new Error("会话已过期，请重新登录");
    }
    const data = await res.json().catch(function () { return {}; });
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
    const ver = $("filter-version").value || state.pendingVersion || "all";
    if (ver && ver !== "all") params.set("version", ver);
    return params;
  }

  function applyTheme(theme) {
    const safe = theme === "light" || theme === "dark" ? theme : "system";
    state.theme = safe;
    if (safe === "system") {
      document.documentElement.removeAttribute("data-theme");
    } else {
      document.documentElement.setAttribute("data-theme", safe);
    }
    try { localStorage.setItem("goco_tl_theme", safe); } catch (e) {}
    const sw = $("theme-switch");
    if (sw) {
      sw.querySelectorAll("button").forEach(function (btn) {
        btn.classList.toggle("active", btn.getAttribute("data-theme") === safe);
      });
    }
  }

  function loadStoredTheme() {
    try {
      const saved = localStorage.getItem("goco_tl_theme");
      if (saved === "light" || saved === "dark" || saved === "system") {
        applyTheme(saved);
        return;
      }
    } catch (e) {}
    applyTheme("system");
  }

  function syncUrlFromState() {
    try {
      const params = new URLSearchParams();
      if (state.view && state.view !== "overview") params.set("view", state.view);
      const days = $("filter-days").value;
      const platform = $("filter-platform").value;
      const channel = $("filter-channel").value;
      const version = $("filter-version").value;
      if (days && days !== "30") params.set("days", days);
      if (platform && platform !== "all") params.set("platform", platform);
      if (channel && channel !== "prod") params.set("channel", channel);
      if (version && version !== "all") params.set("version", version);
      if (state.view === "inspect" && state.subtab && state.subtab !== "events") params.set("subtab", state.subtab);
      if (state.view === "sponsor" && state.sponsorSubtab && state.sponsorSubtab !== "config") params.set("sponsor_tab", state.sponsorSubtab);
      if (state.view === "stability" && state.selectedFeature) params.set("feature", state.selectedFeature);
      if (state.view === "users") {
        if (state.geoMode && state.geoMode !== "installs") params.set("geo_mode", state.geoMode);
        if (state.selectedProvince) params.set("province", state.selectedProvince);
      }
      const qs = params.toString();
      const target = location.pathname + (qs ? "?" + qs : "");
      history.replaceState(null, "", target);
    } catch (e) {}
  }

  function restoreStateFromUrl() {
    try {
      const params = new URLSearchParams(location.search);
      const v = params.get("view");
      if (v && ["overview", "releases", "stability", "users", "inspect", "sponsor"].includes(v)) state.view = v;
      const spTab = params.get("sponsor_tab");
      if (spTab && ["config", "generate", "codes", "subscribers"].includes(spTab)) state.sponsorSubtab = spTab;
      const days = params.get("days");
      if (days && ["7", "14", "30", "90", "365"].includes(days)) $("filter-days").value = days;
      const platform = params.get("platform");
      if (platform && ["all", "ios", "watchos"].includes(platform)) $("filter-platform").value = platform;
      const channel = params.get("channel");
      if (channel && ["prod", "all", "appstore", "testflight", "unknown", "debug"].includes(channel)) $("filter-channel").value = channel;
      const version = params.get("version");
      if (version && version !== "all") state.pendingVersion = version;
      const subtab = params.get("subtab");
      if (subtab && ["events", "installs", "ips"].includes(subtab)) state.subtab = subtab;
      const feature = params.get("feature");
      if (feature) state.selectedFeature = feature;
      const geoMode = params.get("geo_mode");
      if (geoMode === "active" || geoMode === "installs") state.geoMode = geoMode;
      const province = params.get("province");
      if (province) state.selectedProvince = province.toUpperCase();
      const install = params.get("install");
      if (install) state.pendingInstallDrawer = install.toLowerCase();
    } catch (e) {}
  }

  function updateVersionOptions(availableVersions) {
    const sel = $("filter-version");
    const desired = state.pendingVersion || sel.value || "all";
    clearNode(sel);
    sel.appendChild(el("option", { value: "all" }, "全部版本"));
    const list = Array.isArray(availableVersions) ? availableVersions : [];
    const seen = new Set(["all"]);
    for (const item of list) {
      const ver = String(item.version || "");
      if (!ver || seen.has(ver)) continue;
      seen.add(ver);
      sel.appendChild(el("option", { value: ver }, ver + " (" + fmtNum(item.count) + ")"));
    }
    if (desired && desired !== "all" && !seen.has(desired)) {
      sel.appendChild(el("option", { value: desired }, desired));
    }
    sel.value = desired || "all";
    state.pendingVersion = "";
  }

  function updateFilterNote() {
    const channel = $("filter-channel").value;
    const ver = $("filter-version").value;
    const parts = [];
    if (channel === "prod") parts.push("不含 Debug");
    else if (channel === "all") parts.push("含 Debug");
    else parts.push(CHANNEL_LABELS[channel] || channel);
    if (ver && ver !== "all") parts.push("v" + ver);
    $("filter-note").textContent = parts.join(" · ");
  }

  function buildBarList(rows, opts) {
    const o = opts || {};
    const wrap = el("div", { className: "bar-list" });
    if (!Array.isArray(rows) || rows.length === 0) {
      wrap.appendChild(el("div", { className: "empty-inline" }, o.emptyText || "暂无数据"));
      return wrap;
    }
    const limit = o.limit || 8;
    const shown = rows.slice(0, limit);
    const maxVal = Math.max(1, ...shown.map(function (r) { return Number(r.count || 0); }));
    const shareTotal = o.shareTotal || 0;
    for (const r of shown) {
      const count = Number(r.count || 0);
      const row = el("div", { className: "bar-row" });
      const raw = r.key === undefined || r.key === null ? "" : String(r.key);
      const keyLabel = o.translate === false ? (raw || "未填写") : labelOf(raw);
      row.appendChild(el("span", { className: "bar-key", title: raw || keyLabel }, keyLabel));
      const track = el("div", { className: "bar-track" });
      const toneCls = o.toneMap && o.toneMap[raw] ? (" " + o.toneMap[raw]) : (o.tone ? (" " + o.tone) : "");
      const fill = el("div", { className: "bar-fill" + toneCls });
      fill.style.width = Math.max(count > 0 ? 2 : 0, (count / maxVal) * 100).toFixed(2) + "%";
      track.appendChild(fill);
      row.appendChild(track);
      const valText = shareTotal > 0 ? (fmtNum(count) + " · " + fmtPct(count / shareTotal, 0)) : fmtNum(count);
      row.appendChild(el("span", { className: "bar-val" }, valText));
      wrap.appendChild(row);
    }
    return wrap;
  }

  function outcomeTones() {
    return { success: "good", failed: "bad", error: "bad", submit_failed: "bad", queued: "warn", miss: "warn", empty: "warn", stored: "good", hit: "good" };
  }
`;
