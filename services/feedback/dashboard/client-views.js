export const CLIENT_VIEWS_JS = String.raw`
  function healthFor(key, f) {
    const empty = function (label) {
      return {
        key: key, label: label, value: "—", rate: null, sample: 0, failures: 0,
        status: { level: "insufficient", label: "暂无样本", rank: 0 },
        foot: "所选范围暂无上报", meterCls: "insufficient",
      };
    };
    const data = f || {};
    if (key === "playback") {
      const pb = data.playback || {};
      const starts = Number(pb.starts || 0);
      const errors = Number(pb.errors || 0);
      const completes = Number(pb.completes || 0);
      if (!starts) return empty("起播成功率");
      const rate = Math.max(0, 1 - Number(pb.error_rate || 0));
      return {
        key: key, label: "起播成功率", value: fmtPct(rate), rate: rate, sample: starts, failures: errors,
        status: statusFor(errors, starts),
        foot: "起播 " + fmtNum(starts) + " · 完成 " + fmtNum(completes) + " · 报错 " + fmtNum(errors),
        meterCls: rateMeter(rate),
      };
    }
    if (key === "watch_transfer") {
      const wt = data.watch_transfer || {};
      const total = Number(wt.total || 0);
      const failed = Number(wt.failed || 0);
      if (!total) return empty("传表成功率");
      const rate = Number(wt.success_rate || 0);
      return {
        key: key, label: "传表成功率", value: fmtPct(rate), rate: rate, sample: total, failures: failed,
        status: failStatus(failed, total),
        foot: "入库 " + fmtNum(wt.stored) + " · 失败 " + fmtNum(failed) + " · 总计 " + fmtNum(total),
        meterCls: rateMeter(rate),
      };
    }
    if (key === "sync") {
      const sy = data.sync || {};
      const total = Number(sy.total || 0);
      const outcomes = sy.by_outcome || [];
      const success = countFor(outcomes, "success");
      const failed = countFor(outcomes, "failed");
      const queued = countFor(outcomes, "queued");
      if (!total) return empty("同步成功率");
      const effective = success + failed;
      if (!effective) {
        return { key: key, label: "同步成功率", value: "—", rate: null, sample: total, failures: 0, status: { level: "insufficient", label: "排队中", rank: 0 }, foot: "共 " + fmtNum(total) + " 次，全部排队中", meterCls: "insufficient" };
      }
      const rate = success / effective;
      return {
        key: key, label: "同步成功率", value: fmtPct(rate), rate: rate, sample: effective, failures: failed,
        status: failStatus(failed, effective),
        foot: "成功 " + fmtNum(success) + " · 失败 " + fmtNum(failed) + (queued ? " · 排队 " + fmtNum(queued) : ""),
        meterCls: rateMeter(rate),
      };
    }
    if (key === "lyrics") {
      const ly = data.lyrics || {};
      const total = Number(ly.total || 0);
      const outcomes = ly.by_outcome || [];
      const hit = countFor(outcomes, "hit");
      const errors = countFor(outcomes, "error");
      if (!total) return empty("歌词命中率");
      const rate = hit / total;
      return {
        key: key, label: "歌词命中率", value: fmtPct(rate), rate: rate, sample: total, failures: errors,
        status: statusFor(total - hit, total),
        foot: "命中 " + fmtNum(hit) + " · 报错 " + fmtNum(errors) + " · 总计 " + fmtNum(total),
        meterCls: rateMeter(rate),
      };
    }
    if (key === "search") {
      const sr = data.search || {};
      const total = Number(sr.total || 0);
      const outcomes = sr.by_result_status || [];
      const hit = countFor(outcomes, "hit");
      const errors = countFor(outcomes, "error");
      if (!total) return empty("搜索命中率");
      const rate = hit / total;
      return {
        key: key, label: "搜索命中率", value: fmtPct(rate), rate: rate, sample: total, failures: errors,
        status: statusFor(total - hit, total),
        foot: "命中 " + fmtNum(hit) + " · 报错 " + fmtNum(errors) + " · 总计 " + fmtNum(total),
        meterCls: rateMeter(rate),
      };
    }
    if (key === "plugins") {
      const pl = data.plugins || {};
      const total = Number(pl.total || 0);
      const outcomes = pl.by_outcome || [];
      const success = countFor(outcomes, "success");
      const failed = countFor(outcomes, "failed");
      if (!total) return empty("插件成功率");
      const effective = success + failed;
      const rate = effective > 0 ? success / effective : 0;
      return {
        key: key, label: "插件成功率", value: effective > 0 ? fmtPct(rate) : "—", rate: effective > 0 ? rate : null, sample: total, failures: failed,
        status: effective > 0 ? failStatus(failed, effective) : { level: "insufficient", label: "暂无结果", rank: 0 },
        foot: "成功 " + fmtNum(success) + " · 失败 " + fmtNum(failed) + " · 总计 " + fmtNum(total),
        meterCls: effective > 0 ? rateMeter(rate) : "insufficient",
      };
    }
    if (key === "update_prompt") {
      const up = data.update_prompt || {};
      const total = Number(up.total || 0);
      const clicked = countFor(up.by_action || [], "clicked_update");
      const outdated = countFor(up.by_outcome || [], "has_update");
      return {
        key: key, label: "更新提示触达", value: fmtNum(total), rate: null, sample: total, failures: 0,
        status: total > 0 ? { level: "ok", label: "有数据", rank: 0 } : { level: "insufficient", label: "暂无样本", rank: 0 },
        foot: total ? "点击更新 " + fmtNum(clicked) + " · 发现新版 " + fmtNum(outdated) : "所选范围暂无上报",
        meterCls: "insufficient",
      };
    }
    const fb = data.feedback_funnel || {};
    const total = Number(fb.total || 0);
    const failed = countFor(fb.by_action || [], "submit_failed");
    const submitted = countFor(fb.by_action || [], "submitted");
    return {
      key: key, label: "反馈漏斗", value: fmtNum(total), rate: null, sample: total, failures: failed,
      status: !total ? { level: "insufficient", label: "暂无样本", rank: 0 } : (failed > 0 ? failStatus(failed, total) : { level: "ok", label: "有数据", rank: 0 }),
      foot: total ? "已提交 " + fmtNum(submitted) + " · 提交失败 " + fmtNum(failed) : "所选范围暂无上报",
      meterCls: failed > 0 ? "bad" : "insufficient",
    };
  }

  function healthItems(features) {
    return FEATURE_META.map(function (meta) {
      return Object.assign({}, meta, healthFor(meta.key, features));
    });
  }

  function makeDeltaBadge(deltaObj, invertGood) {
    if (!deltaObj) return null;
    if (deltaObj.rate === null || deltaObj.rate === undefined) {
      if (deltaObj.current > 0 && deltaObj.previous === 0) {
        return el("span", { className: "delta-badge " + (invertGood ? "up-bad" : "up"), title: "上一周期为 0" }, "新增");
      }
      return null;
    }
    const r = Number(deltaObj.rate);
    const pct = Math.abs(r * 100).toFixed(r !== 0 && Math.abs(r) < 0.01 ? 1 : 0) + "%";
    if (r === 0) return el("span", { className: "delta-badge", title: "较上一周期持平" }, "持平");
    const isUp = r > 0;
    const cls = invertGood ? (isUp ? "up-bad" : "down-good") : (isUp ? "up" : "down");
    return el("span", { className: "delta-badge " + cls, title: "较上一周期 " + fmtNum(deltaObj.previous) + " → " + fmtNum(deltaObj.current) }, (isUp ? "↑ " : "↓ ") + pct);
  }

  function renderHealth(overview, features) {
    const k = (overview && overview.kpis) || {};
    const banner = $("health-banner");
    const grid = $("health-grid");
    clearNode(banner);
    clearNode(grid);
    const all = healthItems(features);
    const coreKeys = ["playback", "watch_transfer", "sync", "lyrics"];
    const core = all.filter(function (h) { return coreKeys.indexOf(h.key) !== -1; });
    const failedFeatures = all.filter(function (h) { return h.failures > 0; }).sort(function (a, b) { return b.failures - a.failures; });
    const severe = core.filter(function (h) { return h.status.level === "bad"; });
    const totalEvents = Number(k.total_events || 0);
    const totalInstalls = Number(k.total_installs || 0);

    banner.className = "health-banner";
    let tone = "neutral";
    let title = "";
    let desc = "";
    if (totalEvents === 0 && totalInstalls === 0) {
      title = "当前筛选条件下还没有遥测数据";
      desc = "可尝试将渠道切换到「全部渠道」或放宽时间范围与版本号。";
    } else if (severe.length > 0) {
      tone = "bad";
      title = "发现 " + severe.length + " 项核心链路异常";
      desc = severe.map(function (h) { return h.title + " " + h.label + " " + h.value; }).join("；") + "。建议先到「功能稳定性」排查主因。";
    } else if (failedFeatures.length > 0) {
      tone = "warn";
      title = "无大面积异常，有 " + failedFeatures.length + " 项记录到失败或报错";
      desc = failedFeatures.slice(0, 4).map(function (h) { return h.title + " " + fmtNum(h.failures) + " 次" + (h.sample < MIN_SAMPLE ? "（样本较少）" : ""); }).join("；") + "。";
    } else if (core.some(function (h) { return h.sample > 0 && h.sample < MIN_SAMPLE; })) {
      title = "链路暂无报错，当前样本量较少";
      desc = "区间共 " + fmtNum(totalEvents) + " 条事件；样本达到 " + MIN_SAMPLE + " 次后更便于观察波动。";
    } else {
      tone = "good";
      title = "所选范围内未发现失败或异常";
      desc = "播放、传表、同步与歌词核心链路运行平稳。";
    }
    banner.classList.add(tone);
    const copy = el("div", { className: "health-copy" });
    copy.appendChild(el("h2", null, title));
    copy.appendChild(el("p", null, desc));
    banner.appendChild(copy);
    if (failedFeatures.length > 0 || severe.length > 0) {
      const jump = el("button", { type: "button", className: "btn secondary small" }, "查看异常项 →");
      jump.addEventListener("click", function () {
        const first = failedFeatures[0] || severe[0];
        if (first) selectFeature(first.key);
        setView("stability");
      });
      banner.appendChild(jump);
    }

    core.forEach(function (h) {
      const card = el("button", { type: "button", className: "health-card", "data-feature": h.key });
      card.addEventListener("click", function () { selectFeature(h.key); setView("stability"); });
      const head = el("div", { className: "health-card-head" });
      head.appendChild(el("span", null, h.title));
      head.appendChild(tag(h.status.label, h.status.level));
      card.appendChild(head);
      const val = el("div", { className: "health-value" });
      val.appendChild(el("span", { className: "big" }, h.value));
      val.appendChild(el("span", { className: "unit" }, h.label));
      card.appendChild(val);
      card.appendChild(meter(h.rate, h.meterCls));
      card.appendChild(el("div", { className: "health-foot" }, h.foot));
      grid.appendChild(card);
    });

    const attention = all.filter(function (i) { return i.status.rank > 0; }).length;
    const badge = $("nav-attention-badge");
    if (attention > 0) {
      badge.textContent = String(attention);
      badge.classList.remove("hidden");
    } else {
      badge.classList.add("hidden");
    }
  }

  function renderKpiGrid(overview) {
    const wrap = $("kpi-grid");
    clearNode(wrap);
    const k = overview.kpis || {};
    const d = overview.deltas || {};
    const trend = Array.isArray(overview.daily_trend) ? overview.daily_trend : [];

    const cards = [
      { label: "今日活跃 (DAU)", value: fmtNum(k.dau), sub: "WAU " + fmtNum(k.wau) + " · MAU " + fmtNum(k.mau), delta: d.active_users, spark: trend.map(function (r) { return r.active_users; }), tone: "good" },
      { label: "累计安装", value: fmtNum(k.total_installs), sub: "区间新增 " + fmtNum(k.new_installs_in_range), delta: null, spark: trend.map(function (r) { return r.new_installs; }), tone: "good" },
      { label: "区间新增安装", value: fmtNum(k.new_installs_in_range), sub: "较上期对比", delta: d.new_installs, spark: trend.map(function (r) { return r.new_installs; }), tone: "good" },
      { label: "区间事件量", value: fmtNum(k.total_events), sub: "较上期对比", delta: d.events, spark: trend.map(function (r) { return r.events; }), tone: "good" },
      { label: "区间报错事件", value: fmtNum(k.error_events_in_range), sub: "含播放/传表/同步/提交失败", delta: d.error_events, spark: trend.map(function (r) { return r.error_events; }), tone: "bad", invert: true },
    ];

    cards.forEach(function (c) {
      const card = el("div", { className: "card kpi-card" });
      const top = el("div", { className: "kpi-top" });
      top.appendChild(el("span", { className: "kpi-label" }, c.label));
      const db = makeDeltaBadge(c.delta, c.invert);
      if (db) top.appendChild(db);
      card.appendChild(top);
      card.appendChild(el("div", { className: "kpi-value" }, c.value));
      card.appendChild(el("div", { className: "kpi-sub" }, c.sub));
      const spBox = el("div", { className: "sparkline-box" });
      spBox.appendChild(renderSparklineSvg(c.spark, c.tone));
      card.appendChild(spBox);
      wrap.appendChild(card);
    });
  }

  function renderOverviewGeoSummary(overview) {
    const host = $("overview-geo-summary");
    clearNode(host);
    const geo = overview.geo_summary || {};
    const total = Number(geo.total || 0);
    if (!total) {
      host.appendChild(el("div", { className: "empty-state" }, "暂无地域上报数据"));
      return;
    }

    const nums = el("div", { className: "geo-summary-nums", style: "margin-bottom:14px" });
    [
      ["中国（含港澳台）", fmtNum(geo.china_total) + " · " + fmtPct(Number(geo.china_total || 0) / total, 0)],
      ["海外地区", fmtNum(geo.overseas_total) + " · " + fmtPct(Number(geo.overseas_total || 0) / total, 0)],
      ["未识别地区", fmtNum(geo.unknown_total)],
    ].forEach(function (pair) {
      const box = el("div", { className: "geo-mini-stat" });
      box.appendChild(el("span", null, pair[0]));
      box.appendChild(el("strong", null, pair[1]));
      nums.appendChild(box);
    });
    host.appendChild(nums);

    const topProvs = Array.isArray(geo.top_provinces) ? geo.top_provinces : [];
    if (topProvs.length > 0) {
      host.appendChild(el("div", { className: "small muted", style: "margin-bottom:8px" }, "中国省份 Top " + topProvs.length + "（点击在热力图中下钻）"));
      const maxC = Math.max(1, ...topProvs.map(function (p) { return Number(p.count || 0); }));
      topProvs.forEach(function (p) {
        const btn = el("button", { type: "button", className: "geo-rank-btn" });
        btn.appendChild(el("span", null, p.name));
        const track = el("div", { className: "bar-track" });
        const fill = el("div", { className: "bar-fill" });
        fill.style.width = Math.max(3, (Number(p.count || 0) / maxC) * 100) + "%";
        track.appendChild(fill);
        btn.appendChild(track);
        btn.appendChild(el("span", { className: "num muted small" }, fmtNum(p.count) + " (" + fmtPct(p.share, 0) + ")"));
        btn.addEventListener("click", function () {
          state.selectedProvince = p.code;
          setView("users");
        });
        host.appendChild(btn);
      });
    } else {
      host.appendChild(el("div", { className: "empty-inline" }, "暂无已识别的中国省份数据"));
    }
  }

  function buildIssues(features) {
    const issues = [];
    const f = features || {};
    const pb = f.playback || {};
    if (Number(pb.errors || 0) > 0) {
      const top = (pb.top_error_categories || [])[0];
      issues.push({ feature: "playback", title: "播放报错 " + fmtNum(pb.errors) + " 次", detail: "起播 " + fmtNum(pb.starts) + " 次，错误率 " + fmtPct(pb.error_rate) + (top ? " · 主因：" + labelOf(top.key) + "（" + fmtNum(top.count) + "）" : "") });
    }
    const wt = f.watch_transfer || {};
    if (Number(wt.failed || 0) > 0) {
      const top = (wt.by_failure_reason || [])[0];
      issues.push({ feature: "watch_transfer", title: "手表传输失败 " + fmtNum(wt.failed) + " 次", detail: "成功 " + fmtNum(wt.stored) + " / 总计 " + fmtNum(wt.total) + (top ? " · 主因：" + labelOf(top.key) + "（" + fmtNum(top.count) + "）" : "") });
    }
    const sy = f.sync || {};
    const syncFailed = countFor(sy.by_outcome, "failed");
    if (syncFailed > 0) {
      const top = (sy.by_error_category || [])[0];
      issues.push({ feature: "sync", title: "同步失败 " + fmtNum(syncFailed) + " 次", detail: "同步总计 " + fmtNum(sy.total) + " 次" + (top ? " · 主因：" + labelOf(top.key) + "（" + fmtNum(top.count) + "）" : "") });
    }
    const ly = f.lyrics || {};
    const lErr = countFor(ly.by_outcome, "error");
    const lMiss = countFor(ly.by_outcome, "miss");
    if (lErr > 0 || lMiss > 0) {
      issues.push({ feature: "lyrics", title: "歌词" + (lErr ? "报错 " + fmtNum(lErr) + " 次" : "") + (lErr && lMiss ? "、" : "") + (lMiss ? "未找到 " + fmtNum(lMiss) + " 次" : ""), detail: "总计 " + fmtNum(ly.total) + " 次，命中 " + fmtNum(countFor(ly.by_outcome, "hit")) + " 次" });
    }
    const pl = f.plugins || {};
    const plFail = countFor(pl.by_outcome, "failed");
    if (plFail > 0) {
      const top = (pl.top_plugins || []).filter(function (p) { return Number(p.failed_count || 0) > 0; })[0];
      issues.push({ feature: "plugins", title: "插件操作失败 " + fmtNum(plFail) + " 次", detail: "总计 " + fmtNum(pl.total) + " 次" + (top ? " · " + top.plugin_id + "（" + fmtNum(top.failed_count) + "）" : "") });
    }
    const fb = f.feedback_funnel || {};
    const fbFail = countFor(fb.by_action, "submit_failed");
    if (fbFail > 0) issues.push({ feature: "feedback_funnel", title: "反馈提交失败 " + fmtNum(fbFail) + " 次", detail: "反馈事件 " + fmtNum(fb.total) + " 条" });
    return issues;
  }

  function renderOverviewIssues(features) {
    const wrap = $("overview-issues");
    clearNode(wrap);
    const issues = buildIssues(features);
    if (issues.length === 0) {
      const empty = el("div", { className: "empty-state" });
      empty.appendChild(el("strong", null, "所选范围内没有失败或报错"));
      empty.appendChild(el("span", null, "可在「功能稳定性」查看各模块上报量。"));
      wrap.appendChild(empty);
      return;
    }
    issues.forEach(function (issue) {
      const row = el("button", { type: "button", className: "issue-row" });
      row.addEventListener("click", function () { selectFeature(issue.feature); setView("stability"); });
      const main = el("div", { style: "min-width:0" });
      main.appendChild(el("div", { style: "font-weight:600" }, issue.title));
      main.appendChild(el("div", { className: "issue-row-detail" }, issue.detail));
      row.appendChild(main);
      row.appendChild(el("span", { className: "muted small" }, "排查 →"));
      wrap.appendChild(row);
    });
  }

  function renderOverview() {
    if (!state.overviewData) return;
    renderHealth(state.overviewData, state.featuresData || {});
    renderKpiGrid(state.overviewData);
    renderTrendChart(state.overviewData);
    renderOverviewGeoSummary(state.overviewData);
    if (state.featuresData) renderOverviewIssues(state.featuresData);
  }

  function renderReleases() {
    const data = state.releasesData;
    const tbody = $("releases-body");
    if (!data) return;
    renderAdoptionChart($("adoption-chart"), $("adoption-legend"), data.daily_adoption || {});

    clearNode(tbody);
    const versions = Array.isArray(data.versions) ? data.versions : [];
    const totalActive = versions.reduce(function (s, v) { return s + Number(v.active_users || 0); }, 0);
    $("releases-meta").textContent = "共 " + versions.length + " 个版本";
    if (versions.length === 0) {
      const tr = el("tr");
      tr.appendChild(el("td", { colspan: "8", className: "skeleton" }, "暂无版本数据"));
      tbody.appendChild(tr);
    } else {
      versions.forEach(function (v) {
        const tr = el("tr", { className: "clickable" });
        tr.addEventListener("click", function () { openReleaseDrawer(v); });
        tr.appendChild(el("td", { className: "mono", style: "font-weight:650" }, v.version || "未知"));
        tr.appendChild(el("td", { className: "num" }, fmtNum(v.total_installs)));
        tr.appendChild(el("td", { className: "num" }, fmtNum(v.active_users)));
        tr.appendChild(el("td", { className: "num muted" }, totalActive > 0 ? fmtPct(Number(v.active_users || 0) / totalActive) : "—"));
        const pbTd = el("td", { className: "num" });
        if (v.playback_starts > 0) {
          pbTd.appendChild(document.createTextNode(fmtNum(v.playback_starts) + " / "));
          pbTd.appendChild(el("span", { className: v.playback_error_rate >= 0.1 ? "text-bad" : "" }, fmtPct(v.playback_error_rate)));
        } else pbTd.textContent = "—";
        tr.appendChild(pbTd);
        const wtTd = el("td", { className: "num" });
        wtTd.textContent = v.watch_transfer_total > 0 ? fmtPct(v.watch_transfer_success_rate) : "—";
        if (v.watch_transfer_total > 0 && v.watch_transfer_success_rate < 0.85) wtTd.className = "num text-bad";
        tr.appendChild(wtTd);
        tr.appendChild(el("td", { className: "num col-optional" + (v.sync_failed > 0 ? " text-bad" : "") }, fmtNum(v.sync_failed)));
        tr.appendChild(el("td", { className: "small muted col-optional" }, v.last_seen_at ? relativeTime(v.last_seen_at) : "—"));
        tbody.appendChild(tr);
      });
    }

    // Overall D1/D7/D30 cards
    const retWrap = $("retention-cards");
    clearNode(retWrap);
    const ret = (state.overviewData && state.overviewData.retention) || {};
    [["D1 次日留存", "d1", "首装次日回访"], ["D7 留存", "d7", "首装第 7 天回访"], ["D30 留存", "d30", "首装第 30 天回访"]].forEach(function (def) {
      const r = ret[def[1]] || { eligible: 0, retained: 0, rate: 0 };
      const card = el("div", { className: "card ret-card" });
      const head = el("div", { className: "ret-card-head" });
      head.appendChild(el("span", { className: "small muted", style: "font-weight:600" }, def[0]));
      head.appendChild(el("span", { className: "ret-card-val" }, r.eligible > 0 ? fmtPct(r.rate) : "—"));
      card.appendChild(head);
      card.appendChild(meter(r.eligible > 0 ? r.rate : 0, r.eligible > 0 ? (r.rate >= 0.2 ? "good" : "warn") : "insufficient"));
      card.appendChild(el("div", { className: "small muted", style: "margin-top:8px" }, r.eligible > 0 ? (fmtNum(r.retained) + " / " + fmtNum(r.eligible) + " 台回访 · " + def[2]) : "尚无满周期队列"));
      retWrap.appendChild(card);
    });

    $("cohort-desc").textContent = (data.cohort_mode === "week" ? "按周聚合的" : "按日聚合的") + "首次安装队列在 D+1 / D+3 / D+7 / D+14 / D+30 的回访比例；未满周期显示 —";
    renderRetentionHeatmap($("cohort-heatmap"), data.cohorts || []);
  }

  function defaultFeatureKey(features) {
    const items = healthItems(features);
    const scored = items.map(function (h, idx) { return Object.assign({}, h, { idx: idx }); })
      .sort(function (a, b) { return (b.failures - a.failures) || (b.status.rank - a.status.rank) || (a.idx - b.idx); });
    return scored[0].key;
  }

  function selectFeature(key) {
    state.selectedFeature = key;
    if (state.featuresData) renderStability();
    syncUrlFromState();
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
    boxes.forEach(function (b) { grid.appendChild(b); });
    return grid;
  }

  function subsection(title, node, full) {
    const sec = el("div", { className: "subsection" + (full ? " detail-full" : "") });
    sec.appendChild(el("h3", null, title));
    sec.appendChild(node);
    return sec;
  }

  function simpleTable(headers, rows, emptyText) {
    const wrap = el("div", { className: "table-scroll" });
    const tbl = el("table");
    const thead = el("thead");
    const hr = el("tr");
    headers.forEach(function (h) { hr.appendChild(el("th", { scope: "col", className: h.num ? "num" : "" }, h.label || h)); });
    thead.appendChild(hr);
    tbl.appendChild(thead);
    const tb = el("tbody");
    if (!rows || rows.length === 0) {
      const tr = el("tr");
      tr.appendChild(el("td", { colspan: String(headers.length), className: "muted small" }, emptyText || "暂无数据"));
      tb.appendChild(tr);
    } else {
      rows.forEach(function (r) {
        const tr = el("tr");
        r.forEach(function (c) {
          const td = el("td", { className: c && c.className ? c.className : "" });
          if (c && c.node) td.appendChild(c.node);
          else td.textContent = c && c.text !== undefined ? c.text : (c === null || c === undefined ? "-" : String(c));
          tr.appendChild(td);
        });
        tb.appendChild(tr);
      });
    }
    tbl.appendChild(tb);
    wrap.appendChild(tbl);
    return wrap;
  }

  function renderStability() {
    const features = state.featuresData;
    if (!features) return;
    if (!state.selectedFeature) state.selectedFeature = defaultFeatureKey(features);
    const items = healthItems(features);

    const rail = $("feature-list");
    clearNode(rail);
    items.forEach(function (item) {
      const btn = el("button", { type: "button", className: "feature-item" + (item.key === state.selectedFeature ? " active" : "") });
      btn.addEventListener("click", function () { selectFeature(item.key); });
      const left = el("div", { className: "feature-item-left" });
      left.appendChild(el("span", { className: "dot " + item.status.level }));
      const txt = el("div");
      txt.appendChild(el("div", { className: "feature-item-title" }, item.title));
      txt.appendChild(el("div", { className: "feature-item-sub" }, item.sample > 0 ? (fmtNum(item.sample) + " 次上报" + (item.failures ? " · " + fmtNum(item.failures) + " 失败" : "")) : "暂无上报"));
      left.appendChild(txt);
      btn.appendChild(left);
      btn.appendChild(tag(item.status.label, item.status.level));
      rail.appendChild(btn);
    });

    const summary = $("stability-summary");
    clearNode(summary);
    const c1 = el("span", { className: "chip-stat" });
    c1.appendChild(el("strong", null, String(items.filter(function (i) { return i.failures > 0; }).length)));
    c1.appendChild(document.createTextNode("项有失败/报错"));
    const c2 = el("span", { className: "chip-stat" });
    c2.appendChild(el("strong", null, fmtNum(items.reduce(function (s, i) { return s + i.sample; }, 0))));
    c2.appendChild(document.createTextNode("次功能事件"));
    summary.appendChild(c1);
    summary.appendChild(c2);

    const box = $("feature-detail");
    clearNode(box);
    const key = state.selectedFeature;
    const def = FEATURE_META.find(function (m) { return m.key === key; }) || FEATURE_META[0];
    const health = healthFor(key, features);

    const hero = el("div", { className: "detail-hero" });
    const left = el("div");
    left.appendChild(el("h2", null, def.title));
    left.appendChild(el("div", { className: "section-desc" }, def.desc));
    hero.appendChild(left);
    const right = el("div", { style: "display:flex;align-items:center;gap:8px;flex-wrap:wrap" });
    right.appendChild(tag(health.status.label, health.status.level));
    const jump = el("button", { type: "button", className: "btn secondary small" }, "查看相关事件");
    jump.addEventListener("click", function () {
      $("ev-name").value = FEATURE_EVENT_MAP[key] || "";
      $("ev-ip").value = "";
      $("ev-install").value = "";
      state.eventsOffset = 0;
      setView("inspect");
      setSubtab("events");
      loadEvents().catch(showLoadError);
    });
    right.appendChild(jump);
    hero.appendChild(right);
    box.appendChild(hero);

    if (health.sample === 0) {
      const empty = el("div", { className: "empty-state", style: "margin-top:20px" });
      empty.appendChild(el("strong", null, "所选范围内暂无" + def.title + "事件"));
      empty.appendChild(el("span", null, "请尝试放宽时间范围、平台、渠道或版本筛选。"));
      box.appendChild(empty);
      return;
    }

    const wrap = el("div", { className: "detail-grid", style: "margin-top:16px" });
    if (key === "playback") {
      const pb = features.playback || {};
      wrap.appendChild(statGrid([
        statBox("开始播放", fmtNum(pb.starts)),
        statBox("完成播放", fmtNum(pb.completes), "完成率 " + (pb.starts ? fmtPct(pb.completion_rate) : "—")),
        statBox("报错", fmtNum(pb.errors), pb.starts ? "错误率 " + fmtPct(pb.error_rate) : "暂无样本"),
      ]));
      wrap.appendChild(subsection("来源平台", buildBarList(pb.by_source_platform)));
      wrap.appendChild(subsection("传输模式", buildBarList(pb.by_delivery_mode)));
      wrap.appendChild(subsection("实际音质", buildBarList(pb.by_served_quality)));
      wrap.appendChild(subsection("高频错误分类", buildBarList(pb.top_error_categories, { emptyText: "区间无播放报错", tone: "bad" }), true));
    } else if (key === "watch_transfer") {
      const wt = features.watch_transfer || {};
      wrap.appendChild(statGrid([
        statBox("传输总计", fmtNum(wt.total)),
        statBox("成功入库", fmtNum(wt.stored), "成功率 " + (wt.total ? fmtPct(wt.success_rate) : "—")),
        statBox("失败", fmtNum(wt.failed)),
      ]));
      const rows = (wt.by_channel || []).map(function (r) {
        return [labelOf(r.key), { text: fmtNum(r.total), className: "num" }, { text: fmtNum(r.stored), className: "num" }, { text: fmtNum(r.failed), className: "num" }, { text: r.total ? fmtPct(r.stored / r.total) : "—", className: "num" }];
      });
      wrap.appendChild(subsection("按传输通道", simpleTable([{ label: "通道" }, { label: "总计", num: true }, { label: "成功", num: true }, { label: "失败", num: true }, { label: "成功率", num: true }], rows), true));
      wrap.appendChild(subsection("失败原因", buildBarList(wt.by_failure_reason, { emptyText: "区间无传输失败", tone: "bad" })));
      wrap.appendChild(subsection("结果分布", buildBarList(wt.by_outcome, { shareTotal: wt.total, toneMap: outcomeTones() })));
    } else if (key === "sync") {
      const sy = features.sync || {};
      const o = sy.by_outcome || [];
      wrap.appendChild(statGrid([
        statBox("同步总计", fmtNum(sy.total)),
        statBox("成功", fmtNum(countFor(o, "success"))),
        statBox("失败", fmtNum(countFor(o, "failed"))),
        statBox("排队", fmtNum(countFor(o, "queued"))),
      ]));
      wrap.appendChild(subsection("结果分布", buildBarList(o, { shareTotal: sy.total, toneMap: outcomeTones() })));
      wrap.appendChild(subsection("同步类型", buildBarList(sy.by_sync_type)));
      const byType = {};
      (sy.by_type_outcome || []).forEach(function (r) {
        if (!byType[r.sync_type]) byType[r.sync_type] = {};
        byType[r.sync_type][r.outcome] = Number(r.count || 0);
      });
      const crossRows = Object.keys(byType).map(function (t) {
        const c = byType[t];
        return [labelOf(t), { text: fmtNum(c.success || 0), className: "num" }, { text: fmtNum(c.queued || 0), className: "num" }, { text: fmtNum(c.failed || 0), className: "num" }];
      });
      wrap.appendChild(subsection("类型 × 结果", simpleTable([{ label: "类型" }, { label: "成功", num: true }, { label: "排队", num: true }, { label: "失败", num: true }], crossRows), true));
      wrap.appendChild(subsection("失败错误分类", buildBarList(sy.by_error_category, { emptyText: "区间无同步失败", tone: "bad" }), true));
    } else if (key === "plugins") {
      const pl = features.plugins || {};
      const o = pl.by_outcome || [];
      wrap.appendChild(statGrid([statBox("操作总数", fmtNum(pl.total)), statBox("成功", fmtNum(countFor(o, "success"))), statBox("失败", fmtNum(countFor(o, "failed")))]));
      wrap.appendChild(subsection("结果分布", buildBarList(o, { shareTotal: pl.total, toneMap: outcomeTones() })));
      wrap.appendChild(subsection("动作分布", buildBarList(pl.by_action)));
      const rows = (pl.top_plugins || []).map(function (p) {
        return [{ node: el("span", { className: "mono" }, p.plugin_id || "-") }, { node: el("span", { className: "mono" }, p.plugin_version || "-") }, labelOf(p.plugin_origin), { text: fmtNum(p.count), className: "num" }, { text: fmtNum(p.failed_count), className: "num" + (p.failed_count > 0 ? " text-bad" : "") }];
      });
      wrap.appendChild(subsection("插件明细", simpleTable([{ label: "插件 ID" }, { label: "版本" }, { label: "来源" }, { label: "总计", num: true }, { label: "失败", num: true }], rows), true));
    } else if (key === "search") {
      const sr = features.search || {};
      const o = sr.by_result_status || [];
      wrap.appendChild(statGrid([statBox("搜索次数", fmtNum(sr.total)), statBox("命中", fmtNum(countFor(o, "hit"))), statBox("无结果", fmtNum(countFor(o, "empty"))), statBox("报错", fmtNum(countFor(o, "error")))]));
      wrap.appendChild(subsection("结果状态", buildBarList(o, { shareTotal: sr.total, toneMap: outcomeTones() })));
      wrap.appendChild(subsection("耗时分布", buildBarList(sr.by_latency_bucket)));
    } else if (key === "lyrics") {
      const ly = features.lyrics || {};
      const o = ly.by_outcome || [];
      wrap.appendChild(statGrid([statBox("加载次数", fmtNum(ly.total)), statBox("命中", fmtNum(countFor(o, "hit"))), statBox("未找到", fmtNum(countFor(o, "miss"))), statBox("报错", fmtNum(countFor(o, "error")))]));
      wrap.appendChild(subsection("加载结果", buildBarList(o, { shareTotal: ly.total, toneMap: outcomeTones() })));
      wrap.appendChild(subsection("命中来源", buildBarList(ly.by_resolved_source)));
      wrap.appendChild(subsection("耗时分布", buildBarList(ly.by_latency_bucket)));
    } else if (key === "update_prompt") {
      const up = features.update_prompt || {};
      const a = up.by_action || [];
      wrap.appendChild(statGrid([statBox("事件总数", fmtNum(up.total)), statBox("点击更新", fmtNum(countFor(a, "clicked_update"))), statBox("稍后提醒", fmtNum(countFor(a, "postponed"))), statBox("跳过", fmtNum(countFor(a, "skipped")))]));
      wrap.appendChild(subsection("动作分布", buildBarList(a, { shareTotal: up.total })));
      wrap.appendChild(subsection("更新渠道", buildBarList(up.by_channel)));
      wrap.appendChild(subsection("结果", buildBarList(up.by_outcome)));
    } else {
      const fb = features.feedback_funnel || {};
      const a = fb.by_action || [];
      wrap.appendChild(statGrid([statBox("漏斗事件", fmtNum(fb.total)), statBox("打开中心", fmtNum(countFor(a, "center_opened"))), statBox("提交成功", fmtNum(countFor(a, "submitted"))), statBox("提交失败", fmtNum(countFor(a, "submit_failed")))]));
      wrap.appendChild(subsection("动作分布", buildBarList(a, { shareTotal: fb.total, toneMap: outcomeTones() })));
      wrap.appendChild(subsection("分类分布", buildBarList(fb.by_category)));
    }
    box.appendChild(wrap);
  }

  function renderGeoSection() {
    const geo = state.geoData;
    if (!geo) return;
    $("geo-mode-switch").querySelectorAll("button").forEach(function (btn) {
      btn.classList.toggle("active", btn.getAttribute("data-geo-mode") === state.geoMode);
    });
    const clearBtn = $("geo-clear-province");
    clearBtn.classList.toggle("hidden", !state.selectedProvince);

    renderChinaMapHeatmap(
      $("china-map-stage"),
      $("china-map-tooltip"),
      $("geo-quick-regions"),
      geo,
      function (provCode) {
        state.selectedProvince = provCode || "";
        syncUrlFromState();
        loadGeo().catch(showLoadError);
      },
    );

    const side = $("geo-side-panel");
    clearNode(side);
    const totals = geo.totals || {};
    const modeLabel = state.geoMode === "active" ? "区间活跃" : "累计安装";

    const head = el("div", { className: "geo-side-head" });
    const titleText = geo.province_name ? (geo.province_name + " · 下钻明细") : ("全国分布汇总（" + modeLabel + "）");
    head.appendChild(el("h3", { style: "margin:0;font-size:15px" }, titleText));
    if (geo.province) {
      const back = el("button", { type: "button", className: "link-btn small" }, "← 返回全国");
      back.addEventListener("click", function () {
        state.selectedProvince = "";
        syncUrlFromState();
        loadGeo().catch(showLoadError);
      });
      head.appendChild(back);
    }
    side.appendChild(head);

    const nums = el("div", { className: "geo-summary-nums" });
    if (geo.province) {
      [
        ["该省" + modeLabel, fmtNum(totals.selected_total)],
        ["占全国", totals.china_total > 0 ? fmtPct(totals.selected_total / totals.china_total) : "0%"],
        ["占总计", totals.total > 0 ? fmtPct(totals.selected_total / totals.total) : "0%"],
      ].forEach(function (pair) {
        const b = el("div", { className: "geo-mini-stat" });
        b.appendChild(el("span", null, pair[0]));
        b.appendChild(el("strong", null, pair[1]));
        nums.appendChild(b);
      });
    } else {
      [
        ["中国（含港澳台）", fmtNum(totals.china_total)],
        ["海外国家/地区", fmtNum(totals.overseas_total)],
        ["未知", fmtNum(totals.unknown_total)],
      ].forEach(function (pair) {
        const b = el("div", { className: "geo-mini-stat" });
        b.appendChild(el("span", null, pair[0]));
        b.appendChild(el("strong", null, pair[1]));
        nums.appendChild(b);
      });
    }
    side.appendChild(nums);

    if (!geo.province) {
      const topProvs = (geo.provinces || []).filter(function (p) { return p.count > 0; }).slice(0, 8);
      if (topProvs.length > 0) {
        const sec = el("div");
        sec.appendChild(el("h4", { style: "font-size:12.5px;color:var(--muted);margin:0 0 6px" }, "中国省份排行"));
        const maxC = Math.max(1, topProvs[0].count);
        topProvs.forEach(function (p) {
          const btn = el("button", { type: "button", className: "geo-rank-btn" });
          btn.appendChild(el("span", null, p.short_name));
          const track = el("div", { className: "bar-track" });
          const fill = el("div", { className: "bar-fill" });
          fill.style.width = Math.max(3, (p.count / maxC) * 100) + "%";
          track.appendChild(fill);
          btn.appendChild(track);
          btn.appendChild(el("span", { className: "num small muted" }, fmtNum(p.count)));
          btn.addEventListener("click", function () {
            state.selectedProvince = p.code;
            syncUrlFromState();
            loadGeo().catch(showLoadError);
          });
          sec.appendChild(btn);
        });
        side.appendChild(sec);
      }
      if (geo.china_unknown > 0) {
        side.appendChild(el("div", { className: "small muted" }, "另有 " + fmtNum(geo.china_unknown) + " 台定位在中国但未细分省份。"));
      }
    }

    // Cities panel (national Top 10 or selected province Top 12)
    const cityRows = (geo.cities || []).slice(0, geo.province ? 12 : 8).map(function (c) {
      return { key: geo.province ? c.city : (c.province_name + " · " + c.city), count: c.count };
    });
    const citySec = el("div");
    citySec.appendChild(el("h4", { style: "font-size:12.5px;color:var(--muted);margin:0 0 8px" }, geo.province ? "省内城市排行" : "热门城市 Top " + Math.max(cityRows.length, 0)));
    citySec.appendChild(buildBarList(cityRows, { translate: false, emptyText: "暂无城市级定位数据" }));
    side.appendChild(citySec);

    if (geo.province) {
      const ispSec = el("div");
      ispSec.appendChild(el("h4", { style: "font-size:12.5px;color:var(--muted);margin:0 0 8px" }, "省内运营商排行"));
      ispSec.appendChild(buildBarList((geo.as_orgs || []).slice(0, 8), { translate: false, emptyText: "暂无运营商数据" }));
      side.appendChild(ispSec);
    } else {
      const ovRows = (geo.overseas_countries || []).slice(0, 8).map(function (c) {
        return { key: c.name + (c.name !== c.code ? " (" + c.code + ")" : ""), count: c.count };
      });
      const ovSec = el("div");
      ovSec.appendChild(el("h4", { style: "font-size:12.5px;color:var(--muted);margin:0 0 8px" }, "海外国家 / 地区"));
      ovSec.appendChild(buildBarList(ovRows, { translate: false, emptyText: "暂无海外用户上报" }));
      side.appendChild(ovSec);
    }
  }

  function renderEcosystem(overview) {
    const host = $("ecosystem-grid");
    clearNode(host);
    const eco = (overview && overview.ecosystem) || {};

    // Card 1: Apple Watch pairing
    const wp = eco.watch_paired || {};
    const c1 = el("div", { className: "card panel-pad" });
    c1.appendChild(el("h3", { style: "font-size:14.5px;margin:0 0 4px" }, "Apple Watch 配对状态"));
    c1.appendChild(el("div", { className: "section-desc", style: "margin-bottom:12px" }, wp.scope === "ios" ? "按 iPhone 安装快照统计" : "按当前平台快照统计"));
    const wpKnown = Number(wp.paired || 0) + Number(wp.unpaired || 0);
    c1.appendChild(buildDonutWidget([
      { label: "已配对手表", count: wp.paired, color: "#10a390" },
      { label: "未配对手表", count: wp.unpaired, color: "#94a3b8" },
      { label: "未上报", count: wp.unknown, color: "#cbd5e1" },
    ], { centerValue: wpKnown > 0 ? fmtPct(Number(wp.paired || 0) / wpKnown, 0) : "—", centerLabel: "配对率" }));
    host.appendChild(c1);

    // Card 2: Watch app installed & iCloud sync
    const wa = eco.watch_app_installed || {};
    const ic = eco.icloud_sync_enabled || {};
    const c2 = el("div", { className: "card panel-pad" });
    c2.appendChild(el("h3", { style: "font-size:14.5px;margin:0 0 4px" }, "手表端与 iCloud 同步"));
    c2.appendChild(el("div", { className: "section-desc", style: "margin-bottom:12px" }, "表端安装率（快照）与 iCloud 开启率（区间启动事件）"));
    const waKnown = Number(wa.installed || 0) + Number(wa.not_installed || 0);
    const barWrap = el("div", { style: "display:flex;flex-direction:column;gap:14px" });
    const b1 = el("div");
    b1.appendChild(el("div", { className: "small", style: "display:flex;justify-content:space-between;margin-bottom:6px;font-weight:600" }, ""));
    b1.lastChild.appendChild(el("span", null, "已装手表 App"));
    b1.lastChild.appendChild(el("span", { className: "num" }, waKnown > 0 ? (fmtNum(wa.installed) + "/" + fmtNum(waKnown) + " (" + fmtPct(wa.installed / waKnown, 0) + ")") : "暂无"));
    b1.appendChild(meter(waKnown > 0 ? wa.installed / waKnown : 0, "good"));
    barWrap.appendChild(b1);

    const b2 = el("div");
    b2.appendChild(el("div", { className: "small", style: "display:flex;justify-content:space-between;margin-bottom:6px;font-weight:600" }, ""));
    b2.lastChild.appendChild(el("span", null, "开启 iCloud 同步"));
    b2.lastChild.appendChild(el("span", { className: "num" }, ic.total > 0 ? (fmtNum(ic.enabled) + "/" + fmtNum(ic.total) + " (" + fmtPct(ic.enabled / ic.total, 0) + ")") : "暂无"));
    b2.appendChild(meter(ic.total > 0 ? ic.enabled / ic.total : 0, "good"));
    barWrap.appendChild(b2);
    c2.appendChild(barWrap);
    host.appendChild(c2);

    // Card 3: Connected music platforms
    const c3 = el("div", { className: "card panel-pad" });
    c3.appendChild(el("h3", { style: "font-size:14.5px;margin:0 0 4px" }, "已连接音乐平台"));
    c3.appendChild(el("div", { className: "section-desc", style: "margin-bottom:12px" }, "单台设备可同时连接多个平台"));
    c3.appendChild(buildBarList(eco.connected_platforms || [], { emptyText: "暂无平台连接数据" }));
    host.appendChild(c3);

    // Card 4: Plugin count buckets
    const c4 = el("div", { className: "card panel-pad" });
    c4.appendChild(el("h3", { style: "font-size:14.5px;margin:0 0 4px" }, "插件安装数量分布"));
    c4.appendChild(el("div", { className: "section-desc", style: "margin-bottom:12px" }, "按设备最新启动上报统计"));
    c4.appendChild(buildBarList(eco.plugin_count_buckets || [], { emptyText: "暂无插件数上报" }));
    host.appendChild(c4);

    // Card 5: Audio output route
    const c5 = el("div", { className: "card panel-pad", style: "grid-column: span 2" });
    if (window.innerWidth <= 1140) c5.style.gridColumn = "auto";
    c5.appendChild(el("h3", { style: "font-size:14.5px;margin:0 0 4px" }, "播放音频输出路由"));
    c5.appendChild(el("div", { className: "section-desc", style: "margin-bottom:12px" }, "来自区间内 playback_start 事件（主要反映手表蓝牙/扬声器场景）"));
    c5.appendChild(buildBarList(eco.audio_output || [], { emptyText: "所选范围内暂无音频输出路由上报" }));
    host.appendChild(c5);
  }

  function renderDistributions(overview) {
    const dist = (overview && overview.distributions) || {};
    const total = Number(((overview && overview.kpis) || {}).total_installs || 0);
    $("dist-dims").querySelectorAll("button").forEach(function (btn) {
      btn.classList.toggle("active", btn.getAttribute("data-dim") === state.distDim);
    });
    const labelsMap = {
      version: "应用版本", platform: "平台", os_version: "系统版本",
      device_model: "设备型号", channel: "分发渠道", as_org: "运营商",
    };
    const rows = Array.isArray(dist[state.distDim]) ? dist[state.distDim] : [];
    $("dist-caption").textContent = "按「" + (labelsMap[state.distDim] || state.distDim) + "」分组，共 " + fmtNum(total) + " 台安装。";

    const donutHost = $("dist-donut-host");
    clearNode(donutHost);
    const donutItems = rows.slice(0, 5).map(function (r) { return { label: labelOf(r.key), count: Number(r.count || 0) }; });
    const topSum = donutItems.reduce(function (s, i) { return s + i.count; }, 0);
    if (total > topSum) donutItems.push({ label: "其他", count: total - topSum, color: "#94a3b8" });
    donutHost.appendChild(buildDonutWidget(donutItems, { centerValue: fmtNum(total), centerLabel: "安装总数" }));

    const list = $("dist-list");
    clearNode(list);
    if (rows.length === 0 || total === 0) {
      list.appendChild(el("div", { className: "empty-inline" }, "暂无符合条件的安装"));
      return;
    }
    rows.slice(0, 12).forEach(function (r) {
      const count = Number(r.count || 0);
      const share = total > 0 ? count / total : 0;
      const row = el("div", { className: "dist-row" });
      row.appendChild(el("span", { className: "dist-name" + (state.distDim === "device_model" || state.distDim === "os_version" || state.distDim === "version" ? " mono" : "") }, labelOf(r.key)));
      const track = el("div", { className: "bar-track" });
      const fill = el("div", { className: "bar-fill" });
      fill.style.width = (share * 100).toFixed(2) + "%";
      track.appendChild(fill);
      row.appendChild(track);
      const val = el("span", { className: "dist-count" });
      val.appendChild(document.createTextNode(fmtNum(count)));
      val.appendChild(el("span", null, fmtPct(share, 0)));
      row.appendChild(val);
      list.appendChild(row);
    });
  }

  function renderUsers() {
    if (state.geoData) renderGeoSection();
    if (state.overviewData) {
      renderEcosystem(state.overviewData);
      renderDistributions(state.overviewData);
    }
  }

  function renderActiveEventFilters() {
    const wrap = $("active-event-filters");
    clearNode(wrap);
    [["ev-name", "事件：" + eventLabel($("ev-name").value)], ["ev-ip", "IP：" + $("ev-ip").value.trim()], ["ev-install", "设备：" + $("ev-install").value.trim()]].forEach(function (def) {
      if (!$(def[0]).value) return;
      const chip = el("span", { className: "filter-chip" });
      chip.appendChild(document.createTextNode(def[1]));
      const x = el("button", { type: "button", "aria-label": "移除筛选" }, "×");
      x.addEventListener("click", function () {
        $(def[0]).value = "";
        state.eventsOffset = 0;
        loadEvents().catch(showLoadError);
      });
      chip.appendChild(x);
      wrap.appendChild(chip);
    });
  }

  function renderEvents() {
    const data = state.eventsData || { events: [], total: 0 };
    const tbody = $("events-body");
    clearNode(tbody);
    const rows = Array.isArray(data.events) ? data.events : [];
    const total = Number(data.total || 0);
    $("ev-total-label").textContent = "命中 " + fmtNum(total) + " 条";
    renderActiveEventFilters();

    if (rows.length === 0) {
      const tr = el("tr");
      tr.appendChild(el("td", { colspan: "6" })).appendChild(el("div", { className: "empty-state" }, "当前条件下没有匹配事件"));
      tbody.appendChild(tr);
    } else {
      rows.forEach(function (ev) {
        const tr = el("tr", { className: "clickable" });
        tr.addEventListener("click", function () { openEventDrawer(ev); });

        const timeTd = el("td");
        timeTd.appendChild(el("div", { className: "num" }, fmtLocalTime(ev.received_at)));
        timeTd.appendChild(el("div", { className: "small muted" }, relativeTime(ev.received_at)));
        tr.appendChild(timeTd);

        const nameTd = el("td");
        const err = isErrorEvent(ev);
        const good = !err && isGoodEvent(ev);
        nameTd.appendChild(el("span", { className: "pill" + (err ? " bad" : good ? " good" : "") }, eventLabel(ev.event_name)));
        const reason = ev.properties && (ev.properties.error_category || ev.properties.failure_reason);
        if (err && reason) nameTd.appendChild(el("div", { className: "small muted", style: "margin-top:3px" }, labelOf(reason)));
        tr.appendChild(nameTd);

        const verTd = el("td", { className: "small" });
        verTd.appendChild(el("div", { className: "mono" }, (ev.app_version || "-") + (ev.app_build ? " (" + ev.app_build + ")" : "")));
        verTd.appendChild(el("div", { className: "muted" }, labelOf(ev.platform) + " · " + (CHANNEL_LABELS[ev.distribution_channel] || ev.distribution_channel || "未知")));
        tr.appendChild(verTd);

        const srcTd = el("td", { className: "small col-optional" });
        if (ev.ip) {
          const ipBtn = el("button", { type: "button", className: "link-btn mono" }, ev.ip);
          ipBtn.addEventListener("click", function (e) {
            e.stopPropagation();
            $("ev-ip").value = ev.ip;
            state.eventsOffset = 0;
            loadEvents().catch(showLoadError);
          });
          srcTd.appendChild(ipBtn);
        }
        srcTd.appendChild(el("div", { className: "small muted" }, [ev.country, ev.region, ev.city].filter(Boolean).join(" / ") || "未知"));
        tr.appendChild(srcTd);

        const idTd = el("td", { className: "col-optional" });
        const idBtn = el("button", { type: "button", className: "link-btn mono small", title: ev.install_id || "" }, (ev.install_id || "—").slice(0, 10) + (ev.install_id ? "…" : ""));
        idBtn.addEventListener("click", function (e) {
          e.stopPropagation();
          openInstallDrawer(ev.install_id);
        });
        idTd.appendChild(idBtn);
        tr.appendChild(idTd);

        const detTd = el("td");
        detTd.appendChild(el("span", { className: "small", style: "color:var(--accent);font-weight:600" }, "检查 →"));
        tr.appendChild(detTd);
        tbody.appendChild(tr);
      });
    }

    const from = total === 0 ? 0 : state.eventsOffset + 1;
    const to = Math.min(state.eventsOffset + rows.length, total);
    $("ev-summary").textContent = "显示第 " + fmtNum(from) + "–" + fmtNum(to) + " 条，共 " + fmtNum(total) + " 条";
    $("ev-prev").disabled = state.eventsOffset <= 0;
    $("ev-next").disabled = state.eventsOffset + state.eventsLimit >= total;
  }

  function renderInstalls() {
    const data = state.installsData || { installs: [], total: 0 };
    const tbody = $("installs-body");
    clearNode(tbody);
    const rows = Array.isArray(data.installs) ? data.installs : [];
    const total = Number(data.total || 0);
    $("inst-total-label").textContent = "共 " + fmtNum(total) + " 台设备";

    if (rows.length === 0) {
      const tr = el("tr");
      tr.appendChild(el("td", { colspan: "6", className: "skeleton" }, "没有匹配的设备记录"));
      tbody.appendChild(tr);
    } else {
      rows.forEach(function (inst) {
        const tr = el("tr", { className: "clickable" });
        tr.addEventListener("click", function () { openInstallDrawer(inst.install_id); });

        const devTd = el("td");
        devTd.appendChild(el("div", { style: "font-weight:600" }, (inst.last_device_model || "未知设备") + " · " + labelOf(inst.platform)));
        devTd.appendChild(el("div", { className: "mono small muted" }, (inst.install_id || "").slice(0, 14) + "…"));
        tr.appendChild(devTd);

        const verTd = el("td", { className: "small" });
        verTd.appendChild(el("div", { className: "mono" }, (inst.last_app_version || "-") + (inst.last_app_build ? " (" + inst.last_app_build + ")" : "")));
        verTd.appendChild(el("div", { className: "muted" }, CHANNEL_LABELS[inst.last_distribution_channel] || inst.last_distribution_channel || "未知"));
        tr.appendChild(verTd);

        const geoTd = el("td", { className: "small col-optional" });
        geoTd.appendChild(el("div", null, [inst.last_country, inst.last_region, inst.last_city].filter(Boolean).join(" / ") || "未知地区"));
        geoTd.appendChild(el("div", { className: "muted" }, inst.last_as_org || inst.last_ip || "-"));
        tr.appendChild(geoTd);

        const ecoTd = el("td", { className: "small col-optional" });
        const pills = el("div", { style: "display:flex;flex-wrap:wrap;gap:4px" });
        if (inst.watch_paired === true) pills.appendChild(el("span", { className: "pill good" }, inst.watch_app_installed ? "手表已装" : "已配手表"));
        if (inst.installed_plugin_count !== null && inst.installed_plugin_count !== undefined) {
          pills.appendChild(el("span", { className: "pill neutral" }, "插件 " + inst.installed_plugin_count));
        }
        if (!pills.firstChild) pills.appendChild(el("span", { className: "muted" }, "—"));
        ecoTd.appendChild(pills);
        tr.appendChild(ecoTd);

        tr.appendChild(el("td", { className: "num" }, fmtNum(inst.event_count)));
        const seenTd = el("td", { className: "small" });
        seenTd.appendChild(el("div", null, fmtLocalTime(inst.last_seen_at)));
        seenTd.appendChild(el("div", { className: "muted" }, relativeTime(inst.last_seen_at)));
        tr.appendChild(seenTd);
        tbody.appendChild(tr);
      });
    }

    const from = total === 0 ? 0 : state.installsOffset + 1;
    const to = Math.min(state.installsOffset + rows.length, total);
    $("inst-summary").textContent = "显示第 " + fmtNum(from) + "–" + fmtNum(to) + " 台，共 " + fmtNum(total) + " 台";
    $("inst-prev").disabled = state.installsOffset <= 0;
    $("inst-next").disabled = state.installsOffset + state.installsLimit >= total;
  }

  function renderIps() {
    const data = state.ipsData;
    const tbody = $("ips-body");
    clearNode(tbody);
    if (!data) return;
    const all = Array.isArray(data.ips) ? data.ips : [];
    const total = Number(data.total || 0);
    const q = state.ipSearch.trim().toLowerCase();
    let rows = all.filter(function (r) {
      if (!q) return true;
      return [r.ip, r.country, r.region, r.city, r.as_org, r.asn ? "as" + r.asn : ""].some(function (v) { return String(v || "").toLowerCase().indexOf(q) !== -1; });
    });
    if (state.ipSort === "error_count") rows = rows.slice().sort(function (a, b) { return (b.error_count - a.error_count) || (b.event_count - a.event_count); });
    else if (state.ipSort === "last_seen_at") rows = rows.slice().sort(function (a, b) { return String(b.last_seen_at || "").localeCompare(String(a.last_seen_at || "")); });
    else rows = rows.slice().sort(function (a, b) { return b.event_count - a.event_count; });

    $("ip-total-label").textContent = "共 " + fmtNum(total) + " 个 IP" + (q ? " · 匹配 " + rows.length : "");
    $("ip-summary").textContent = "第 " + (total === 0 ? 0 : state.ipsOffset + 1) + "–" + Math.min(state.ipsOffset + all.length, total) + " 个，共 " + fmtNum(total) + " 个";
    $("ip-prev").disabled = state.ipsOffset <= 0;
    $("ip-next").disabled = state.ipsOffset + state.ipsLimit >= total;

    if (rows.length === 0) {
      const tr = el("tr");
      tr.appendChild(el("td", { colspan: "7", className: "skeleton" }, all.length ? "当前页无匹配 IP" : "暂无 IP 数据"));
      tbody.appendChild(tr);
      return;
    }
    rows.forEach(function (r) {
      const tr = el("tr");
      const ipTd = el("td");
      const btn = el("button", { type: "button", className: "link-btn mono" }, r.ip || "unknown");
      btn.addEventListener("click", function () {
        $("ev-name").value = "";
        $("ev-ip").value = r.ip || "";
        $("ev-install").value = "";
        state.eventsOffset = 0;
        setView("inspect");
        setSubtab("events");
        loadEvents().catch(showLoadError);
      });
      ipTd.appendChild(btn);
      tr.appendChild(ipTd);
      tr.appendChild(el("td", { className: "small" }, [r.country, r.region, r.city].filter(Boolean).join(" / ") || "-"));
      tr.appendChild(el("td", { className: "small col-optional" }, [r.asn ? "AS" + r.asn : "", r.as_org].filter(Boolean).join(" ") || "-"));
      tr.appendChild(el("td", { className: "num" }, fmtNum(r.unique_installs)));
      tr.appendChild(el("td", { className: "num" }, fmtNum(r.event_count)));
      tr.appendChild(el("td", { className: "num" + (r.error_count > 0 ? " text-bad" : "") }, fmtNum(r.error_count)));
      tr.appendChild(el("td", { className: "small muted col-optional" }, relativeTime(r.last_seen_at)));
      tbody.appendChild(tr);
    });
  }
`;
