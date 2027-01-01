export const CLIENT_CHARTS_JS = String.raw`
  function niceCeil(v) {
    if (v <= 0) return 4;
    if (v <= 1 && v > 0) return Math.min(1, Math.ceil(v * 20) / 20);
    if (v <= 4) return 4;
    const rough = v / 4;
    const exp = Math.pow(10, Math.floor(Math.log10(rough)));
    const norm = rough / exp;
    const mult = [1, 1.25, 1.5, 2, 2.5, 4, 5, 10].find(function (m) { return norm <= m; }) || 10;
    return mult * exp * 4;
  }

  function formatAxisNum(v, isRate) {
    if (isRate) return Math.round(v * 100) + "%";
    const rounded = Math.round(v);
    if (rounded >= 10000) return (rounded / 1000).toFixed(rounded % 1000 === 0 ? 0 : 1) + "k";
    return fmtNum(rounded);
  }

  function renderSparklineSvg(values, tone) {
    const arr = Array.isArray(values) && values.length ? values.map(function (v) { return Number(v || 0); }) : [0, 0];
    const W = 160;
    const H = 28;
    const pad = 2;
    const maxV = Math.max(1, ...arr);
    const n = arr.length;
    const xAt = function (i) { return n > 1 ? pad + ((W - pad * 2) * i) / (n - 1) : W / 2; };
    const yAt = function (v) { return pad + (H - pad * 2) * (1 - Math.max(0, v) / maxV); };
    const color = tone === "bad" ? "var(--bad)" : "var(--accent-bright)";
    const svg = svgEl("svg", { viewBox: "0 0 " + W + " " + H, preserveAspectRatio: "none", "aria-hidden": "true" });
    const dLine = arr.map(function (v, i) { return (i === 0 ? "M" : "L") + xAt(i).toFixed(1) + "," + yAt(v).toFixed(1); }).join(" ");
    const dArea = dLine + " L" + xAt(n - 1).toFixed(1) + "," + (H - 1) + " L" + xAt(0).toFixed(1) + "," + (H - 1) + " Z";
    svg.appendChild(svgEl("path", { d: dArea, fill: color, opacity: "0.14" }));
    svg.appendChild(svgEl("path", { d: dLine, fill: "none", stroke: color, "stroke-width": 1.8, "stroke-linecap": "round", "stroke-linejoin": "round" }));
    return svg;
  }

  function seriesMetricValue(row, metric) {
    if (metric === "playback_error_rate") {
      const s = Number(row.playback_starts || 0);
      const e = Number(row.playback_errors || 0);
      return s > 0 ? Math.min(1, e / s) : 0;
    }
    return Number(row[metric] || 0);
  }

  function renderTrendChart(overview) {
    const series = Array.isArray(overview.daily_trend) ? overview.daily_trend : [];
    const metric = state.trendMetric;
    const meta = METRIC_META[metric] || METRIC_META.active_users;
    const showOverlay = state.trendOverlayErrors && metric !== "error_events" && metric !== "playback_error_rate";
    const filters = overview.filters || {};
    $("trend-range-label").textContent = (filters.start_day || "-") + " 至 " + (filters.end_day || "-") + " · " + meta.label + (showOverlay ? "（红色柱为每日报错）" : "");
    $("trend-metric-switch").querySelectorAll("button").forEach(function (btn) {
      btn.classList.toggle("active", btn.getAttribute("data-metric") === metric);
    });
    const ovBtn = $("trend-overlay-btn");
    ovBtn.classList.toggle("active", showOverlay);
    ovBtn.setAttribute("aria-pressed", showOverlay ? "true" : "false");
    ovBtn.disabled = metric === "error_events" || metric === "playback_error_rate";

    const host = $("trend-chart");
    Array.from(host.children).forEach(function (child) {
      if (child.id !== "trend-tip") host.removeChild(child);
    });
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

    const values = series.map(function (d) { return seriesMetricValue(d, metric); });
    const errValues = series.map(function (d) { return Number(d.error_events || 0); });
    const maxVal = Math.max(0, ...values);
    const maxErr = Math.max(1, ...errValues);
    const peakIdx = values.indexOf(maxVal);

    const kpis = [];
    if (meta.isRate) {
      const totalStarts = series.reduce(function (a, d) { return a + Number(d.playback_starts || 0); }, 0);
      const totalErrs = series.reduce(function (a, d) { return a + Number(d.playback_errors || 0); }, 0);
      kpis.push(["区间错误率", totalStarts > 0 ? fmtPct(totalErrs / totalStarts) : "—"]);
      kpis.push(["起播总数", fmtNum(totalStarts)]);
      kpis.push(["播放报错", fmtNum(totalErrs)]);
      kpis.push(["峰值错误率", maxVal > 0 ? fmtPct(maxVal) + "（" + shortDay(series[peakIdx].day) + "）" : "0%"]);
    } else {
      const sum = values.reduce(function (a, b) { return a + b; }, 0);
      const avg = sum / series.length;
      const nonZero = values.filter(function (v) { return v > 0; }).length;
      kpis.push(["合计", fmtNum(Math.round(sum))]);
      kpis.push(["日均", avg >= 100 ? fmtNum(Math.round(avg)) : avg.toFixed(1)]);
      kpis.push(["峰值", fmtNum(maxVal) + (maxVal > 0 ? "（" + shortDay(series[peakIdx].day) + "）" : "")]);
      kpis.push(["有数据天数", nonZero + " / " + series.length + " 天"]);
    }
    for (const pair of kpis) {
      const span = el("span", null, pair[0]);
      span.appendChild(el("strong", null, pair[1]));
      kpiBar.appendChild(span);
    }
    $("trend-readout").textContent = "悬停或用键盘 ← → 查看单日明细";

    const W = Math.max(300, Math.round(host.clientWidth || 720));
    const H = 240;
    const padL = 48;
    const padR = showOverlay ? 50 : 16;
    const padT = 18;
    const padB = 32;
    const plotW = Math.max(40, W - padL - padR);
    const plotH = H - padT - padB;
    const niceMax = meta.isRate ? niceCeil(Math.max(0.05, maxVal)) : niceCeil(maxVal || 1);
    const n = series.length;
    const xAt = function (idx) { return n > 1 ? padL + (plotW * idx) / (n - 1) : padL + plotW / 2; };
    const yAt = function (v) { return padT + plotH - (Number(v || 0) / niceMax) * plotH; };
    const strokeColor = meta.isBad ? "var(--bad)" : "var(--accent-bright)";

    const svg = svgEl("svg", { viewBox: "0 0 " + W + " " + H, width: W, height: H, "aria-hidden": "true" });

    for (let i = 0; i <= 4; i += 1) {
      const y = padT + (plotH * i) / 4;
      const v = niceMax * (1 - i / 4);
      svg.appendChild(svgEl("line", {
        x1: padL, y1: y, x2: W - padR, y2: y,
        stroke: "var(--border)", "stroke-width": 1,
        "stroke-dasharray": i === 4 ? "" : "3 3",
      }));
      const t = svgEl("text", { x: padL - 8, y: y + 4, "text-anchor": "end", fill: "var(--muted)", "font-size": 11 });
      t.textContent = formatAxisNum(v, meta.isRate);
      svg.appendChild(t);
    }

    if (showOverlay) {
      const barW = Math.max(3, Math.min(14, (plotW / Math.max(n, 1)) * 0.56));
      for (let i = 0; i < n; i += 1) {
        const ev = errValues[i];
        if (ev <= 0) continue;
        const bh = Math.max(2, (ev / maxErr) * plotH * 0.55);
        svg.appendChild(svgEl("rect", {
          x: xAt(i) - barW / 2,
          y: padT + plotH - bh,
          width: barW,
          height: bh,
          rx: 2,
          fill: "var(--bad)",
          opacity: "0.26",
        }));
      }
      const errLbl = svgEl("text", { x: W - padR + 12, y: padT + plotH * 0.45 + 4, fill: "var(--bad)", "font-size": 10 });
      errLbl.textContent = fmtNum(maxErr) + " 错";
      svg.appendChild(errLbl);
    }

    const labelCount = W < 460 ? 3 : (W < 760 ? 5 : 7);
    const labelIdxs = new Set();
    for (let i = 0; i < labelCount; i += 1) {
      labelIdxs.add(n > 1 ? Math.round(((n - 1) * i) / (labelCount - 1)) : 0);
    }
    labelIdxs.forEach(function (idx) {
      const x = xAt(idx);
      const anchor = idx === 0 ? "start" : (idx === n - 1 ? "end" : "middle");
      const t = svgEl("text", { x: x, y: H - 9, "text-anchor": anchor, fill: "var(--muted)", "font-size": 11 });
      t.textContent = shortDay(series[idx].day);
      svg.appendChild(t);
    });

    const linePath = series.map(function (d, i) {
      return (i === 0 ? "M" : "L") + xAt(i).toFixed(1) + "," + yAt(values[i]).toFixed(1);
    }).join(" ");

    if (n > 1) {
      const areaPath = linePath + " L" + xAt(n - 1).toFixed(1) + "," + (padT + plotH) + " L" + xAt(0).toFixed(1) + "," + (padT + plotH) + " Z";
      svg.appendChild(svgEl("path", { d: areaPath, fill: strokeColor, opacity: "0.11" }));
      svg.appendChild(svgEl("path", { d: linePath, fill: "none", stroke: strokeColor, "stroke-width": 2.4, "stroke-linejoin": "round", "stroke-linecap": "round" }));
    }

    series.forEach(function (d, i) {
      const v = values[i];
      if (n === 1 || v > 0 || n <= 14) {
        svg.appendChild(svgEl("circle", {
          cx: xAt(i), cy: yAt(v), r: v > 0 ? 3.2 : 2.1,
          fill: v > 0 ? strokeColor : "var(--border-strong)",
          stroke: "var(--surface)", "stroke-width": 1.4,
        }));
      }
    });

    const crossLine = svgEl("line", { x1: 0, y1: padT, x2: 0, y2: padT + plotH, stroke: strokeColor, "stroke-width": 1, "stroke-dasharray": "3 3", visibility: "hidden" });
    const crossDot = svgEl("circle", { cx: 0, cy: 0, r: 5, fill: strokeColor, stroke: "var(--surface)", "stroke-width": 2, visibility: "hidden" });
    svg.appendChild(crossLine);
    svg.appendChild(crossDot);

    function showAt(idx) {
      if (idx < 0 || idx >= n) return;
      const x = xAt(idx);
      const y = yAt(values[idx]);
      crossLine.setAttribute("x1", x);
      crossLine.setAttribute("x2", x);
      crossLine.setAttribute("visibility", "visible");
      crossDot.setAttribute("cx", x);
      crossDot.setAttribute("cy", y);
      crossDot.setAttribute("visibility", "visible");

      const valText = meta.isRate
        ? (fmtPct(values[idx]) + "（" + fmtNum(series[idx].playback_errors) + "/" + fmtNum(series[idx].playback_starts) + "）")
        : (fmtNum(values[idx]) + " " + meta.unit);

      clearNode(tip);
      tip.appendChild(el("div", { className: "tip-day" }, series[idx].day));
      tip.appendChild(el("div", { className: "tip-val" }, meta.label + " " + valText));
      if (showOverlay && errValues[idx] > 0) {
        tip.appendChild(el("div", { className: "small text-bad" }, "报错事件 " + fmtNum(errValues[idx]) + " 条"));
      }
      tip.classList.remove("hidden");
      const leftPx = Math.min(W - 170, Math.max(0, x - 64));
      tip.style.left = leftPx + "px";
      const ro = $("trend-readout");
      clearNode(ro);
      ro.appendChild(el("strong", null, series[idx].day + " · " + meta.label + "：" + valText + (showOverlay ? " · 报错：" + fmtNum(errValues[idx]) : "")));
    }

    function hideCross() {
      crossLine.setAttribute("visibility", "hidden");
      crossDot.setAttribute("visibility", "hidden");
      tip.classList.add("hidden");
    }

    const hitRect = svgEl("rect", { x: padL - 8, y: padT - 8, width: plotW + 16, height: plotH + 20, fill: "transparent", style: "cursor:crosshair" });
    hitRect.addEventListener("pointermove", function (ev) {
      const rect = svg.getBoundingClientRect();
      if (!rect.width) return;
      const localX = ((ev.clientX - rect.left) / rect.width) * W;
      const ratio = plotW > 0 ? Math.max(0, Math.min(1, (localX - padL) / plotW)) : 0;
      const idx = n > 1 ? Math.round(ratio * (n - 1)) : 0;
      showAt(idx);
    });
    hitRect.addEventListener("pointerleave", function () {
      if (document.activeElement !== host) hideCross();
    });
    svg.appendChild(hitRect);
    host.appendChild(svg);

    if (state.trendHover && state.trendIndex >= 0 && state.trendIndex < n && document.activeElement === host) {
      showAt(state.trendIndex);
    }

    const tbl = el("table");
    const thead = el("thead");
    const hr = el("tr");
    ["日期", "活跃安装", "新增安装", "事件量", "会话数", "报错事件"].forEach(function (h, i) {
      hr.appendChild(el("th", { scope: "col", className: i > 0 ? "num" : "" }, h));
    });
    thead.appendChild(hr);
    tbl.appendChild(thead);
    const tb = el("tbody");
    series.slice().reverse().forEach(function (row) {
      const tr = el("tr");
      tr.appendChild(el("td", { className: "mono" }, row.day));
      tr.appendChild(el("td", { className: "num" }, fmtNum(row.active_users)));
      tr.appendChild(el("td", { className: "num" }, fmtNum(row.new_installs)));
      tr.appendChild(el("td", { className: "num" }, fmtNum(row.events)));
      tr.appendChild(el("td", { className: "num" }, fmtNum(row.sessions)));
      tr.appendChild(el("td", { className: "num" + (Number(row.error_events || 0) > 0 ? " text-bad" : "") }, fmtNum(row.error_events)));
      tb.appendChild(tr);
    });
    tbl.appendChild(tb);
    tableBox.appendChild(tbl);
  }

  function buildDonutWidget(items, opts) {
    const o = opts || {};
    const valid = (Array.isArray(items) ? items : []).filter(function (i) { return Number(i.count || 0) > 0; });
    const total = valid.reduce(function (s, i) { return s + Number(i.count || 0); }, 0);
    const wrap = el("div", { className: "donut-wrap" });

    const svgBox = el("div", { className: "donut-svg-box" });
    const svg = svgEl("svg", { viewBox: "0 0 120 120", "aria-hidden": "true" });
    const r = 46;
    const cx = 60;
    const cy = 60;
    const circ = 2 * Math.PI * r;
    svg.appendChild(svgEl("circle", { cx: cx, cy: cy, r: r, fill: "none", stroke: "var(--surface-muted)", "stroke-width": 14 }));

    if (total > 0) {
      let offset = 0;
      valid.forEach(function (item, idx) {
        const frac = Number(item.count || 0) / total;
        const len = Math.max(0.5, frac * circ);
        svg.appendChild(svgEl("circle", {
          cx: cx, cy: cy, r: r, fill: "none",
          stroke: item.color || DONUT_COLORS[idx % DONUT_COLORS.length],
          "stroke-width": 14,
          "stroke-dasharray": len.toFixed(2) + " " + circ.toFixed(2),
          "stroke-dashoffset": (-offset).toFixed(2),
          transform: "rotate(-90 60 60)",
        }));
        offset += len;
      });
    }
    svgBox.appendChild(svg);
    const center = el("div", { className: "donut-center" });
    const inner = el("div");
    inner.appendChild(el("strong", null, o.centerValue !== undefined ? String(o.centerValue) : fmtNum(total)));
    inner.appendChild(el("span", null, o.centerLabel || "总计"));
    center.appendChild(inner);
    svgBox.appendChild(center);
    wrap.appendChild(svgBox);

    const legend = el("div", { className: "donut-legend" });
    if (valid.length === 0) {
      legend.appendChild(el("div", { className: "empty-inline" }, o.emptyText || "暂无数据"));
    } else {
      valid.slice(0, 6).forEach(function (item, idx) {
        const row = el("div", { className: "legend-item" });
        const left = el("span", { className: "legend-left" });
        const dot = el("span", { className: "legend-dot" });
        dot.style.background = item.color || DONUT_COLORS[idx % DONUT_COLORS.length];
        left.appendChild(dot);
        left.appendChild(document.createTextNode(item.label));
        row.appendChild(left);
        const share = total > 0 ? Math.round((Number(item.count) / total) * 100) : 0;
        row.appendChild(el("span", { className: "legend-right" }, fmtNum(item.count) + " (" + share + "%)"));
        legend.appendChild(row);
      });
    }
    wrap.appendChild(legend);
    return wrap;
  }

  function renderAdoptionChart(host, legendHost, adoption) {
    clearNode(host);
    clearNode(legendHost);
    const days = Array.isArray(adoption && adoption.days) ? adoption.days : [];
    const versions = Array.isArray(adoption && adoption.versions) ? adoption.versions.slice() : [];
    if (adoption && adoption.has_other) versions.push("other");
    if (days.length === 0 || versions.length === 0) {
      host.appendChild(el("div", { className: "empty-state" }, "当前筛选暂无版本渗透数据"));
      return;
    }

    const W = Math.max(300, Math.round(host.clientWidth || 720));
    const H = 220;
    const padL = 44;
    const padR = 14;
    const padT = 14;
    const padB = 30;
    const plotW = Math.max(40, W - padL - padR);
    const plotH = H - padT - padB;
    const maxTotal = Math.max(1, ...days.map(function (d) { return Number(d.total || 0); }));
    const niceMax = niceCeil(maxTotal);
    const svg = svgEl("svg", { viewBox: "0 0 " + W + " " + H, width: W, height: H, "aria-hidden": "true" });

    for (let i = 0; i <= 4; i += 1) {
      const y = padT + (plotH * i) / 4;
      svg.appendChild(svgEl("line", { x1: padL, y1: y, x2: W - padR, y2: y, stroke: "var(--border)", "stroke-dasharray": i === 4 ? "" : "3 3" }));
      const t = svgEl("text", { x: padL - 8, y: y + 4, "text-anchor": "end", fill: "var(--muted)", "font-size": 11 });
      t.textContent = formatAxisNum(niceMax * (1 - i / 4), false);
      svg.appendChild(t);
    }

    const step = plotW / days.length;
    const barW = Math.max(2, Math.min(24, step * 0.72));
    days.forEach(function (d, i) {
      const cx = padL + step * i + step / 2;
      let accY = padT + plotH;
      versions.forEach(function (ver, vi) {
        const cnt = Number((d.counts && d.counts[ver]) || 0);
        if (cnt <= 0) return;
        const bh = (cnt / niceMax) * plotH;
        accY -= bh;
        const rect = svgEl("rect", {
          x: cx - barW / 2,
          y: accY,
          width: barW,
          height: Math.max(1, bh),
          fill: DONUT_COLORS[vi % DONUT_COLORS.length],
        });
        const ttl = svgEl("title");
        ttl.textContent = d.day + " · " + (ver === "other" ? "其他版本" : "v" + ver) + "：" + fmtNum(cnt) + " 台";
        rect.appendChild(ttl);
        svg.appendChild(rect);
      });
    });

    const labelCount = W < 460 ? 3 : 6;
    const shown = new Set();
    for (let i = 0; i < labelCount; i += 1) {
      shown.add(days.length > 1 ? Math.round(((days.length - 1) * i) / (labelCount - 1)) : 0);
    }
    shown.forEach(function (idx) {
      const cx = padL + step * idx + step / 2;
      const t = svgEl("text", { x: cx, y: H - 8, "text-anchor": "middle", fill: "var(--muted)", "font-size": 11 });
      t.textContent = shortDay(days[idx].day);
      svg.appendChild(t);
    });
    host.appendChild(svg);

    versions.forEach(function (ver, vi) {
      const item = el("span", { className: "chart-legend-item" });
      const dot = el("span", { className: "legend-dot" });
      dot.style.background = DONUT_COLORS[vi % DONUT_COLORS.length];
      item.appendChild(dot);
      item.appendChild(document.createTextNode(ver === "other" ? "其他版本" : (ver === "unknown" ? "未知版本" : "v" + ver)));
      legendHost.appendChild(item);
    });
  }

  function renderRetentionHeatmap(host, cohorts) {
    clearNode(host);
    if (!Array.isArray(cohorts) || cohorts.length === 0) {
      host.appendChild(el("div", { className: "empty-state" }, "暂无可统计的新安装队列"));
      return;
    }
    const tbl = el("table", { className: "cohort-table" });
    const thead = el("thead");
    const hr = el("tr");
    ["安装队列", "规模", "D+1", "D+3", "D+7", "D+14", "D+30"].forEach(function (h) {
      hr.appendChild(el("th", { scope: "col" }, h));
    });
    thead.appendChild(hr);
    tbl.appendChild(thead);

    const tb = el("tbody");
    const keys = ["d1", "d3", "d7", "d14", "d30"];
    cohorts.forEach(function (row) {
      const tr = el("tr");
      tr.appendChild(el("td", { className: "mono small" }, row.label));
      tr.appendChild(el("td", { className: "num" }, fmtNum(row.eligible)));
      keys.forEach(function (k) {
        const td = el("td");
        const cell = row[k];
        if (!cell) {
          td.appendChild(el("span", { className: "cohort-cell empty" }, "—"));
        } else {
          const r = Number(cell.rate || 0);
          const span = el("span", { className: "cohort-cell" });
          if (r > 0) {
            const alpha = Math.min(0.82, 0.14 + Math.sqrt(r) * 0.68);
            span.style.background = "rgba(16, 163, 144, " + alpha.toFixed(2) + ")";
            span.style.color = alpha >= 0.5 ? "#ffffff" : "var(--text)";
          } else {
            span.style.background = "var(--surface-muted)";
            span.style.color = "var(--muted)";
          }
          span.appendChild(document.createTextNode(fmtPct(r, 0)));
          span.appendChild(el("small", null, cell.retained + "/" + cell.eligible));
          td.appendChild(span);
        }
        tr.appendChild(td);
      });
      tb.appendChild(tr);
    });
    tbl.appendChild(tb);
    host.appendChild(tbl);
  }

  function heatColorForCount(count, maxCount) {
    if (!count || count <= 0 || !maxCount || maxCount <= 0) return "var(--map-empty)";
    const ratio = Math.sqrt(count / maxCount);
    if (ratio >= 0.78) return "var(--map-c5)";
    if (ratio >= 0.56) return "var(--map-c4)";
    if (ratio >= 0.36) return "var(--map-c3)";
    if (ratio >= 0.18) return "var(--map-c2)";
    return "var(--map-c1)";
  }

  function renderChinaMapHeatmap(stageHost, tipHost, quickHost, geoData, onSelectProvince) {
    Array.from(stageHost.children).forEach(function (ch) {
      if (ch.id !== "china-map-tooltip") stageHost.removeChild(ch);
    });
    tipHost.classList.add("hidden");
    clearNode(quickHost);

    const mapData = window.__GOCO_CHINA_MAP__;
    if (!mapData || !Array.isArray(mapData.provinces)) {
      stageHost.appendChild(el("div", { className: "empty-state" }, "地图数据加载失败"));
      return;
    }

    const countsByCode = {};
    const infoByCode = {};
    (geoData && Array.isArray(geoData.provinces) ? geoData.provinces : []).forEach(function (p) {
      countsByCode[p.code] = Number(p.count || 0);
      infoByCode[p.code] = p;
    });
    const maxCount = Number((geoData && geoData.totals && geoData.totals.max_province_count) || 0);
    const chinaTotal = Number((geoData && geoData.totals && geoData.totals.china_total) || 0);
    const selected = state.selectedProvince || "";
    const modeLabel = state.geoMode === "active" ? "区间活跃" : "累计安装";

    const svg = svgEl("svg", {
      viewBox: mapData.viewBox || "0 0 760 560",
      role: "img",
      "aria-label": "中国 34 省级行政区用户分布热力图",
    });

    const defs = svgEl("defs");
    const inset = mapData.inset;
    if (inset) {
      const clip = svgEl("clipPath", { id: "goco-scs-clip" });
      clip.appendChild(svgEl("rect", { x: inset.x + 1, y: inset.y + 1, width: inset.w - 2, height: inset.h - 2, rx: 4 }));
      defs.appendChild(clip);
    }
    svg.appendChild(defs);

    function showTip(ev, prov) {
      const cnt = countsByCode[prov.code] || 0;
      const share = chinaTotal > 0 ? fmtPct(cnt / chinaTotal) : "0%";
      clearNode(tipHost);
      tipHost.appendChild(el("strong", null, prov.name));
      tipHost.appendChild(el("div", null, modeLabel + "：" + fmtNum(cnt) + " 台（占全国 " + share + "）"));
      if (cnt > 0) tipHost.appendChild(el("div", { className: "small muted" }, "点击查看省内城市与运营商"));
      tipHost.classList.remove("hidden");

      const rect = stageHost.getBoundingClientRect();
      let left = ev.clientX - rect.left + 12;
      let top = ev.clientY - rect.top - 12;
      if (left + 190 > rect.width) left = Math.max(8, ev.clientX - rect.left - 196);
      if (top < 6) top = 6;
      if (top + 74 > rect.height) top = Math.max(6, rect.height - 80);
      tipHost.style.left = left + "px";
      tipHost.style.top = top + "px";
    }

    function hideTip() {
      tipHost.classList.add("hidden");
    }

    // Draw all 34 province paths
    const gProvs = svgEl("g");
    mapData.provinces.forEach(function (prov) {
      const cnt = countsByCode[prov.code] || 0;
      const path = svgEl("path", {
        d: prov.d,
        class: "china-province" + (selected === prov.code ? " selected" : ""),
        fill: heatColorForCount(cnt, maxCount),
        "data-code": prov.code,
        tabindex: "0",
        role: "button",
        "aria-label": prov.name + " " + fmtNum(cnt) + " 台",
      });
      path.addEventListener("pointermove", function (ev) { showTip(ev, prov); });
      path.addEventListener("pointerleave", hideTip);
      path.addEventListener("click", function () {
        onSelectProvince(selected === prov.code ? "" : prov.code);
      });
      path.addEventListener("keydown", function (ev) {
        if (ev.key === "Enter" || ev.key === " ") {
          ev.preventDefault();
          onSelectProvince(selected === prov.code ? "" : prov.code);
        }
      });
      gProvs.appendChild(path);
    });
    svg.appendChild(gProvs);

    // Subtle clickable markers for ultra-tiny regions (HK, MO, BJ, TJ, SH) so users can click directly on map
    const markerCodes = new Set(["HK", "MO"]);
    mapData.provinces.forEach(function (prov) {
      if (!markerCodes.has(prov.code)) return;
      const cnt = countsByCode[prov.code] || 0;
      const mx = prov.code === "HK" ? prov.labelX + 5 : prov.labelX - 5;
      const my = prov.code === "HK" ? prov.labelY + 3 : prov.labelY + 5;
      const circle = svgEl("circle", {
        cx: mx, cy: my, r: selected === prov.code ? 5.2 : 4,
        class: "map-marker" + (selected === prov.code ? " selected" : ""),
        fill: cnt > 0 ? heatColorForCount(cnt, maxCount) : "var(--surface-muted)",
      });
      circle.addEventListener("pointermove", function (ev) { showTip(ev, prov); });
      circle.addEventListener("pointerleave", hideTip);
      circle.addEventListener("click", function () {
        onSelectProvince(selected === prov.code ? "" : prov.code);
      });
      svg.appendChild(circle);
    });

    // South China Sea inset box (南海诸岛)
    if (inset) {
      svg.appendChild(svgEl("rect", {
        x: inset.x, y: inset.y, width: inset.w, height: inset.h, rx: 6,
        class: "map-inset-box",
      }));
      const gInset = svgEl("g", { "clip-path": "url(#goco-scs-clip)" });
      (inset.landPaths || []).forEach(function (d) {
        gInset.appendChild(svgEl("path", { d: d, class: "map-inset-land" }));
      });
      (inset.dashPaths || []).forEach(function (d) {
        gInset.appendChild(svgEl("path", { d: d, class: "map-inset-dash" }));
      });
      svg.appendChild(gInset);
      const lbl = svgEl("text", { x: inset.x + inset.w - 6, y: inset.y + inset.h - 7, "text-anchor": "end", class: "map-inset-label" });
      lbl.textContent = "南海诸岛";
      svg.appendChild(lbl);
    }

    stageHost.appendChild(svg);

    // Quick-select pills for small-area provinces & SARs/Taiwan
    const quickTitle = el("span", { className: "small muted", style: "align-self:center;margin-right:2px" }, "快捷选择：");
    quickHost.appendChild(quickTitle);
    const smallList = mapData.provinces.filter(function (p) { return p.small; });
    smallList.forEach(function (prov) {
      const cnt = countsByCode[prov.code] || 0;
      const btn = el("button", {
        type: "button",
        className: "region-pill" + (selected === prov.code ? " active" : ""),
      });
      btn.appendChild(document.createTextNode(prov.shortName));
      btn.appendChild(el("span", { className: "region-pill-count" }, fmtNum(cnt)));
      btn.addEventListener("click", function () {
        onSelectProvince(selected === prov.code ? "" : prov.code);
      });
      quickHost.appendChild(btn);
    });
  }
`;
