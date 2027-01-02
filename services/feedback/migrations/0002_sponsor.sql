CREATE TABLE IF NOT EXISTS sponsor_config (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  version INTEGER NOT NULL DEFAULT 1,
  config_json TEXT NOT NULL,
  updated_at INTEGER NOT NULL,
  updated_by TEXT NOT NULL DEFAULT 'system'
);

CREATE TABLE IF NOT EXISTS sponsor_subscribers (
  id TEXT PRIMARY KEY,
  session_token_hash TEXT NOT NULL UNIQUE,
  plan_type TEXT NOT NULL CHECK (plan_type IN ('subscription', 'trial', 'legacy_grace')),
  expires_at INTEGER NOT NULL,
  max_devices_override INTEGER,
  revoked INTEGER NOT NULL DEFAULT 0,
  revoked_at INTEGER,
  note TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  last_redeemed_at INTEGER
);

CREATE TABLE IF NOT EXISTS sponsor_devices (
  subscriber_id TEXT NOT NULL,
  device_id TEXT NOT NULL,
  device_name TEXT NOT NULL DEFAULT '',
  os_version TEXT NOT NULL DEFAULT '',
  app_version TEXT NOT NULL DEFAULT '',
  bound_at INTEGER NOT NULL,
  last_seen_at INTEGER NOT NULL,
  PRIMARY KEY (subscriber_id, device_id),
  FOREIGN KEY (subscriber_id) REFERENCES sponsor_subscribers(id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS sponsor_codes (
  id TEXT PRIMARY KEY,
  code_hash TEXT NOT NULL UNIQUE,
  code_last4 TEXT NOT NULL,
  duration_days INTEGER NOT NULL,
  batch_label TEXT NOT NULL DEFAULT '',
  note TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'unused' CHECK (status IN ('unused', 'redeemed', 'revoked')),
  created_at INTEGER NOT NULL,
  redeemed_at INTEGER,
  redeemed_by_subscriber_id TEXT,
  redeemed_by_device_id TEXT,
  revoked_at INTEGER
);

CREATE TABLE IF NOT EXISTS sponsor_trial_claims (
  device_id TEXT PRIMARY KEY,
  claim_type TEXT NOT NULL CHECK (claim_type IN ('trial', 'legacy_grace')),
  subscriber_id TEXT NOT NULL,
  duration_days INTEGER NOT NULL,
  installed_plugin_count INTEGER,
  claimed_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS sponsor_audit_logs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  actor TEXT NOT NULL,
  action TEXT NOT NULL,
  target_type TEXT NOT NULL,
  target_id TEXT NOT NULL,
  detail_json TEXT NOT NULL DEFAULT '{}',
  created_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_sponsor_codes_status_created
  ON sponsor_codes(status, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_sponsor_codes_batch
  ON sponsor_codes(batch_label, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_sponsor_codes_last4
  ON sponsor_codes(code_last4);

CREATE INDEX IF NOT EXISTS idx_sponsor_subscribers_expires
  ON sponsor_subscribers(expires_at DESC);

CREATE INDEX IF NOT EXISTS idx_sponsor_subscribers_updated
  ON sponsor_subscribers(updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_sponsor_subscribers_revoked
  ON sponsor_subscribers(revoked, expires_at);

CREATE INDEX IF NOT EXISTS idx_sponsor_devices_device_id
  ON sponsor_devices(device_id);

CREATE INDEX IF NOT EXISTS idx_sponsor_trial_claims_sub
  ON sponsor_trial_claims(subscriber_id);

CREATE INDEX IF NOT EXISTS idx_sponsor_audit_created
  ON sponsor_audit_logs(created_at DESC);
