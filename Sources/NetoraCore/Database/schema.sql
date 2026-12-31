-- NETORA SQLite schema (version 2). Reference copy; the authoritative definition is
-- UsageStore.schemaSQL plus UsageStore.migrate(), applied automatically at launch (PRAGMA user_version).
-- Database location: ~/Library/Application Support/NETORA/netora.sqlite (WAL mode, secure_delete on).
--
-- Network IDs (usage.network_id, networks.id, plans' networkIDs):
--   wifi:<SSID>            a named Wi-Fi network
--   wifi-hidden            Wi-Fi whose name macOS did not reveal (version 2 and later)
--   wifi-legacy:unknown    version 1 rows from "wifi:unknown", which mixed hidden Wi-Fi with a network named "unknown"
--   ethernet:<bsd>, hotspot:<name>, unattributed
--   forgotten:<UUID>       a network whose name was removed with "Forget network name"
--
-- Version 1 -> 2 (one transaction): usage and networks rows with "wifi:unknown" move to "wifi-legacy:unknown";
-- a plan that listed "wifi:unknown" now lists "wifi-legacy:unknown", "wifi-hidden" and "wifi:unknown", so it keeps
-- counting exactly the traffic it counted before.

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

