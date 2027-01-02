export function buildDashboardHtml({ authenticated = false } = {}) {
  return `
<section id="login-view" class="login-shell${authenticated ? " hidden" : ""}">
  <form id="login-form" class="card login-card" autocomplete="on">
    <h1>GoCo 数据监测</h1>
    <p class="muted small" style="margin-bottom:0">匿名聚合遥测、版本健康与地域洞察</p>
    <label class="field-label" for="admin-password-input">管理密码</label>
    <input id="admin-password-input" class="login-input" type="password" name="password" autocomplete="current-password" placeholder="请输入管理密码" required>
    <button id="login-submit" type="submit" class="btn login-submit">登录看板</button>
    <div id="login-error" class="error-banner hidden" role="alert"></div>
  </form>
</section>

<div id="app-view" class="app-shell${authenticated ? "" : " hidden"}">
  <aside class="sidebar" aria-label="主导航">
    <div class="brand">
      <div style="min-width:0">
        <div class="brand-title">GoCo 遥测</div>
        <div class="brand-sub"><span class="live-dot"></span><span id="status-text">正在连接</span></div>
      </div>
    </div>

    <nav class="nav-list" role="tablist" aria-label="监测视图">
      <button type="button" class="nav-tab" role="tab" id="tab-overview" aria-controls="view-overview" aria-selected="true" data-view="overview">
        <span class="nav-tab-inner">
          <svg class="nav-ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="3" width="7" height="7" rx="2"/><rect x="14" y="3" width="7" height="7" rx="2"/><rect x="3" y="14" width="7" height="7" rx="2"/><rect x="14" y="14" width="7" height="7" rx="2"/></svg>
          <span>实时概览</span>
        </span>
      </button>
      <button type="button" class="nav-tab" role="tab" id="tab-releases" aria-controls="view-releases" aria-selected="false" data-view="releases">
        <span class="nav-tab-inner">
          <svg class="nav-ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3l8 4.5v9L12 21l-8-4.5v-9L12 3z"/><path d="M12 12l8-4.5"/><path d="M12 12v9"/><path d="M12 12L4 7.5"/></svg>
          <span>版本与留存</span>
        </span>
      </button>
      <button type="button" class="nav-tab" role="tab" id="tab-stability" aria-controls="view-stability" aria-selected="false" data-view="stability">
        <span class="nav-tab-inner">
          <svg class="nav-ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><path d="M3 12h4l3-8 4 16 3-8h4"/></svg>
          <span>功能稳定性</span>
        </span>
        <span id="nav-attention-badge" class="nav-badge hidden"></span>
      </button>
      <button type="button" class="nav-tab" role="tab" id="tab-users" aria-controls="view-users" aria-selected="false" data-view="users">
        <span class="nav-tab-inner">
          <svg class="nav-ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"/><path d="M3.6 9h16.8"/><path d="M3.6 15h16.8"/><path d="M12 3a14 14 0 0 1 0 18"/><path d="M12 3a14 14 0 0 0 0 18"/></svg>
          <span>用户与生态</span>
        </span>
      </button>
      <button type="button" class="nav-tab" role="tab" id="tab-inspect" aria-controls="view-inspect" aria-selected="false" data-view="inspect">
        <span class="nav-tab-inner">
          <svg class="nav-ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><circle cx="11" cy="11" r="7"/><path d="M21 21l-4.35-4.35"/></svg>
          <span>排查中心</span>
        </span>
      </button>
      <button type="button" class="nav-tab" role="tab" id="tab-sponsor" aria-controls="view-sponsor" aria-selected="false" data-view="sponsor">
        <span class="nav-tab-inner">
          <svg class="nav-ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><path d="M12 2l2.9 6.26L22 9.27l-5 4.87L18.18 22 12 18.56 5.82 22 7 14.14 2 9.27l7.1-1.01L12 2z"/></svg>
          <span>赞助管理</span>
        </span>
      </button>
    </nav>

    <div class="sidebar-foot">
      <div id="theme-switch" class="segmented theme-switch" role="group" aria-label="主题外观">
        <button type="button" data-theme="light">浅色</button>
        <button type="button" data-theme="system" class="active">系统</button>
        <button type="button" data-theme="dark">深色</button>
      </div>
      <button id="logout-btn" type="button" class="btn ghost sidebar-logout">退出登录</button>
    </div>
  </aside>

  <div class="main-area">
    <header class="topbar">
      <div class="topbar-inner">
        <div class="filter-bar" aria-label="全局筛选">
          <label class="filter-item"><span>时间</span>
            <select id="filter-days">
              <option value="7">近 7 天</option>
              <option value="14">近 14 天</option>
              <option value="30" selected>近 30 天</option>
              <option value="90">近 90 天</option>
              <option value="365">近 365 天</option>
            </select>
          </label>
          <label class="filter-item"><span>平台</span>
            <select id="filter-platform">
              <option value="all" selected>全部平台</option>
              <option value="ios">iOS</option>
              <option value="watchos">watchOS</option>
            </select>
          </label>
          <label class="filter-item"><span>渠道</span>
            <select id="filter-channel">
              <option value="prod" selected>正式（非 Debug）</option>
              <option value="all">全部渠道</option>
              <option value="appstore">App Store</option>
              <option value="testflight">TestFlight</option>
              <option value="unknown">未知渠道</option>
              <option value="debug">仅 Debug</option>
            </select>
          </label>
          <label class="filter-item"><span>版本</span>
            <select id="filter-version">
              <option value="all" selected>全部版本</option>
            </select>
          </label>
        </div>
        <div class="top-right">
          <span id="filter-note" class="filter-note"></span>
          <button id="refresh-btn" type="button" class="btn secondary small">刷新</button>
        </div>
      </div>
    </header>

    <main class="wrap">
      <div id="global-error" class="error-banner hidden" role="alert" style="margin-bottom:16px"></div>

      <!-- View 1: Overview -->
      <section id="view-overview" class="view-panel active" role="tabpanel" aria-labelledby="tab-overview" data-panel="overview">
        <div class="view-stack">
          <div id="health-banner" class="health-banner">
            <div class="health-copy"><h2>正在汇总健康指标…</h2><p>加载核心链路的起播、传输、同步与内容加载结果。</p></div>
          </div>

          <div id="health-grid" class="health-grid" aria-label="核心链路健康度"></div>

          <div id="kpi-grid" class="kpi-grid" aria-label="用户与事件规模"></div>

          <div class="card panel-pad">
            <div class="section-head">
              <div>
                <h2>区间趋势</h2>
                <p class="section-desc" id="trend-range-label">按自然日统计，悬停或使用方向键查看每日明细</p>
              </div>
              <div class="trend-controls">
                <div id="trend-metric-switch" class="segmented" role="group" aria-label="趋势指标">
                  <button type="button" class="active" data-metric="active_users">活跃安装</button>
                  <button type="button" data-metric="new_installs">新增安装</button>
                  <button type="button" data-metric="events">事件量</button>
                  <button type="button" data-metric="sessions">会话数</button>
                  <button type="button" data-metric="error_events">报错事件</button>
                  <button type="button" data-metric="playback_error_rate">播放错误率</button>
                </div>
                <button id="trend-overlay-btn" type="button" class="toggle-chip" aria-pressed="false">叠加报错</button>
              </div>
            </div>
            <div id="trend-kpis" class="trend-kpis"></div>
            <div id="trend-readout" class="trend-readout" aria-live="polite"></div>
            <div id="trend-chart" class="chart-host" tabindex="0" role="img" aria-label="每日趋势折线图">
              <div id="trend-tip" class="chart-tip hidden"></div>
            </div>
            <details class="data-details">
              <summary>查看每日明细表</summary>
              <div id="trend-table" class="table-scroll" style="margin-top:10px"></div>
            </details>
          </div>

          <div class="overview-bottom">
            <div class="card panel-pad">
              <div class="section-head">
                <div>
                  <h2>中国地域速览</h2>
                  <p class="section-desc">按安装最近上报地理位置归组，点击进入完整省级热力图</p>
                </div>
                <button type="button" class="link-btn small" data-goto="users">打开热力地图 →</button>
              </div>
              <div id="overview-geo-summary"></div>
            </div>

            <div class="card panel-pad">
              <div class="section-head">
                <div>
                  <h2>需要关注</h2>
                  <p class="section-desc">所选范围内的失败与报错信号</p>
                </div>
                <button type="button" class="link-btn small" data-goto="stability">进入稳定性 →</button>
              </div>
              <div id="overview-issues" class="issue-list"></div>
            </div>
          </div>
        </div>
      </section>

      <!-- View 2: Releases & Retention -->
      <section id="view-releases" class="view-panel" role="tabpanel" aria-labelledby="tab-releases" data-panel="releases">
        <div class="view-stack">
          <div class="page-head">
            <div>
              <h1>版本与留存</h1>
              <p>跟踪版本升级渗透、各版本稳定性对比与新安装队列回访热力图。</p>
            </div>
          </div>

          <div class="card panel-pad">
            <div class="section-head">
              <div>
                <h2>每日版本渗透趋势</h2>
                <p class="section-desc">按日统计各版本活跃安装数（Top 5 版本 + 其他）</p>
              </div>
            </div>
            <div id="adoption-chart" class="chart-host"></div>
            <div id="adoption-legend" class="chart-legend"></div>
          </div>

          <div class="card">
            <div class="toolbar" style="justify-content:space-between">
              <div>
                <h2 style="font-size:16px;margin:0">版本健康对比</h2>
                <span class="small muted">点击任意版本行可打开检查器，一键筛选全站或查看报错事件</span>
              </div>
              <span id="releases-meta" class="table-meta">-</span>
            </div>
            <div class="table-scroll">
              <table aria-label="版本健康对比表">
                <thead>
                  <tr>
                    <th scope="col">版本号</th>
                    <th scope="col" class="num">累计安装</th>
                    <th scope="col" class="num">区间活跃</th>
                    <th scope="col" class="num">活跃占比</th>
                    <th scope="col" class="num">起播 / 报错率</th>
                    <th scope="col" class="num">传表成功率</th>
                    <th scope="col" class="num col-optional">同步失败</th>
                    <th scope="col" class="col-optional">最近活跃</th>
                  </tr>
                </thead>
                <tbody id="releases-body"><tr><td colspan="8" class="skeleton">进入此视图后加载版本数据</td></tr></tbody>
              </table>
            </div>
          </div>

          <div id="retention-cards" class="retention-cards"></div>

          <div class="card panel-pad">
            <div class="section-head">
              <div>
                <h2>留存队列热力表</h2>
                <p class="section-desc" id="cohort-desc">首次安装队列在 D+1 / D+3 / D+7 / D+14 / D+30 的回访比例；未满周期显示 —</p>
              </div>
            </div>
            <div id="cohort-heatmap" class="table-scroll"></div>
          </div>
        </div>
      </section>

      <!-- View 3: Stability -->
      <section id="view-stability" class="view-panel" role="tabpanel" aria-labelledby="tab-stability" data-panel="stability">
        <div class="view-stack">
          <div class="page-head">
            <div>
              <h1>功能稳定性</h1>
              <p>按所选时间、平台、渠道与版本统计各核心链路健康度；异常与失败优先展示。</p>
            </div>
            <div id="stability-summary" class="summary-chips"></div>
          </div>
          <div class="stability-layout">
            <aside class="card feature-rail" aria-label="功能列表"><div id="feature-list"></div></aside>
            <div id="feature-detail" class="card feature-detail" tabindex="-1"></div>
          </div>
        </div>
      </section>

      <!-- View 4: Users, China Heatmap & Ecosystem -->
      <section id="view-users" class="view-panel" role="tabpanel" aria-labelledby="tab-users" data-panel="users">
        <div class="view-stack">
          <div class="page-head">
            <div>
              <h1>用户与生态画像</h1>
              <p>中国 34 省级行政区热力分布、省市运营商下钻、生态功能开启率与设备环境构成。</p>
            </div>
          </div>

          <div class="card panel-pad">
            <div class="section-head">
              <div>
                <h2>中国地域用户热力图</h2>
                <p class="section-desc" id="geo-caption">包含大陆 31 省市自治区及港澳台；点击任意省区可下钻城市与运营商。</p>
              </div>
              <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap">
                <div id="geo-mode-switch" class="segmented" role="group" aria-label="地域统计口径">
                  <button type="button" class="active" data-geo-mode="installs">累计安装</button>
                  <button type="button" data-geo-mode="active">区间活跃</button>
                </div>
                <button id="geo-clear-province" type="button" class="btn secondary small hidden">返回全国</button>
              </div>
            </div>

            <div class="geo-layout">
              <div>
                <div id="china-map-stage" class="map-stage">
                  <div id="china-map-tooltip" class="map-tooltip hidden"></div>
                </div>
                <div class="map-legend">
                  <div class="map-scale">
                    <span>少</span>
                    <span class="map-swatch" style="background:var(--map-empty)" title="0"></span>
                    <span class="map-swatch" style="background:var(--map-c1)"></span>
                    <span class="map-swatch" style="background:var(--map-c2)"></span>
                    <span class="map-swatch" style="background:var(--map-c3)"></span>
                    <span class="map-swatch" style="background:var(--map-c4)"></span>
                    <span class="map-swatch" style="background:var(--map-c5)"></span>
                    <span>多</span>
                  </div>
                  <span id="geo-legend-note" class="small muted">色阶按平方根分布，兼顾高密度与长尾省区</span>
                </div>
                <div id="geo-quick-regions" class="quick-regions" aria-label="小面积省区与港澳台快捷选择"></div>
              </div>

              <div class="geo-side" id="geo-side-panel">
                <div class="skeleton">正在加载地域分布…</div>
              </div>
            </div>
          </div>

          <div>
            <h2 style="font-size:17px;font-weight:700;margin:4px 0 12px;letter-spacing:-0.015em">生态功能画像</h2>
            <div id="ecosystem-grid" class="eco-grid"></div>
          </div>

          <div class="card panel-pad">
            <div class="section-head">
              <div>
                <h2>环境与设备构成</h2>
                <p class="section-desc">每台安装按最近上报快照归组；受平台、渠道与版本筛选影响</p>
              </div>
              <div id="dist-dims" class="segmented" role="group" aria-label="分布维度">
                <button type="button" class="active" data-dim="version">应用版本</button>
                <button type="button" data-dim="platform">平台</button>
                <button type="button" data-dim="os_version">系统版本</button>
                <button type="button" data-dim="device_model">设备型号</button>
                <button type="button" data-dim="channel">分发渠道</button>
                <button type="button" data-dim="as_org">运营商</button>
              </div>
            </div>
            <div class="two-col" style="align-items:center">
              <div id="dist-donut-host"></div>
              <div>
                <div id="dist-caption" class="section-desc" style="margin-bottom:8px"></div>
                <div id="dist-list" class="dist-list"></div>
              </div>
            </div>
          </div>
        </div>
      </section>

      <!-- View 5: Inspect Center -->
      <section id="view-inspect" class="view-panel" role="tabpanel" aria-labelledby="tab-inspect" data-panel="inspect">
        <div class="view-stack">
          <div class="page-head">
            <div>
              <h1 id="inspect-heading" tabindex="-1">排查中心</h1>
              <p>查看原始事件、按设备查看会话时间线，以及按来源 IP 聚合追踪异常。</p>
            </div>
            <div class="segmented" role="tablist" aria-label="排查视图">
              <button type="button" class="subtab active" data-subtab="events" role="tab" aria-selected="true">原始事件</button>
              <button type="button" class="subtab" data-subtab="installs" role="tab" aria-selected="false">设备档案</button>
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
              <input id="ev-ip" type="text" placeholder="精确 IP" aria-label="按 IP 过滤" style="width:146px">
              <input id="ev-install" type="text" placeholder="install_id（精确匹配）" aria-label="按安装 ID 过滤" style="width:210px">
              <button id="ev-apply" type="button" class="btn secondary small">筛选</button>
              <button id="ev-reset" type="button" class="btn ghost small">重置</button>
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
                    <th scope="col" class="col-optional">设备 ID</th>
                    <th scope="col" style="width:76px">详情</th>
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

          <div id="subview-installs" class="card hidden">
            <div class="toolbar">
              <input id="inst-search" type="text" placeholder="搜索 install_id / 设备型号 / 省市 / IP" aria-label="搜索设备" style="width:280px">
              <select id="inst-sort" aria-label="设备排序">
                <option value="last_seen_at">最近活跃</option>
                <option value="event_count">事件总数</option>
                <option value="first_seen_at">首次安装</option>
              </select>
              <button id="inst-apply" type="button" class="btn secondary small">搜索</button>
              <span id="inst-total-label" class="table-meta">-</span>
            </div>
            <div class="table-scroll">
              <table aria-label="安装设备档案列表">
                <thead>
                  <tr>
                    <th scope="col">设备 / ID</th>
                    <th scope="col">版本 / 渠道</th>
                    <th scope="col" class="col-optional">地区 / 运营商</th>
                    <th scope="col" class="col-optional">生态状态</th>
                    <th scope="col" class="num">事件数</th>
                    <th scope="col">最近活跃</th>
                  </tr>
                </thead>
                <tbody id="installs-body"><tr><td colspan="6" class="skeleton">切换至此页后加载设备档案</td></tr></tbody>
              </table>
            </div>
            <div class="pager">
              <span id="inst-summary">0 台设备</span>
              <div class="pager-btns">
                <button id="inst-prev" type="button" class="btn secondary small">上一页</button>
                <button id="inst-next" type="button" class="btn secondary small">下一页</button>
              </div>
            </div>
          </div>

          <div id="subview-ips" class="card hidden">
            <div class="toolbar">
              <input id="ip-search" type="text" placeholder="筛选当前页 IP / 地区 / 运营商" aria-label="筛选 IP 列表" style="width:250px">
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
                <tbody id="ips-body"><tr><td colspan="7" class="skeleton">切换至此页后加载 IP 聚合</td></tr></tbody>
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

      <!-- View 6: Sponsor Management -->
      <section id="view-sponsor" class="view-panel" role="tabpanel" aria-labelledby="tab-sponsor" data-panel="sponsor">
        <div class="view-stack">
          <div class="page-head">
            <div>
              <h1>赞助管理</h1>
              <p>云控功能闸门、批量发码、激活码库与订阅设备管理。</p>
            </div>
            <div class="segmented" role="tablist" aria-label="赞助管理模块">
              <button type="button" class="sponsor-subtab active" data-sponsor-tab="config" role="tab" aria-selected="true">云控中心</button>
              <button type="button" class="sponsor-subtab" data-sponsor-tab="generate" role="tab" aria-selected="false">发码工作台</button>
              <button type="button" class="sponsor-subtab" data-sponsor-tab="codes" role="tab" aria-selected="false">激活码库</button>
              <button type="button" class="sponsor-subtab" data-sponsor-tab="subscribers" role="tab" aria-selected="false">订阅与设备</button>
            </div>
          </div>

          <div id="sponsor-notice" class="hidden" role="status"></div>

          <!-- Sub-panel 1: Cloud Config -->
          <div id="sponsor-panel-config" class="view-stack">
            <div id="sponsor-kpi-grid" class="sponsor-kpi-grid"></div>
            <div class="card panel-pad">
              <div class="section-head">
                <div>
                  <h2>云控开关与策略</h2>
                  <p id="sponsor-config-meta" class="section-desc">加载中…</p>
                </div>
                <div style="display:flex;gap:8px;flex-wrap:wrap">
                  <button id="sp-cfg-reload-btn" type="button" class="btn secondary small">重新加载</button>
                  <button id="sp-cfg-save-btn" type="button" class="btn small">保存并发布</button>
                </div>
              </div>
              <div id="sponsor-config-form-body" class="sponsor-config-body">
                <div class="skeleton">进入此视图后加载云控配置</div>
              </div>
            </div>
            <div class="card panel-pad">
              <div class="section-head">
                <div>
                  <h2>最近管理操作</h2>
                  <p class="section-desc">仅记录操作摘要，不保存激活码明文或会话令牌</p>
                </div>
              </div>
              <div id="sponsor-audit-list" class="sponsor-audit-list"></div>
            </div>
          </div>

          <!-- Sub-panel 2: Code Generator -->
          <div id="sponsor-panel-generate" class="view-stack hidden">
            <div class="card panel-pad">
              <div class="section-head">
                <div>
                  <h2>批量生成激活码</h2>
                  <p class="section-desc">数据库仅保存 SHA-256 哈希与末四位，明文仅在生成瞬间返回一次。</p>
                </div>
              </div>
              <div class="sponsor-preset-row">
                <div class="segmented" role="group" aria-label="快捷时长">
                  <button type="button" class="active" data-gen-preset="30">30 天</button>
                  <button type="button" data-gen-preset="90">90 天</button>
                  <button type="button" data-gen-preset="365">365 天</button>
                  <button type="button" data-gen-preset="custom">自定义</button>
                </div>
              </div>
              <div class="sponsor-field-grid">
                <label class="sponsor-field">
                  <span class="field-label">时长（天，1–3650）</span>
                  <input id="sp-gen-days" type="number" class="sponsor-input" min="1" max="3650" value="30">
                </label>
                <label class="sponsor-field">
                  <span class="field-label">数量（1–50）</span>
                  <input id="sp-gen-count" type="number" class="sponsor-input" min="1" max="50" value="1">
                </label>
                <label class="sponsor-field">
                  <span class="field-label">批次标签（可选）</span>
                  <input id="sp-gen-batch" type="text" class="sponsor-input" maxlength="64" placeholder="如 2027-01-爱发电">
                </label>
                <label class="sponsor-field">
                  <span class="field-label">备注（可选）</span>
                  <input id="sp-gen-note" type="text" class="sponsor-input" maxlength="200" placeholder="发放渠道或用途说明">
                </label>
              </div>
              <div style="margin-top:14px">
                <button id="sp-gen-submit" type="button" class="btn">生成激活码</button>
              </div>
            </div>

            <div id="sp-gen-result-card" class="card panel-pad hidden">
              <div class="section-head">
                <div>
                  <h2>本次生成结果（请立即复制）</h2>
                  <p id="sp-gen-summary" class="section-desc"></p>
                </div>
                <button id="sp-gen-copy" type="button" class="btn secondary small">复制全部</button>
              </div>
              <textarea id="sp-gen-output" class="sponsor-code-sheet" readonly rows="8"></textarea>
            </div>
          </div>

          <!-- Sub-panel 3: Code Library -->
          <div id="sponsor-panel-codes" class="card hidden">
            <div class="toolbar">
              <select id="sp-codes-status" aria-label="激活码状态">
                <option value="all" selected>全部状态</option>
                <option value="unused">未使用</option>
                <option value="redeemed">已兑换</option>
                <option value="revoked">已作废</option>
              </select>
              <input id="sp-codes-q" type="text" placeholder="搜索末四位 / 批次 / 备注 / 订阅ID" aria-label="搜索激活码" style="width:260px">
              <button id="sp-codes-apply" type="button" class="btn secondary small">筛选</button>
              <span id="sp-codes-total" class="table-meta">-</span>
            </div>
            <div class="table-scroll">
              <table aria-label="激活码库">
                <thead>
                  <tr>
                    <th scope="col">激活码</th>
                    <th scope="col" class="num">时长</th>
                    <th scope="col">状态</th>
                    <th scope="col">批次</th>
                    <th scope="col">备注</th>
                    <th scope="col">创建 / 兑换记录</th>
                    <th scope="col" style="width:80px">操作</th>
                  </tr>
                </thead>
                <tbody id="sp-codes-body"><tr><td colspan="7" class="skeleton">切换至此页后加载激活码库</td></tr></tbody>
              </table>
            </div>
            <div class="pager">
              <span id="sp-codes-summary">0 枚</span>
              <div class="pager-btns">
                <button id="sp-codes-prev" type="button" class="btn secondary small">上一页</button>
                <button id="sp-codes-next" type="button" class="btn secondary small">下一页</button>
              </div>
            </div>
          </div>

          <!-- Sub-panel 4: Subscribers & Devices -->
          <div id="sponsor-panel-subscribers" class="view-stack hidden">
            <div class="card">
              <div class="toolbar">
                <select id="sp-subs-status" aria-label="订阅状态">
                  <option value="all" selected>全部订阅</option>
                  <option value="active">有效中</option>
                  <option value="expired">已到期</option>
                  <option value="revoked">已停用</option>
                  <option value="subscription">赞助订阅</option>
                  <option value="trial">新用户试用</option>
                  <option value="legacy_grace">老用户过渡</option>
                </select>
                <input id="sp-subs-q" type="text" placeholder="搜索 GC-ID / 备注 / 设备 ID 或名称" aria-label="搜索订阅" style="width:280px">
                <button id="sp-subs-apply" type="button" class="btn secondary small">搜索</button>
                <span id="sp-subs-total" class="table-meta">-</span>
              </div>
            </div>
            <div id="sp-subs-list" class="sponsor-subs-list">
              <div class="card panel-pad"><div class="skeleton">切换至此页后加载订阅列表</div></div>
            </div>
            <div class="card pager">
              <span id="sp-subs-summary">0 条</span>
              <div class="pager-btns">
                <button id="sp-subs-prev" type="button" class="btn secondary small">上一页</button>
                <button id="sp-subs-next" type="button" class="btn secondary small">下一页</button>
              </div>
            </div>
          </div>
        </div>
      </section>
    </main>
  </div>
</div>

<!-- Inspector Drawer -->
<div id="drawer-backdrop" class="drawer-backdrop" aria-hidden="true"></div>
<aside id="inspector-drawer" class="inspector-drawer" role="dialog" aria-modal="true" aria-labelledby="drawer-title" aria-hidden="true">
  <div class="drawer-head">
    <div style="min-width:0">
      <h3 id="drawer-title">详情</h3>
      <div id="drawer-sub" class="drawer-sub"></div>
    </div>
    <button id="drawer-close" type="button" class="btn secondary icon-only" aria-label="关闭详情面板">×</button>
  </div>
  <div id="drawer-body" class="drawer-body"></div>
</aside>
`;
}
