-- Cloudflare D1 (SQLite) schema for novel-sound personal cloud sync.
-- Apply remotely: npx wrangler d1 execute novel_sound_sync --remote --file=./schema.sql

CREATE TABLE IF NOT EXISTS sync_state (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  current_revision INTEGER NOT NULL DEFAULT 0
);

INSERT OR IGNORE INTO sync_state (id, current_revision) VALUES (1, 0);

CREATE TABLE IF NOT EXISTS sync_records (
  namespace TEXT NOT NULL,
  entity_key TEXT NOT NULL,
  payload TEXT,
  deleted INTEGER NOT NULL DEFAULT 0,
  revision INTEGER NOT NULL,
  client_time INTEGER NOT NULL,
  server_time INTEGER NOT NULL,
  device_id TEXT NOT NULL,
  device_name TEXT NOT NULL,
  PRIMARY KEY (namespace, entity_key)
);

CREATE INDEX IF NOT EXISTS idx_sync_records_revision
  ON sync_records (revision ASC);

CREATE INDEX IF NOT EXISTS idx_sync_records_namespace
  ON sync_records (namespace, deleted);

CREATE TABLE IF NOT EXISTS sync_devices (
  device_id TEXT PRIMARY KEY,
  device_name TEXT NOT NULL,
  platform TEXT NOT NULL,
  last_sync_at INTEGER NOT NULL,
  last_revision INTEGER NOT NULL DEFAULT 0
);
