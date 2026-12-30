CREATE TABLE IF NOT EXISTS telemetry_installs (
  install_id TEXT PRIMARY KEY,
  platform TEXT NOT NULL,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  first_seen_day TEXT NOT NULL,
  last_app_version TEXT NOT NULL DEFAULT '',
  last_app_build TEXT NOT NULL DEFAULT '',
  last_distribution_channel TEXT NOT NULL DEFAULT 'unknown',
  last_os_version TEXT NOT NULL DEFAULT '',
  last_device_model TEXT NOT NULL DEFAULT '',
  last_locale TEXT NOT NULL DEFAULT '',
  last_timezone TEXT NOT NULL DEFAULT '',
  last_ip TEXT NOT NULL DEFAULT 'unknown',
  last_country TEXT NOT NULL DEFAULT '',
  last_region TEXT NOT NULL DEFAULT '',
  last_city TEXT NOT NULL DEFAULT '',
  last_asn INTEGER,
  last_as_org TEXT NOT NULL DEFAULT '',
  watch_paired INTEGER,
  watch_app_installed INTEGER,
  connected_platforms_json TEXT,
  installed_plugin_count INTEGER,
  event_count INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS telemetry_daily_active (
  day TEXT NOT NULL,
  install_id TEXT NOT NULL,
  platform TEXT NOT NULL,
  app_version TEXT NOT NULL DEFAULT '',
  distribution_channel TEXT NOT NULL DEFAULT 'unknown',
  country TEXT NOT NULL DEFAULT '',
  ip TEXT NOT NULL DEFAULT 'unknown',
  sessions_count INTEGER NOT NULL DEFAULT 0,
  events_count INTEGER NOT NULL DEFAULT 0,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  PRIMARY KEY (day, install_id)
);

CREATE TABLE IF NOT EXISTS telemetry_events (
  event_id TEXT PRIMARY KEY,
  install_id TEXT NOT NULL,
  session_id TEXT NOT NULL,
  event_name TEXT NOT NULL,
  occurred_at TEXT NOT NULL,
  received_at TEXT NOT NULL,
  received_day TEXT NOT NULL,
  platform TEXT NOT NULL,
  app_version TEXT NOT NULL DEFAULT '',
  app_build TEXT NOT NULL DEFAULT '',
  distribution_channel TEXT NOT NULL DEFAULT 'unknown',
  os_version TEXT NOT NULL DEFAULT '',
  device_model TEXT NOT NULL DEFAULT '',
  locale TEXT NOT NULL DEFAULT '',
  timezone TEXT NOT NULL DEFAULT '',
  ip TEXT NOT NULL DEFAULT 'unknown',
  country TEXT NOT NULL DEFAULT '',
  region TEXT NOT NULL DEFAULT '',
  city TEXT NOT NULL DEFAULT '',
  asn INTEGER,
  as_org TEXT NOT NULL DEFAULT '',
  props_json TEXT NOT NULL DEFAULT '{}'
);

CREATE INDEX IF NOT EXISTS idx_telemetry_events_day_name
  ON telemetry_events(received_day, event_name);

CREATE INDEX IF NOT EXISTS idx_telemetry_events_name_received
  ON telemetry_events(event_name, received_at DESC);

CREATE INDEX IF NOT EXISTS idx_telemetry_events_install_received
  ON telemetry_events(install_id, received_at DESC);

CREATE INDEX IF NOT EXISTS idx_telemetry_events_channel_day
  ON telemetry_events(distribution_channel, received_day);

CREATE INDEX IF NOT EXISTS idx_telemetry_events_ip_received
  ON telemetry_events(ip, received_at DESC);

CREATE INDEX IF NOT EXISTS idx_telemetry_daily_active_day_plat_chan
  ON telemetry_daily_active(day, platform, distribution_channel);

CREATE INDEX IF NOT EXISTS idx_telemetry_daily_active_install_day
  ON telemetry_daily_active(install_id, day);

CREATE INDEX IF NOT EXISTS idx_telemetry_installs_last_seen
  ON telemetry_installs(last_seen_at DESC);

CREATE INDEX IF NOT EXISTS idx_telemetry_installs_first_day_plat
  ON telemetry_installs(first_seen_day, platform);
