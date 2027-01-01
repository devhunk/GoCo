import {
  CHINA_PROVINCE_BY_CODE,
  CHINA_PROVINCE_META,
  chinaProvinceFullName,
  chinaProvinceName,
  countryDisplayName,
  isGreaterChinaCountry,
  normalizeChinaProvince,
} from "./telemetry-geo.js";

const VALID_FILTER_CHANNELS = new Set(["prod", "all", "appstore", "testflight", "unknown", "debug"]);
const VALID_FILTER_PLATFORMS = new Set(["all", "ios", "watchos"]);
const VALID_INSTALL_SORTS = new Set(["last_seen_at", "event_count", "first_seen_at"]);
const COHORT_OFFSETS = [1, 3, 7, 14, 30];

const ERROR_EVENT_EXPR = `(
  event_name = 'playback_error'
  OR json_extract(props_json, '$.outcome') IN ('failed', 'error')
  OR json_extract(props_json, '$.result_status') = 'error'
  OR json_extract(props_json, '$.action') = 'submit_failed'
)`;

function isPlainObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function stripControlChars(str) {
  return String(str).replace(/[\u0000-\u001f\u007f]/g, "");
}

export function shiftUtcDay(dayStr, deltaDays) {
  const [y, m, d] = dayStr.split("-").map((part) => Number.parseInt(part, 10));
  const dt = new Date(Date.UTC(y, m - 1, d + deltaDays));
  return dt.toISOString().slice(0, 10);
}

function getUtcWeekStart(dayStr) {
  const [y, m, d] = dayStr.split("-").map((part) => Number.parseInt(part, 10));
  const dt = new Date(Date.UTC(y, m - 1, d));
  const day = dt.getUTCDay();
  const offset = day === 0 ? -6 : 1 - day;
  dt.setUTCDate(dt.getUTCDate() + offset);
  return dt.toISOString().slice(0, 10);
}

export function parseIntParam(raw, fallback, min, max) {
  if (raw === null || raw === undefined || raw === "") return fallback;
  if (!/^\d+$/.test(String(raw).trim())) return fallback;
  const val = Number.parseInt(String(raw).trim(), 10);
  if (!Number.isSafeInteger(val)) return fallback;
  return Math.min(max, Math.max(min, val));
}

export function parseFilterParams(url, nowMs) {
  const days = parseIntParam(url.searchParams.get("days"), 30, 1, 365);
  const rawPlatform = (url.searchParams.get("platform") || "all").trim();
  const platform = VALID_FILTER_PLATFORMS.has(rawPlatform) ? rawPlatform : "all";
  const rawChannel = (url.searchParams.get("channel") || "prod").trim();
  const channel = VALID_FILTER_CHANNELS.has(rawChannel) ? rawChannel : "prod";
  const rawVersion = stripControlChars(
    (url.searchParams.get("version") || url.searchParams.get("app_version") || "").trim(),
  ).slice(0, 64);
  const version = !rawVersion || rawVersion === "all" ? "all" : rawVersion;
  const endDay = new Date(nowMs).toISOString().slice(0, 10);
  const startDay = shiftUtcDay(endDay, -(days - 1));
  return { days, platform, channel, version, startDay, endDay };
}

export function buildWhereClause(
  conditions,
  bindings,
  { platformCol, channelCol, versionCol, platform, channel, version },
) {
  if (platform !== "all") {
    conditions.push(`${platformCol} = ?`);
    bindings.push(platform);
  }
  if (channel === "prod") {
    conditions.push(`${channelCol} != ?`);
    bindings.push("debug");
  } else if (channel !== "all") {
    conditions.push(`${channelCol} = ?`);
    bindings.push(channel);
  }
  if (versionCol && version && version !== "all") {
    conditions.push(`${versionCol} = ?`);
    bindings.push(version);
  }
}

export async function queryAllRows(db, sql, bindings = []) {
  const stmt = bindings.length > 0 ? db.prepare(sql).bind(...bindings) : db.prepare(sql);
  const res = await stmt.all();
  return Array.isArray(res?.results) ? res.results : [];
}

export async function queryFirstRow(db, sql, bindings = []) {
  const stmt = bindings.length > 0 ? db.prepare(sql).bind(...bindings) : db.prepare(sql);
  return (await stmt.first()) || null;
}

export function roundRate(num, denom) {
  if (!denom || denom <= 0) return 0;
  return Math.round((num / denom) * 10000) / 10000;
}

function buildDelta(current, previous) {
  const cur = Number(current || 0);
  const prev = Number(previous || 0);
  return {
    current: cur,
    previous: prev,
    diff: cur - prev,
    rate: prev > 0 ? roundRate(cur - prev, prev) : null,
  };
}

export function normalizeBucketRows(rows) {
  return rows.map((row) => ({
    key: row.key === null || row.key === undefined ? "" : String(row.key),
    count: Number(row.count || 0),
  }));
}

function parseJsonObject(raw) {
  try {
    const parsed = JSON.parse(raw || "{}");
    return isPlainObject(parsed) ? parsed : {};
  } catch {
    return {};
  }
}

function parseJsonStringArray(raw) {
  if (!raw) return [];
  try {
    const parsed = JSON.parse(raw);
    if (!Array.isArray(parsed)) return [];
    return parsed.map((v) => String(v || "").trim()).filter(Boolean);
  } catch {
    return [];
  }
}

function escapeLikePattern(str) {
  return String(str).replace(/[\\%_]/g, "\\$&");
}

function serializeEventRow(row) {
  return {
    event_id: row.event_id,
    install_id: row.install_id,
    session_id: row.session_id,
    event_name: row.event_name,
    occurred_at: row.occurred_at,
    received_at: row.received_at,
    received_day: row.received_day,
    platform: row.platform,
    app_version: row.app_version,
    app_build: row.app_build,
    distribution_channel: row.distribution_channel,
    os_version: row.os_version,
    device_model: row.device_model,
    locale: row.locale,
    timezone: row.timezone,
    ip: row.ip,
    country: row.country,
    region: row.region,
    city: row.city,
    asn: row.asn === null || row.asn === undefined ? null : Number(row.asn),
    as_org: row.as_org,
    properties: parseJsonObject(row.props_json),
  };
}

function serializeInstallRow(row) {
  return {
    install_id: row.install_id,
    platform: row.platform,
    first_seen_at: row.first_seen_at,
    last_seen_at: row.last_seen_at,
    first_seen_day: row.first_seen_day,
    last_app_version: row.last_app_version,
    last_app_build: row.last_app_build,
    last_distribution_channel: row.last_distribution_channel,
    last_os_version: row.last_os_version,
    last_device_model: row.last_device_model,
    last_locale: row.last_locale,
    last_timezone: row.last_timezone,
    last_ip: row.last_ip,
    last_country: row.last_country || "",
    last_region: row.last_region || "",
    last_city: row.last_city || "",
    last_asn: row.last_asn === null || row.last_asn === undefined ? null : Number(row.last_asn),
    last_as_org: row.last_as_org || "",
    province_code: normalizeChinaProvince(row.last_country, row.last_region),
    watch_paired: row.watch_paired === null || row.watch_paired === undefined ? null : Number(row.watch_paired) === 1,
    watch_app_installed: row.watch_app_installed === null || row.watch_app_installed === undefined ? null : Number(row.watch_app_installed) === 1,
    connected_platforms: parseJsonStringArray(row.connected_platforms_json),
    installed_plugin_count: row.installed_plugin_count === null || row.installed_plugin_count === undefined ? null : Number(row.installed_plugin_count),
    event_count: Number(row.event_count || 0),
  };
}

export async function computeCohortRetention(db, filters, offsetDays) {
  const cutoffDay = shiftUtcDay(filters.endDay, -offsetDays);
  const instConds = ["i.first_seen_day <= ?"];
  const instBindings = [cutoffDay];
  buildWhereClause(instConds, instBindings, {
    platformCol: "i.platform",
    channelCol: "i.last_distribution_channel",
    versionCol: "i.last_app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });

  const retJoinConds = [
    "d.install_id = i.install_id",
    `d.day = date(i.first_seen_day, '+${offsetDays} day')`,
  ];
  const retJoinBindings = [];
  if (filters.channel === "prod") {
    retJoinConds.push("d.distribution_channel != ?");
    retJoinBindings.push("debug");
  } else if (filters.channel !== "all") {
    retJoinConds.push("d.distribution_channel = ?");
    retJoinBindings.push(filters.channel);
  }

  const row = await queryFirstRow(
    db,
    `SELECT
      COUNT(DISTINCT i.install_id) AS eligible,
      COUNT(DISTINCT d.install_id) AS retained
    FROM telemetry_installs i
    LEFT JOIN telemetry_daily_active d ON ${retJoinConds.join(" AND ")}
    WHERE ${instConds.join(" AND ")}`,
    [...retJoinBindings, ...instBindings],
  );

  const eligible = Number(row?.eligible || 0);
  const retained = Number(row?.retained || 0);
  return { eligible, retained, rate: roundRate(retained, eligible) };
}

export function formatFilters(filters) {
  return {
    days: filters.days,
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
    start_day: filters.startDay,
    end_day: filters.endDay,
  };
}

export async function computeOverview(db, filters) {
  const wauStart = shiftUtcDay(filters.endDay, -6);
  const mauStart = shiftUtcDay(filters.endDay, -29);
  const prevEndDay = shiftUtcDay(filters.startDay, -1);
  const prevStartDay = shiftUtcDay(prevEndDay, -(filters.days - 1));

  const activeDayConds = ["day = ?"];
  const activeDayBindings = [filters.endDay];
  buildWhereClause(activeDayConds, activeDayBindings, {
    platformCol: "platform",
    channelCol: "distribution_channel",
    versionCol: "app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });

  const wauConds = ["day >= ? AND day <= ?"];
  const wauBindings = [wauStart, filters.endDay];
  buildWhereClause(wauConds, wauBindings, {
    platformCol: "platform",
    channelCol: "distribution_channel",
    versionCol: "app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });

  const mauConds = ["day >= ? AND day <= ?"];
  const mauBindings = [mauStart, filters.endDay];
  buildWhereClause(mauConds, mauBindings, {
    platformCol: "platform",
    channelCol: "distribution_channel",
    versionCol: "app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });

  const instConds = ["1 = 1"];
  const instBindings = [];
  buildWhereClause(instConds, instBindings, {
    platformCol: "platform",
    channelCol: "last_distribution_channel",
    versionCol: "last_app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });
  const instWhere = instConds.join(" AND ");

  // Available versions are intentionally NOT constrained by filters.version
  const verListConds = ["last_app_version != ''"];
  const verListBindings = [];
  buildWhereClause(verListConds, verListBindings, {
    platformCol: "platform",
    channelCol: "last_distribution_channel",
    platform: filters.platform,
    channel: filters.channel,
  });

  // Watch pairing ecosystem defaults to iOS installs when viewing all platforms
  const watchEcoConds = ["1 = 1"];
  const watchEcoBindings = [];
  buildWhereClause(watchEcoConds, watchEcoBindings, {
    platformCol: "platform",
    channelCol: "last_distribution_channel",
    versionCol: "last_app_version",
    platform: filters.platform === "all" ? "ios" : filters.platform,
    channel: filters.channel,
    version: filters.version,
  });
  const watchEcoWhere = watchEcoConds.join(" AND ");

  const newInstConds = ["first_seen_day >= ? AND first_seen_day <= ?"];
  const newInstBindings = [filters.startDay, filters.endDay];
  buildWhereClause(newInstConds, newInstBindings, {
    platformCol: "platform",
    channelCol: "last_distribution_channel",
    versionCol: "last_app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });

  const prevNewInstConds = ["first_seen_day >= ? AND first_seen_day <= ?"];
  const prevNewInstBindings = [prevStartDay, prevEndDay];
  buildWhereClause(prevNewInstConds, prevNewInstBindings, {
    platformCol: "platform",
    channelCol: "last_distribution_channel",
    versionCol: "last_app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });

  const evConds = ["received_day >= ? AND received_day <= ?"];
  const evBindings = [filters.startDay, filters.endDay];
  buildWhereClause(evConds, evBindings, {
    platformCol: "platform",
    channelCol: "distribution_channel",
    versionCol: "app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });
  const evWhere = evConds.join(" AND ");

  const prevEvConds = ["received_day >= ? AND received_day <= ?"];
  const prevEvBindings = [prevStartDay, prevEndDay];
  buildWhereClause(prevEvConds, prevEvBindings, {
    platformCol: "platform",
    channelCol: "distribution_channel",
    versionCol: "app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });

  const daRangeConds = ["day >= ? AND day <= ?"];
  const daRangeBindings = [filters.startDay, filters.endDay];
  buildWhereClause(daRangeConds, daRangeBindings, {
    platformCol: "platform",
    channelCol: "distribution_channel",
    versionCol: "app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });

  const prevDaRangeConds = ["day >= ? AND day <= ?"];
  const prevDaRangeBindings = [prevStartDay, prevEndDay];
  buildWhereClause(prevDaRangeConds, prevDaRangeBindings, {
    platformCol: "platform",
    channelCol: "distribution_channel",
    versionCol: "app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });

  const [
    dauRow,
    wauRow,
    mauRow,
    totalInstRow,
    totalEvRow,
    newInstRows,
    daTrendRows,
    evTrendRows,
    curActiveRow,
    prevDaRow,
    prevNewInstRow,
    prevEvRow,
    d1,
    d7,
    d30,
    availableVersionsRows,
    distPlatform,
    distVersion,
    distOs,
    distModel,
    distChannel,
    distCountry,
    distRegion,
    distAsOrg,
    watchEcoRow,
    ecoRows,
    icloudRows,
    audioOutputRows,
    geoRawRows,
  ] = await Promise.all([
    queryFirstRow(db, `SELECT COUNT(DISTINCT install_id) AS cnt FROM telemetry_daily_active WHERE ${activeDayConds.join(" AND ")}`, activeDayBindings),
    queryFirstRow(db, `SELECT COUNT(DISTINCT install_id) AS cnt FROM telemetry_daily_active WHERE ${wauConds.join(" AND ")}`, wauBindings),
    queryFirstRow(db, `SELECT COUNT(DISTINCT install_id) AS cnt FROM telemetry_daily_active WHERE ${mauConds.join(" AND ")}`, mauBindings),
    queryFirstRow(db, `SELECT COUNT(*) AS cnt FROM telemetry_installs WHERE ${instWhere}`, instBindings),
    queryFirstRow(db, `SELECT COUNT(*) AS cnt FROM telemetry_events WHERE ${evWhere}`, evBindings),
    queryAllRows(db, `SELECT first_seen_day AS day, COUNT(*) AS cnt FROM telemetry_installs WHERE ${newInstConds.join(" AND ")} GROUP BY first_seen_day`, newInstBindings),
    queryAllRows(db, `SELECT day, COUNT(DISTINCT install_id) AS active_users, SUM(events_count) AS events, SUM(sessions_count) AS sessions FROM telemetry_daily_active WHERE ${daRangeConds.join(" AND ")} GROUP BY day ORDER BY day ASC`, daRangeBindings),
    queryAllRows(
      db,
      `SELECT
        received_day AS day,
        SUM(CASE WHEN ${ERROR_EVENT_EXPR} THEN 1 ELSE 0 END) AS error_events,
        SUM(CASE WHEN event_name = 'playback_start' THEN 1 ELSE 0 END) AS playback_starts,
        SUM(CASE WHEN event_name = 'playback_error' THEN 1 ELSE 0 END) AS playback_errors
      FROM telemetry_events
      WHERE ${evWhere}
      GROUP BY received_day`,
      evBindings,
    ),
    queryFirstRow(db, `SELECT COUNT(DISTINCT install_id) AS active_users, SUM(events_count) AS events, SUM(sessions_count) AS sessions FROM telemetry_daily_active WHERE ${daRangeConds.join(" AND ")}`, daRangeBindings),
    queryFirstRow(db, `SELECT COUNT(DISTINCT install_id) AS active_users, SUM(events_count) AS events, SUM(sessions_count) AS sessions FROM telemetry_daily_active WHERE ${prevDaRangeConds.join(" AND ")}`, prevDaRangeBindings),
    queryFirstRow(db, `SELECT COUNT(*) AS cnt FROM telemetry_installs WHERE ${prevNewInstConds.join(" AND ")}`, prevNewInstBindings),
    queryFirstRow(db, `SELECT COUNT(*) AS cnt, SUM(CASE WHEN ${ERROR_EVENT_EXPR} THEN 1 ELSE 0 END) AS error_events FROM telemetry_events WHERE ${prevEvConds.join(" AND ")}`, prevEvBindings),
    computeCohortRetention(db, filters, 1),
    computeCohortRetention(db, filters, 7),
    computeCohortRetention(db, filters, 30),
    queryAllRows(db, `SELECT last_app_version AS key, COUNT(*) AS count FROM telemetry_installs WHERE ${verListConds.join(" AND ")} GROUP BY last_app_version ORDER BY count DESC, last_app_version DESC LIMIT 30`, verListBindings),
    queryAllRows(db, `SELECT platform AS key, COUNT(*) AS count FROM telemetry_installs WHERE ${instWhere} GROUP BY platform ORDER BY count DESC LIMIT 20`, instBindings),
    queryAllRows(db, `SELECT last_app_version AS key, COUNT(*) AS count FROM telemetry_installs WHERE ${instWhere} GROUP BY last_app_version ORDER BY count DESC LIMIT 20`, instBindings),
    queryAllRows(db, `SELECT last_os_version AS key, COUNT(*) AS count FROM telemetry_installs WHERE ${instWhere} GROUP BY last_os_version ORDER BY count DESC LIMIT 20`, instBindings),
    queryAllRows(db, `SELECT last_device_model AS key, COUNT(*) AS count FROM telemetry_installs WHERE ${instWhere} GROUP BY last_device_model ORDER BY count DESC LIMIT 20`, instBindings),
    queryAllRows(db, `SELECT last_distribution_channel AS key, COUNT(*) AS count FROM telemetry_installs WHERE ${instWhere} GROUP BY last_distribution_channel ORDER BY count DESC LIMIT 20`, instBindings),
    queryAllRows(db, `SELECT last_country AS key, COUNT(*) AS count FROM telemetry_installs WHERE ${instWhere} GROUP BY last_country ORDER BY count DESC LIMIT 20`, instBindings),
    queryAllRows(db, `SELECT last_region AS key, COUNT(*) AS count FROM telemetry_installs WHERE ${instWhere} GROUP BY last_region ORDER BY count DESC LIMIT 20`, instBindings),
    queryAllRows(db, `SELECT last_as_org AS key, COUNT(*) AS count FROM telemetry_installs WHERE ${instWhere} GROUP BY last_as_org ORDER BY count DESC LIMIT 20`, instBindings),
    queryFirstRow(
      db,
      `SELECT
        COUNT(*) AS scope_total,
        SUM(CASE WHEN watch_paired = 1 THEN 1 ELSE 0 END) AS watch_paired,
        SUM(CASE WHEN watch_paired = 0 THEN 1 ELSE 0 END) AS watch_unpaired,
        SUM(CASE WHEN watch_app_installed = 1 THEN 1 ELSE 0 END) AS watch_app_installed,
        SUM(CASE WHEN watch_app_installed = 0 THEN 1 ELSE 0 END) AS watch_app_not_installed
      FROM telemetry_installs
      WHERE ${watchEcoWhere}`,
      watchEcoBindings,
    ),
    queryAllRows(
      db,
      `SELECT connected_platforms_json, installed_plugin_count FROM telemetry_installs WHERE ${instWhere}`,
      instBindings,
    ),
    queryAllRows(
      db,
      `WITH latest_launch AS (
        SELECT
          install_id,
          json_extract(props_json, '$.icloud_sync_enabled') AS icloud_sync,
          ROW_NUMBER() OVER (PARTITION BY install_id ORDER BY received_at DESC, event_id ASC) AS rn
        FROM telemetry_events
        WHERE ${evWhere}
          AND event_name = 'app_launch'
          AND json_extract(props_json, '$.icloud_sync_enabled') IS NOT NULL
      )
      SELECT icloud_sync AS val, COUNT(*) AS cnt
      FROM latest_launch
      WHERE rn = 1
      GROUP BY icloud_sync`,
      evBindings,
    ),
    queryAllRows(
      db,
      `SELECT COALESCE(json_extract(props_json, '$.audio_output'), '') AS key, COUNT(*) AS count
      FROM telemetry_events
      WHERE ${evWhere}
        AND event_name = 'playback_start'
        AND COALESCE(json_extract(props_json, '$.audio_output'), '') != ''
      GROUP BY key
      ORDER BY count DESC
      LIMIT 12`,
      evBindings,
    ),
    queryAllRows(
      db,
      `SELECT last_country AS country, last_region AS region, COUNT(*) AS count
      FROM telemetry_installs
      WHERE ${instWhere}
      GROUP BY last_country, last_region`,
      instBindings,
    ),
  ]);

  const daByDay = new Map(daTrendRows.map((r) => [r.day, r]));
  const evByDay = new Map(evTrendRows.map((r) => [r.day, r]));
  const newByDay = new Map(newInstRows.map((r) => [r.day, Number(r.cnt || 0)]));
  let newInstallsInRange = 0;
  let errorEventsInRange = 0;
  const dailyTrend = [];
  for (let i = 0; i < filters.days; i += 1) {
    const day = shiftUtcDay(filters.startDay, i);
    const da = daByDay.get(day);
    const ev = evByDay.get(day);
    const newCnt = newByDay.get(day) || 0;
    const errCnt = Number(ev?.error_events || 0);
    newInstallsInRange += newCnt;
    errorEventsInRange += errCnt;
    dailyTrend.push({
      day,
      active_users: Number(da?.active_users || 0),
      new_installs: newCnt,
      events: Number(da?.events || 0),
      sessions: Number(da?.sessions || 0),
      error_events: errCnt,
      playback_starts: Number(ev?.playback_starts || 0),
      playback_errors: Number(ev?.playback_errors || 0),
    });
  }

  // Ecosystem aggregation
  const platformCounts = new Map();
  const pluginBuckets = { "0": 0, "1": 0, "2-3": 0, "4+": 0, unknown: 0 };
  for (const row of ecoRows) {
    const connected = parseJsonStringArray(row.connected_platforms_json);
    const seen = new Set(connected);
    for (const plat of seen) {
      platformCounts.set(plat, (platformCounts.get(plat) || 0) + 1);
    }
    const pCnt = row.installed_plugin_count;
    if (pCnt === null || pCnt === undefined || pCnt === "") {
      pluginBuckets.unknown += 1;
    } else {
      const n = Number(pCnt);
      if (!Number.isFinite(n) || n < 0) pluginBuckets.unknown += 1;
      else if (n === 0) pluginBuckets["0"] += 1;
      else if (n === 1) pluginBuckets["1"] += 1;
      else if (n <= 3) pluginBuckets["2-3"] += 1;
      else pluginBuckets["4+"] += 1;
    }
  }

  const scopeTotal = Number(watchEcoRow?.scope_total || 0);
  const wPaired = Number(watchEcoRow?.watch_paired || 0);
  const wUnpaired = Number(watchEcoRow?.watch_unpaired || 0);
  const wInstalled = Number(watchEcoRow?.watch_app_installed || 0);
  const wNotInstalled = Number(watchEcoRow?.watch_app_not_installed || 0);

  let icloudEnabled = 0;
  let icloudDisabled = 0;
  for (const row of icloudRows) {
    if (Number(row.val) === 1 || row.val === true) icloudEnabled += Number(row.cnt || 0);
    else icloudDisabled += Number(row.cnt || 0);
  }

  // Geo summary for overview card
  const geoAgg = aggregateGeoSummary(geoRawRows);

  const curActiveUsers = Number(curActiveRow?.active_users || 0);
  const curEvents = Number(curActiveRow?.events || 0);
  const curSessions = Number(curActiveRow?.sessions || 0);
  const prevActiveUsers = Number(prevDaRow?.active_users || 0);
  const prevEvents = Number(prevDaRow?.events || 0);
  const prevSessions = Number(prevDaRow?.sessions || 0);
  const prevNewInstalls = Number(prevNewInstRow?.cnt || 0);
  const prevErrorEvents = Number(prevEvRow?.error_events || 0);

  const activeToday = Number(dauRow?.cnt || 0);
  return {
    ok: true,
    filters: formatFilters(filters),
    available_versions: availableVersionsRows.map((r) => ({
      version: String(r.key || ""),
      count: Number(r.count || 0),
    })),
    kpis: {
      dau: activeToday,
      active_today: activeToday,
      wau: Number(wauRow?.cnt || 0),
      mau: Number(mauRow?.cnt || 0),
      total_installs: Number(totalInstRow?.cnt || 0),
      total_events: Number(totalEvRow?.cnt || 0),
      new_installs_in_range: newInstallsInRange,
      error_events_in_range: errorEventsInRange,
    },
    previous_period: {
      start_day: prevStartDay,
      end_day: prevEndDay,
      active_users: prevActiveUsers,
      new_installs: prevNewInstalls,
      events: prevEvents,
      sessions: prevSessions,
      error_events: prevErrorEvents,
    },
    deltas: {
      active_users: buildDelta(curActiveUsers, prevActiveUsers),
      new_installs: buildDelta(newInstallsInRange, prevNewInstalls),
      events: buildDelta(curEvents, prevEvents),
      sessions: buildDelta(curSessions, prevSessions),
      error_events: buildDelta(errorEventsInRange, prevErrorEvents),
    },
    daily_trend: dailyTrend,
    retention: { d1, d7, d30 },
    ecosystem: {
      watch_paired: {
        paired: wPaired,
        unpaired: wUnpaired,
        unknown: Math.max(0, scopeTotal - wPaired - wUnpaired),
        scope: filters.platform === "all" ? "ios" : filters.platform,
      },
      watch_app_installed: {
        installed: wInstalled,
        not_installed: wNotInstalled,
        unknown: Math.max(0, scopeTotal - wInstalled - wNotInstalled),
        scope: filters.platform === "all" ? "ios" : filters.platform,
      },
      connected_platforms: Array.from(platformCounts.entries())
        .map(([key, count]) => ({ key, count }))
        .sort((a, b) => b.count - a.count || a.key.localeCompare(b.key)),
      plugin_count_buckets: ["0", "1", "2-3", "4+", "unknown"].map((key) => ({
        key,
        count: pluginBuckets[key],
      })),
      icloud_sync_enabled: {
        enabled: icloudEnabled,
        disabled: icloudDisabled,
        total: icloudEnabled + icloudDisabled,
      },
      audio_output: normalizeBucketRows(audioOutputRows),
    },
    geo_summary: geoAgg,
    distributions: {
      platform: normalizeBucketRows(distPlatform),
      version: normalizeBucketRows(distVersion),
      os_version: normalizeBucketRows(distOs),
      device_model: normalizeBucketRows(distModel),
      channel: normalizeBucketRows(distChannel),
      country: normalizeBucketRows(distCountry),
      region: normalizeBucketRows(distRegion),
      as_org: normalizeBucketRows(distAsOrg),
    },
  };
}

function aggregateGeoSummary(rows) {
  const provMap = new Map();
  const overseasMap = new Map();
  let total = 0;
  let chinaTotal = 0;
  let chinaUnknown = 0;
  let overseasTotal = 0;
  let unknownTotal = 0;

  for (const row of rows) {
    const cnt = Number(row.count || 0);
    if (cnt <= 0) continue;
    total += cnt;
    const country = String(row.country || "").trim().toUpperCase();
    const provCode = normalizeChinaProvince(country, row.region);
    if (provCode) {
      chinaTotal += cnt;
      if (provCode === "CN_UNKNOWN") {
        chinaUnknown += cnt;
      } else {
        provMap.set(provCode, (provMap.get(provCode) || 0) + cnt);
      }
    } else if (!country) {
      unknownTotal += cnt;
    } else {
      overseasTotal += cnt;
      overseasMap.set(country, (overseasMap.get(country) || 0) + cnt);
    }
  }

  const topProvinces = Array.from(provMap.entries())
    .map(([code, count]) => ({
      code,
      name: chinaProvinceName(code),
      count,
      share: roundRate(count, total),
    }))
    .sort((a, b) => b.count - a.count || a.code.localeCompare(b.code))
    .slice(0, 6);

  const topOverseas = Array.from(overseasMap.entries())
    .map(([code, count]) => ({
      code,
      name: countryDisplayName(code),
      count,
      share: roundRate(count, total),
    }))
    .sort((a, b) => b.count - a.count || a.code.localeCompare(b.code))
    .slice(0, 5);

  return {
    total,
    china_total: chinaTotal,
    china_unknown: chinaUnknown,
    overseas_total: overseasTotal,
    unknown_total: unknownTotal,
    top_provinces: topProvinces,
    top_overseas: topOverseas,
  };
}

export async function computeFeatures(db, filters) {
  const baseConds = ["received_day >= ? AND received_day <= ?"];
  const baseBindings = [filters.startDay, filters.endDay];
  buildWhereClause(baseConds, baseBindings, {
    platformCol: "platform",
    channelCol: "distribution_channel",
    versionCol: "app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });
  const baseWhere = baseConds.join(" AND ");

  const [
    playbackCounts,
    pbByPlatform,
    pbByMode,
    pbByQuality,
    pbErrors,
    wtByChannel,
    wtByOutcome,
    wtByFailure,
    syncByType,
    syncByOutcome,
    syncByError,
    syncByTypeOutcome,
    pluginByAction,
    pluginByOutcome,
    topPlugins,
    searchByStatus,
    searchByLatency,
    lyricsByOutcome,
    lyricsBySource,
    lyricsByLatency,
    updateByAction,
    updateByChannel,
    updateByOutcome,
    feedbackByAction,
    feedbackByCategory,
  ] = await Promise.all([
    queryFirstRow(
      db,
      `SELECT
        SUM(CASE WHEN event_name = 'playback_start' THEN 1 ELSE 0 END) AS starts,
        SUM(CASE WHEN event_name = 'playback_complete' THEN 1 ELSE 0 END) AS completes,
        SUM(CASE WHEN event_name = 'playback_error' THEN 1 ELSE 0 END) AS errors
      FROM telemetry_events WHERE ${baseWhere}`,
      baseBindings,
    ),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.source_platform'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'playback_start' GROUP BY key ORDER BY count DESC LIMIT 20`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.delivery_mode'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'playback_start' GROUP BY key ORDER BY count DESC LIMIT 20`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.served_quality'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'playback_start' GROUP BY key ORDER BY count DESC LIMIT 20`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.error_category'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'playback_error' GROUP BY key ORDER BY count DESC LIMIT 20`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.channel'), '') AS key, COUNT(*) AS total, SUM(CASE WHEN json_extract(props_json, '$.outcome') = 'stored' THEN 1 ELSE 0 END) AS stored, SUM(CASE WHEN json_extract(props_json, '$.outcome') = 'failed' THEN 1 ELSE 0 END) AS failed FROM telemetry_events WHERE ${baseWhere} AND event_name = 'watch_transfer_result' GROUP BY key ORDER BY total DESC LIMIT 20`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.outcome'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'watch_transfer_result' GROUP BY key ORDER BY count DESC LIMIT 10`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.failure_reason'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'watch_transfer_result' AND json_extract(props_json, '$.outcome') = 'failed' GROUP BY key ORDER BY count DESC LIMIT 20`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.sync_type'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'sync_result' GROUP BY key ORDER BY count DESC LIMIT 20`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.outcome'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'sync_result' GROUP BY key ORDER BY count DESC LIMIT 10`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.error_category'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'sync_result' AND json_extract(props_json, '$.outcome') = 'failed' GROUP BY key ORDER BY count DESC LIMIT 20`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.sync_type'), '') AS sync_type, COALESCE(json_extract(props_json, '$.outcome'), '') AS outcome, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'sync_result' GROUP BY sync_type, outcome ORDER BY count DESC LIMIT 40`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.action'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'plugin_action' GROUP BY key ORDER BY count DESC LIMIT 20`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.outcome'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'plugin_action' GROUP BY key ORDER BY count DESC LIMIT 10`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.plugin_id'), '') AS plugin_id, COALESCE(json_extract(props_json, '$.plugin_version'), '') AS plugin_version, COALESCE(json_extract(props_json, '$.plugin_origin'), '') AS plugin_origin, COUNT(*) AS count, SUM(CASE WHEN json_extract(props_json, '$.outcome') = 'success' THEN 1 ELSE 0 END) AS success_count, SUM(CASE WHEN json_extract(props_json, '$.outcome') = 'failed' THEN 1 ELSE 0 END) AS failed_count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'plugin_action' GROUP BY plugin_id, plugin_version, plugin_origin ORDER BY count DESC LIMIT 20`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.result_status'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'search_executed' GROUP BY key ORDER BY count DESC LIMIT 10`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.latency_bucket'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'search_executed' GROUP BY key ORDER BY count DESC LIMIT 20`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.outcome'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'lyrics_loaded' GROUP BY key ORDER BY count DESC LIMIT 10`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.resolved_source'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'lyrics_loaded' GROUP BY key ORDER BY count DESC LIMIT 20`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.latency_bucket'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'lyrics_loaded' GROUP BY key ORDER BY count DESC LIMIT 20`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.action'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'update_prompt' GROUP BY key ORDER BY count DESC LIMIT 10`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.update_channel'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'update_prompt' GROUP BY key ORDER BY count DESC LIMIT 10`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.outcome'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'update_prompt' GROUP BY key ORDER BY count DESC LIMIT 10`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.action'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'feedback_funnel' GROUP BY key ORDER BY count DESC LIMIT 10`, baseBindings),
    queryAllRows(db, `SELECT COALESCE(json_extract(props_json, '$.category'), '') AS key, COUNT(*) AS count FROM telemetry_events WHERE ${baseWhere} AND event_name = 'feedback_funnel' GROUP BY key ORDER BY count DESC LIMIT 10`, baseBindings),
  ]);

  const starts = Number(playbackCounts?.starts || 0);
  const completes = Number(playbackCounts?.completes || 0);
  const errors = Number(playbackCounts?.errors || 0);

  const wtNormalizedChannels = wtByChannel.map((r) => ({
    key: String(r.key || ""),
    total: Number(r.total || 0),
    stored: Number(r.stored || 0),
    failed: Number(r.failed || 0),
  }));
  const wtTotal = wtNormalizedChannels.reduce((acc, r) => acc + r.total, 0);
  const wtStored = wtNormalizedChannels.reduce((acc, r) => acc + r.stored, 0);
  const wtFailed = wtNormalizedChannels.reduce((acc, r) => acc + r.failed, 0);
  const sumCount = (rows) => rows.reduce((acc, r) => acc + Number(r.count || 0), 0);

  return {
    ok: true,
    filters: formatFilters(filters),
    playback: {
      starts,
      completes,
      errors,
      error_rate: roundRate(errors, starts),
      completion_rate: roundRate(completes, starts),
      by_source_platform: normalizeBucketRows(pbByPlatform),
      by_delivery_mode: normalizeBucketRows(pbByMode),
      by_served_quality: normalizeBucketRows(pbByQuality),
      top_error_categories: normalizeBucketRows(pbErrors),
    },
    watch_transfer: {
      total: wtTotal,
      stored: wtStored,
      failed: wtFailed,
      success_rate: roundRate(wtStored, wtTotal),
      by_channel: wtNormalizedChannels,
      by_outcome: normalizeBucketRows(wtByOutcome),
      by_failure_reason: normalizeBucketRows(wtByFailure),
    },
    sync: {
      total: sumCount(syncByType),
      by_sync_type: normalizeBucketRows(syncByType),
      by_outcome: normalizeBucketRows(syncByOutcome),
      by_error_category: normalizeBucketRows(syncByError),
      by_type_outcome: syncByTypeOutcome.map((r) => ({
        sync_type: String(r.sync_type || ""),
        outcome: String(r.outcome || ""),
        count: Number(r.count || 0),
      })),
    },
    plugins: {
      total: sumCount(pluginByAction),
      by_action: normalizeBucketRows(pluginByAction),
      by_outcome: normalizeBucketRows(pluginByOutcome),
      top_plugins: topPlugins.map((r) => ({
        plugin_id: String(r.plugin_id || ""),
        plugin_version: String(r.plugin_version || ""),
        plugin_origin: String(r.plugin_origin || ""),
        count: Number(r.count || 0),
        success_count: Number(r.success_count || 0),
        failed_count: Number(r.failed_count || 0),
      })),
    },
    search: {
      total: sumCount(searchByStatus),
      by_result_status: normalizeBucketRows(searchByStatus),
      by_latency_bucket: normalizeBucketRows(searchByLatency),
    },
    lyrics: {
      total: sumCount(lyricsByOutcome),
      by_outcome: normalizeBucketRows(lyricsByOutcome),
      by_resolved_source: normalizeBucketRows(lyricsBySource),
      by_latency_bucket: normalizeBucketRows(lyricsByLatency),
    },
    update_prompt: {
      total: sumCount(updateByAction),
      by_action: normalizeBucketRows(updateByAction),
      by_channel: normalizeBucketRows(updateByChannel),
      by_outcome: normalizeBucketRows(updateByOutcome),
    },
    feedback_funnel: {
      total: sumCount(feedbackByAction),
      by_action: normalizeBucketRows(feedbackByAction),
      by_category: normalizeBucketRows(feedbackByCategory),
    },
  };
}

export async function computeReleases(db, filters) {
  const instConds = ["1 = 1"];
  const instBindings = [];
  buildWhereClause(instConds, instBindings, {
    platformCol: "platform",
    channelCol: "last_distribution_channel",
    versionCol: "last_app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });
  const instWhere = instConds.join(" AND ");

  const daConds = ["day >= ? AND day <= ?"];
  const daBindings = [filters.startDay, filters.endDay];
  buildWhereClause(daConds, daBindings, {
    platformCol: "platform",
    channelCol: "distribution_channel",
    versionCol: "app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });
  const daWhere = daConds.join(" AND ");

  const evConds = ["received_day >= ? AND received_day <= ?"];
  const evBindings = [filters.startDay, filters.endDay];
  buildWhereClause(evConds, evBindings, {
    platformCol: "platform",
    channelCol: "distribution_channel",
    versionCol: "app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });
  const evWhere = evConds.join(" AND ");

  // Cohort retention heatmap: daily for <= 30d, weekly for > 30d
  const cohortMode = filters.days <= 30 ? "day" : "week";
  const cohortInstConds = ["i.first_seen_day <= ?"];
  const cohortInstBindings = [filters.endDay];
  buildWhereClause(cohortInstConds, cohortInstBindings, {
    platformCol: "i.platform",
    channelCol: "i.last_distribution_channel",
    versionCol: "i.last_app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });

  const retJoinConds = ["d.install_id = i.install_id"];
  const retJoinBindings = [];
  if (filters.channel === "prod") {
    retJoinConds.push("d.distribution_channel != ?");
    retJoinBindings.push("debug");
  } else if (filters.channel !== "all") {
    retJoinConds.push("d.distribution_channel = ?");
    retJoinBindings.push(filters.channel);
  }

  const [installByVer, activeByVer, eventsByVer, dailyVerRows, cohortRows] = await Promise.all([
    queryAllRows(
      db,
      `SELECT last_app_version AS version, COUNT(*) AS total_installs, MAX(last_seen_at) AS last_seen_at
      FROM telemetry_installs
      WHERE ${instWhere}
      GROUP BY last_app_version`,
      instBindings,
    ),
    queryAllRows(
      db,
      `SELECT app_version AS version, COUNT(DISTINCT install_id) AS active_users, SUM(events_count) AS events
      FROM telemetry_daily_active
      WHERE ${daWhere}
      GROUP BY app_version`,
      daBindings,
    ),
    queryAllRows(
      db,
      `SELECT
        app_version AS version,
        COUNT(*) AS event_rows,
        SUM(CASE WHEN event_name = 'playback_start' THEN 1 ELSE 0 END) AS playback_starts,
        SUM(CASE WHEN event_name = 'playback_error' THEN 1 ELSE 0 END) AS playback_errors,
        SUM(CASE WHEN event_name = 'watch_transfer_result' THEN 1 ELSE 0 END) AS watch_transfer_total,
        SUM(CASE WHEN event_name = 'watch_transfer_result' AND json_extract(props_json, '$.outcome') = 'stored' THEN 1 ELSE 0 END) AS watch_transfer_stored,
        SUM(CASE WHEN event_name = 'watch_transfer_result' AND json_extract(props_json, '$.outcome') = 'failed' THEN 1 ELSE 0 END) AS watch_transfer_failed,
        SUM(CASE WHEN event_name = 'sync_result' THEN 1 ELSE 0 END) AS sync_total,
        SUM(CASE WHEN event_name = 'sync_result' AND json_extract(props_json, '$.outcome') = 'failed' THEN 1 ELSE 0 END) AS sync_failed
      FROM telemetry_events
      WHERE ${evWhere}
      GROUP BY app_version`,
      evBindings,
    ),
    queryAllRows(
      db,
      `SELECT day, app_version AS version, COUNT(DISTINCT install_id) AS active_users
      FROM telemetry_daily_active
      WHERE ${daWhere}
      GROUP BY day, app_version
      ORDER BY day ASC`,
      daBindings,
    ),
    queryAllRows(
      db,
      `SELECT
        i.first_seen_day AS first_seen_day,
        COUNT(DISTINCT i.install_id) AS eligible,
        COUNT(DISTINCT CASE WHEN d.day = date(i.first_seen_day, '+1 day') THEN i.install_id END) AS r1,
        COUNT(DISTINCT CASE WHEN d.day = date(i.first_seen_day, '+3 day') THEN i.install_id END) AS r3,
        COUNT(DISTINCT CASE WHEN d.day = date(i.first_seen_day, '+7 day') THEN i.install_id END) AS r7,
        COUNT(DISTINCT CASE WHEN d.day = date(i.first_seen_day, '+14 day') THEN i.install_id END) AS r14,
        COUNT(DISTINCT CASE WHEN d.day = date(i.first_seen_day, '+30 day') THEN i.install_id END) AS r30
      FROM telemetry_installs i
      LEFT JOIN telemetry_daily_active d
        ON ${retJoinConds.join(" AND ")}
        AND d.day IN (
          date(i.first_seen_day, '+1 day'),
          date(i.first_seen_day, '+3 day'),
          date(i.first_seen_day, '+7 day'),
          date(i.first_seen_day, '+14 day'),
          date(i.first_seen_day, '+30 day')
        )
      WHERE ${cohortInstConds.join(" AND ")}
      GROUP BY i.first_seen_day
      ORDER BY i.first_seen_day DESC`,
      [...retJoinBindings, ...cohortInstBindings],
    ),
  ]);

  const versionMap = new Map();
  const ensureVer = (ver) => {
    const key = String(ver || "");
    if (!versionMap.has(key)) {
      versionMap.set(key, {
        version: key,
        total_installs: 0,
        active_users: 0,
        events: 0,
        playback_starts: 0,
        playback_errors: 0,
        playback_error_rate: 0,
        watch_transfer_total: 0,
        watch_transfer_stored: 0,
        watch_transfer_failed: 0,
        watch_transfer_success_rate: 0,
        sync_total: 0,
        sync_failed: 0,
        last_seen_at: "",
      });
    }
    return versionMap.get(key);
  };

  for (const r of installByVer) {
    const entry = ensureVer(r.version);
    entry.total_installs = Number(r.total_installs || 0);
    entry.last_seen_at = r.last_seen_at || "";
  }
  for (const r of activeByVer) {
    const entry = ensureVer(r.version);
    entry.active_users = Number(r.active_users || 0);
    entry.events = Number(r.events || 0);
  }
  for (const r of eventsByVer) {
    const entry = ensureVer(r.version);
    entry.playback_starts = Number(r.playback_starts || 0);
    entry.playback_errors = Number(r.playback_errors || 0);
    entry.playback_error_rate = roundRate(entry.playback_errors, entry.playback_starts);
    entry.watch_transfer_total = Number(r.watch_transfer_total || 0);
    entry.watch_transfer_stored = Number(r.watch_transfer_stored || 0);
    entry.watch_transfer_failed = Number(r.watch_transfer_failed || 0);
    entry.watch_transfer_success_rate = roundRate(entry.watch_transfer_stored, entry.watch_transfer_total);
    entry.sync_total = Number(r.sync_total || 0);
    entry.sync_failed = Number(r.sync_failed || 0);
    if (!entry.events) entry.events = Number(r.event_rows || 0);
  }

  const versions = Array.from(versionMap.values())
    .sort((a, b) => (b.active_users - a.active_users) || (b.total_installs - a.total_installs) || b.version.localeCompare(a.version))
    .slice(0, 25);

  // Daily adoption stacked trend (Top 5 versions + other)
  const verTotals = new Map();
  const byDayVer = new Map();
  for (const r of dailyVerRows) {
    const v = String(r.version || "unknown");
    const cnt = Number(r.active_users || 0);
    verTotals.set(v, (verTotals.get(v) || 0) + cnt);
    if (!byDayVer.has(r.day)) byDayVer.set(r.day, new Map());
    byDayVer.get(r.day).set(v, cnt);
  }
  const topVersions = Array.from(verTotals.entries())
    .sort((a, b) => b[1] - a[1] || b[0].localeCompare(a[0]))
    .slice(0, 5)
    .map(([v]) => v);
  const topVerSet = new Set(topVersions);
  let hasOther = false;
  const adoptionDays = [];
  for (let i = 0; i < filters.days; i += 1) {
    const day = shiftUtcDay(filters.startDay, i);
    const dayMap = byDayVer.get(day);
    const counts = {};
    for (const tv of topVersions) counts[tv] = 0;
    let other = 0;
    let total = 0;
    if (dayMap) {
      for (const [v, cnt] of dayMap.entries()) {
        total += cnt;
        if (topVerSet.has(v)) counts[v] = cnt;
        else { other += cnt; hasOther = true; }
      }
    }
    if (other > 0 || hasOther) counts.other = other;
    adoptionDays.push({ day, counts, total });
  }

  // Build retention cohorts
  const cohortMap = new Map();
  for (const row of cohortRows) {
    const fDay = row.first_seen_day;
    const key = cohortMode === "day" ? fDay : getUtcWeekStart(fDay);
    if (!cohortMap.has(key)) {
      cohortMap.set(key, {
        key,
        label: cohortMode === "day" ? fDay : `${key} 周`,
        cohort_date: key,
        eligible: 0,
        offsets: Object.fromEntries(COHORT_OFFSETS.map((o) => [o, { eligible: 0, retained: 0 }])),
      });
    }
    const bucket = cohortMap.get(key);
    const dayEligible = Number(row.eligible || 0);
    bucket.eligible += dayEligible;
    for (const offset of COHORT_OFFSETS) {
      if (fDay <= shiftUtcDay(filters.endDay, -offset)) {
        bucket.offsets[offset].eligible += dayEligible;
        bucket.offsets[offset].retained += Number(row[`r${offset}`] || 0);
      }
    }
  }

  const maxCohorts = cohortMode === "day" ? 10 : 8;
  const cohorts = Array.from(cohortMap.values())
    .sort((a, b) => b.cohort_date.localeCompare(a.cohort_date))
    .slice(0, maxCohorts)
    .map((c) => {
      const cells = {};
      for (const offset of COHORT_OFFSETS) {
        const entry = c.offsets[offset];
        cells[`d${offset}`] = entry.eligible > 0
          ? { eligible: entry.eligible, retained: entry.retained, rate: roundRate(entry.retained, entry.eligible) }
          : null;
      }
      return {
        key: c.key,
        label: c.label,
        cohort_date: c.cohort_date,
        eligible: c.eligible,
        ...cells,
      };
    });

  return {
    ok: true,
    filters: formatFilters(filters),
    versions,
    daily_adoption: {
      versions: topVersions,
      has_other: hasOther,
      days: adoptionDays,
    },
    cohort_mode: cohortMode,
    cohorts,
  };
}

export async function computeGeo(db, filters, { mode = "installs", province = "" } = {}) {
  const safeMode = mode === "active" ? "active" : "installs";
  const rawProv = String(province || "").trim().toUpperCase();
  const safeProvince = rawProv === "CN_UNKNOWN" || CHINA_PROVINCE_BY_CODE[rawProv] ? rawProv : "";

  let rawRows = [];
  if (safeMode === "installs") {
    const conds = ["1 = 1"];
    const bindings = [];
    buildWhereClause(conds, bindings, {
      platformCol: "platform",
      channelCol: "last_distribution_channel",
      versionCol: "last_app_version",
      platform: filters.platform,
      channel: filters.channel,
      version: filters.version,
    });
    rawRows = await queryAllRows(
      db,
      `SELECT
        last_country AS country,
        last_region AS region,
        last_city AS city,
        last_as_org AS as_org,
        COUNT(*) AS count
      FROM telemetry_installs
      WHERE ${conds.join(" AND ")}
      GROUP BY last_country, last_region, last_city, last_as_org`,
      bindings,
    );
  } else {
    const conds = ["received_day >= ? AND received_day <= ?"];
    const bindings = [filters.startDay, filters.endDay];
    buildWhereClause(conds, bindings, {
      platformCol: "platform",
      channelCol: "distribution_channel",
      versionCol: "app_version",
      platform: filters.platform,
      channel: filters.channel,
      version: filters.version,
    });
    rawRows = await queryAllRows(
      db,
      `WITH latest_geo AS (
        SELECT
          install_id,
          country,
          region,
          city,
          as_org,
          ROW_NUMBER() OVER (PARTITION BY install_id ORDER BY received_at DESC, event_id ASC) AS rn
        FROM telemetry_events
        WHERE ${conds.join(" AND ")}
      )
      SELECT country, region, city, as_org, COUNT(*) AS count
      FROM latest_geo
      WHERE rn = 1
      GROUP BY country, region, city, as_org`,
      bindings,
    );
  }

  const provCounts = new Map(CHINA_PROVINCE_META.map((m) => [m.code, 0]));
  const overseasMap = new Map();
  const cityMap = new Map();
  const asOrgMap = new Map();

  let total = 0;
  let chinaTotal = 0;
  let chinaUnknown = 0;
  let overseasTotal = 0;
  let unknownTotal = 0;

  for (const row of rawRows) {
    const cnt = Number(row.count || 0);
    if (cnt <= 0) continue;
    total += cnt;

    const country = String(row.country || "").trim().toUpperCase();
    const city = String(row.city || "").trim();
    const asOrg = String(row.as_org || "").trim();
    const provCode = normalizeChinaProvince(country, row.region);

    if (provCode) {
      chinaTotal += cnt;
      if (provCode === "CN_UNKNOWN") {
        chinaUnknown += cnt;
      } else {
        provCounts.set(provCode, (provCounts.get(provCode) || 0) + cnt);
      }
    } else if (!country) {
      unknownTotal += cnt;
    } else {
      overseasTotal += cnt;
      overseasMap.set(country, (overseasMap.get(country) || 0) + cnt);
    }

    const matchesProvince = !safeProvince
      ? isGreaterChinaCountry(country)
      : provCode === safeProvince;

    if (matchesProvince) {
      if (city) {
        const cityKey = `${provCode || country}::${city}`;
        const existing = cityMap.get(cityKey) || {
          city,
          province_code: provCode || "",
          province_name: provCode ? chinaProvinceName(provCode) : countryDisplayName(country),
          country,
          count: 0,
        };
        existing.count += cnt;
        cityMap.set(cityKey, existing);
      }
      if (asOrg) {
        asOrgMap.set(asOrg, (asOrgMap.get(asOrg) || 0) + cnt);
      }
    }
  }

  // Fallback: if viewing global without any Greater China rows, show global ISP/as_org so panel isn't bare
  if (!safeProvince && asOrgMap.size === 0 && rawRows.length > 0) {
    for (const row of rawRows) {
      const asOrg = String(row.as_org || "").trim();
      if (!asOrg) continue;
      asOrgMap.set(asOrg, (asOrgMap.get(asOrg) || 0) + Number(row.count || 0));
    }
  }

  const provinces = CHINA_PROVINCE_META.map((m) => {
    const count = provCounts.get(m.code) || 0;
    return {
      code: m.code,
      adcode: m.adcode,
      name: m.name,
      short_name: m.shortName,
      small: m.small,
      count,
      share_china: roundRate(count, chinaTotal),
      share_total: roundRate(count, total),
    };
  }).sort((a, b) => b.count - a.count || a.adcode.localeCompare(b.adcode));

  const maxProvinceCount = provinces.reduce((max, p) => Math.max(max, p.count), 0);
  const selectedDenom = safeProvince
    ? (safeProvince === "CN_UNKNOWN" ? chinaUnknown : (provCounts.get(safeProvince) || 0))
    : (chinaTotal || total);

  const cities = Array.from(cityMap.values())
    .sort((a, b) => b.count - a.count || a.city.localeCompare(b.city))
    .slice(0, 20)
    .map((c) => ({ ...c, share: roundRate(c.count, selectedDenom) }));

  const asOrgs = Array.from(asOrgMap.entries())
    .map(([key, count]) => ({ key, count, share: roundRate(count, selectedDenom || total) }))
    .sort((a, b) => b.count - a.count || a.key.localeCompare(b.key))
    .slice(0, 15);

  const overseasCountries = Array.from(overseasMap.entries())
    .map(([code, count]) => ({
      code,
      name: countryDisplayName(code),
      count,
      share: roundRate(count, total),
    }))
    .sort((a, b) => b.count - a.count || a.code.localeCompare(b.code))
    .slice(0, 20);

  return {
    ok: true,
    mode: safeMode,
    province: safeProvince || null,
    province_name: safeProvince ? chinaProvinceFullName(safeProvince) : null,
    filters: formatFilters(filters),
    totals: {
      total,
      china_total: chinaTotal,
      china_unknown: chinaUnknown,
      overseas_total: overseasTotal,
      unknown_total: unknownTotal,
      max_province_count: maxProvinceCount,
      selected_total: selectedDenom,
    },
    provinces,
    china_unknown: chinaUnknown,
    overseas_countries: overseasCountries,
    cities,
    as_orgs: asOrgs,
  };
}

export async function computeEvents(db, filters, { eventName, ip, installId, limit, offset }) {
  const conds = ["received_day >= ? AND received_day <= ?"];
  const bindings = [filters.startDay, filters.endDay];
  buildWhereClause(conds, bindings, {
    platformCol: "platform",
    channelCol: "distribution_channel",
    versionCol: "app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });

  if (eventName) {
    conds.push("event_name = ?");
    bindings.push(eventName);
  }
  if (ip) {
    conds.push("ip = ?");
    bindings.push(ip);
  }
  if (installId) {
    conds.push("install_id = ?");
    bindings.push(installId);
  }
  const where = conds.join(" AND ");

  const [countRow, rows] = await Promise.all([
    queryFirstRow(db, `SELECT COUNT(*) AS cnt FROM telemetry_events WHERE ${where}`, bindings),
    queryAllRows(
      db,
      `SELECT
        event_id, install_id, session_id, event_name, occurred_at, received_at, received_day,
        platform, app_version, app_build, distribution_channel, os_version, device_model,
        locale, timezone, ip, country, region, city, asn, as_org, props_json
      FROM telemetry_events
      WHERE ${where}
      ORDER BY received_at DESC, event_id ASC
      LIMIT ? OFFSET ?`,
      [...bindings, limit, offset],
    ),
  ]);

  return {
    ok: true,
    filters: {
      days: filters.days,
      platform: filters.platform,
      channel: filters.channel,
      version: filters.version,
      event_name: eventName || null,
      ip: ip || null,
      install_id: installId || null,
    },
    total: Number(countRow?.cnt || 0),
    limit,
    offset,
    events: rows.map(serializeEventRow),
  };
}

export async function computeIps(db, filters, { limit, offset }) {
  const conds = ["received_day >= ? AND received_day <= ?"];
  const bindings = [filters.startDay, filters.endDay];
  buildWhereClause(conds, bindings, {
    platformCol: "platform",
    channelCol: "distribution_channel",
    versionCol: "app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });
  const where = conds.join(" AND ");

  const [countRow, rows] = await Promise.all([
    queryFirstRow(db, `SELECT COUNT(DISTINCT ip) AS cnt FROM telemetry_events WHERE ${where}`, bindings),
    queryAllRows(
      db,
      `WITH filtered AS (
        SELECT ip, install_id, event_name, props_json, received_at, event_id, country, region, city, asn, as_org
        FROM telemetry_events
        WHERE ${where}
      ),
      agg AS (
        SELECT
          ip,
          COUNT(DISTINCT install_id) AS unique_installs,
          COUNT(*) AS event_count,
          SUM(CASE WHEN ${ERROR_EVENT_EXPR} THEN 1 ELSE 0 END) AS error_count,
          MAX(received_at) AS last_seen_at
        FROM filtered
        GROUP BY ip
      ),
      latest AS (
        SELECT ip, country, region, city, asn, as_org
        FROM (
          SELECT
            ip, country, region, city, asn, as_org,
            ROW_NUMBER() OVER (PARTITION BY ip ORDER BY received_at DESC, event_id ASC) AS rn
          FROM filtered
        )
        WHERE rn = 1
      )
      SELECT
        agg.ip,
        latest.country,
        latest.region,
        latest.city,
        latest.asn,
        latest.as_org,
        agg.unique_installs,
        agg.event_count,
        agg.error_count,
        agg.last_seen_at
      FROM agg
      JOIN latest ON latest.ip = agg.ip
      ORDER BY agg.event_count DESC, agg.last_seen_at DESC
      LIMIT ? OFFSET ?`,
      [...bindings, limit, offset],
    ),
  ]);

  return {
    ok: true,
    filters: formatFilters(filters),
    total: Number(countRow?.cnt || 0),
    limit,
    offset,
    ips: rows.map((row) => ({
      ip: row.ip,
      country: row.country || "",
      region: row.region || "",
      city: row.city || "",
      asn: row.asn === null || row.asn === undefined ? null : Number(row.asn),
      as_org: row.as_org || "",
      unique_installs: Number(row.unique_installs || 0),
      event_count: Number(row.event_count || 0),
      error_count: Number(row.error_count || 0),
      last_seen_at: row.last_seen_at,
    })),
  };
}

export async function computeInstallsList(db, filters, { q = "", sort = "last_seen_at", limit = 50, offset = 0 } = {}) {
  const safeSort = VALID_INSTALL_SORTS.has(sort) ? sort : "last_seen_at";
  const orderSql = safeSort === "event_count"
    ? "event_count DESC, last_seen_at DESC"
    : (safeSort === "first_seen_at" ? "first_seen_at DESC, install_id ASC" : "last_seen_at DESC, install_id ASC");

  const conds = ["1 = 1"];
  const bindings = [];
  buildWhereClause(conds, bindings, {
    platformCol: "platform",
    channelCol: "last_distribution_channel",
    versionCol: "last_app_version",
    platform: filters.platform,
    channel: filters.channel,
    version: filters.version,
  });

  const cleanQ = stripControlChars(String(q || "").trim()).slice(0, 80);
  if (cleanQ) {
    const likeVal = `%${escapeLikePattern(cleanQ)}%`;
    conds.push(`(
      install_id LIKE ? ESCAPE '\\'
      OR last_device_model LIKE ? ESCAPE '\\'
      OR last_region LIKE ? ESCAPE '\\'
      OR last_city LIKE ? ESCAPE '\\'
      OR last_ip LIKE ? ESCAPE '\\'
    )`);
    bindings.push(likeVal, likeVal, likeVal, likeVal, likeVal);
  }

  const where = conds.join(" AND ");
  const [countRow, rows] = await Promise.all([
    queryFirstRow(db, `SELECT COUNT(*) AS cnt FROM telemetry_installs WHERE ${where}`, bindings),
    queryAllRows(
      db,
      `SELECT * FROM telemetry_installs WHERE ${where} ORDER BY ${orderSql} LIMIT ? OFFSET ?`,
      [...bindings, limit, offset],
    ),
  ]);

  return {
    ok: true,
    filters: {
      platform: filters.platform,
      channel: filters.channel,
      version: filters.version,
      q: cleanQ || null,
      sort: safeSort,
    },
    total: Number(countRow?.cnt || 0),
    limit,
    offset,
    installs: rows.map(serializeInstallRow),
  };
}

export async function computeInstallDetail(db, { installId, limit = 100 }) {
  const row = await queryFirstRow(
    db,
    `SELECT * FROM telemetry_installs WHERE install_id = ?`,
    [installId],
  );
  if (!row) return null;

  const [dailyRows, eventRows] = await Promise.all([
    queryAllRows(
      db,
      `SELECT day, platform, app_version, distribution_channel, country, ip, sessions_count, events_count, first_seen_at, last_seen_at
      FROM telemetry_daily_active
      WHERE install_id = ?
      ORDER BY day DESC
      LIMIT 30`,
      [installId],
    ),
    queryAllRows(
      db,
      `SELECT
        event_id, install_id, session_id, event_name, occurred_at, received_at, received_day,
        platform, app_version, app_build, distribution_channel, os_version, device_model,
        locale, timezone, ip, country, region, city, asn, as_org, props_json
      FROM telemetry_events
      WHERE install_id = ?
      ORDER BY received_at DESC, event_id ASC
      LIMIT ?`,
      [installId, limit],
    ),
  ]);

  return {
    ok: true,
    install: serializeInstallRow(row),
    daily_activity: dailyRows.map((r) => ({
      day: r.day,
      platform: r.platform,
      app_version: r.app_version,
      distribution_channel: r.distribution_channel,
      country: r.country || "",
      ip: r.ip || "",
      sessions_count: Number(r.sessions_count || 0),
      events_count: Number(r.events_count || 0),
      first_seen_at: r.first_seen_at,
      last_seen_at: r.last_seen_at,
    })),
    events: eventRows.map(serializeEventRow),
  };
}
