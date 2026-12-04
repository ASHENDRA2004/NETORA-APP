-- NETORA SQLite schema (version 1). Reference copy; the authoritative definition is
-- UsageStore.schemaSQL, applied automatically on first launch (PRAGMA user_version = 1).
-- Database location: ~/Library/Application Support/NETORA/netora.sqlite (WAL mode).

CREATE TABLE IF NOT EXISTS usage (
    bucket      INTEGER NOT NULL,          -- unix seconds, 15-minute aligned
    network_id  TEXT    NOT NULL,
    rx          INTEGER NOT NULL DEFAULT 0, -- bytes downloaded (physical interfaces only)
    tx          INTEGER NOT NULL DEFAULT 0, -- bytes uploaded
    approx      INTEGER NOT NULL DEFAULT 0, -- bytes whose time/network is approximate
    PRIMARY KEY (bucket, network_id)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS app_usage (
    bucket  INTEGER NOT NULL,
    app_id  TEXT    NOT NULL,
    rx      INTEGER NOT NULL DEFAULT 0,
    tx      INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (bucket, app_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS app_usage_by_app ON app_usage(app_id, bucket);
CREATE TABLE IF NOT EXISTS apps (
    app_id      TEXT PRIMARY KEY,
    name        TEXT NOT NULL,
    bundle_path TEXT,
    is_system   INTEGER NOT NULL DEFAULT 0,
    last_seen   REAL
);
CREATE TABLE IF NOT EXISTS coverage (
    bucket  INTEGER PRIMARY KEY,
    seconds INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS networks (
    id          TEXT PRIMARY KEY,
    name        TEXT NOT NULL,
    custom_name TEXT,
    kind        TEXT NOT NULL,
    first_seen  REAL NOT NULL,
    last_seen   REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS plans (
    id   TEXT PRIMARY KEY,
    sort INTEGER NOT NULL DEFAULT 0,
    json TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS reports (
    id           TEXT PRIMARY KEY,
    kind         TEXT NOT NULL,
    period_start REAL NOT NULL,
    period_end   REAL NOT NULL,
    generated_at REAL NOT NULL,
    json         TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS alert_log (
    key     TEXT PRIMARY KEY,
    sent_at REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS checkpoints (
    name      TEXT PRIMARY KEY,
    idx       INTEGER NOT NULL,
    rx        INTEGER NOT NULL,
    tx        INTEGER NOT NULL,
    boot_time INTEGER NOT NULL,
    saved_at  REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS meta (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

