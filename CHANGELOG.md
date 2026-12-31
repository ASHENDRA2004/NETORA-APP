# Changelog

All notable changes to NETORA. Versions follow [Semantic Versioning](https://semver.org).

## [1.0.3] — 2026-12-31

A reliability and privacy release that fixes the issues found in an external QA review.

### Your data is safer
- If the database looks damaged, NETORA now only starts fresh when the damage is confirmed. It moves the old
  database and its journal files aside together first, and if that move fails it deletes nothing. Previously a
  brief read error could delete recently saved records.
- A database read error now shows a clear message instead of looking like "0 MB used".
- "Delete everything" is all-or-nothing, can't be undone by data that was waiting to be saved, and really
  overwrites deleted data on disk.
- Failed saves are retried and are never reported as saved.

### Privacy
- New **Forget network name…** removes a Wi‑Fi name from all history, data plans and saved reports while keeping
  the usage. It also works for networks you removed earlier. "Remove profile" now explains that history keeps the name.
- Hidden Wi‑Fi no longer merges with a network actually called "unknown". Existing data is migrated safely.
- Notification text is no longer written to the system log.

### More accurate numbers
- Turning per-app monitoring off and on no longer counts the time it was off.
- A failed network reading no longer counts as "no traffic", and per-app rates no longer spike after a failure.
- Traffic that crosses midnight is split between the two days instead of going to the second day.
- "Current Session" shows only this session, not part of the previous 15 minutes.
- Past reports no longer include traffic from after the report date.
- "Days left" is correct around daylight-saving changes.
- Alert thresholds no longer drop by one percentage point.

### Data plans and reports
- Editing a plan no longer changes values you didn't touch (for example, an allowance rounding from 123.46 GB to 123 GB).
- Very large or invalid numbers are rejected with a message instead of crashing the editor.
- A plan limited to networks must include at least one network. All fields are checked before saving.
- If saving a plan or a network name fails, the editor stays open and tells you why.
- Daily and custom CSV exports are no longer labelled "Weekly".
- Saved reports that can't be read say so, and a rebuilt report is clearly labelled.
- Monthly app lists add up, with an "Other apps" row.
- Long PDF reports continue onto extra pages instead of being cut off.
- Report, Networks and Applications pages no longer show or export results for a previous selection.

### Under the hood
- The app no longer freezes while sampling or exporting, and quitting can't hang.
- Memory stays bounded during long sessions.
- No compiler concurrency warnings. The test suite grew from 62 to 157 tests.
- Release guide: the DMG is hashed after signing, so the published checksum matches the file.

## [1.0.2] — 2026-12-27

### Changed
- macOS background services now have readable names, such as "Push Notifications (apsd)" or
  "Continuity & Handoff (rapportd)", for about 40 common services. Existing history shows the new names too.
- Apps without their own icon (including command-line tools packaged as an app) get a clean app-style icon instead of a blank or generic "exec" icon:
  a grey gear for macOS services, a dark terminal for command-line tools.

## [1.0.1] — 2026-12-25

### Changed
- New app icon, "Twin Arrows": a teal download arrow and a violet upload arrow, matching the app's chart colours.
- Lower memory use: app icons are cached as small 64 px thumbnails (instead of every resolution up to 1024 px) and
  cleared when the dashboard closes, SQLite's page cache is 512 KB instead of 2 MB, and unused memory is handed back
  to macOS when the dashboard or popover closes.

### Fixed
- `scripts/test.sh` works with newer Command Line Tools, which keep the Swift Testing macro plugin in a sub-folder.

## [1.0.0] — 2026-12-09

First public release.

### Added
- Menu bar status item with five display modes (icon, speeds, today's usage, remaining allowance, speed + total)
  and a connection-type icon.
- Popover with today's totals, live graph, 7-day chart, top apps and remaining allowance.
- Dashboard: Overview, Live Monitor, Applications, Networks, Reports, Data Plans and Settings.
- Interface byte counters read via `sysctl`, with reset/overflow handling, VPN and loopback exclusion,
  sleep/wake gaps and crash-safe checkpoints.
- Per-application usage from `/usr/bin/nettop`, with PID-reuse handling, helper grouping and an explicit
  *Unattributed* row.
- Local SQLite history in 15-minute buckets, per-network totals, retention and delete-all.
- Data plans with billing cycles, daily limits, off-peak windows and forecasts.
- Alerts at 50/75/90/100 % and per-plan thresholds, daily limit, unusual usage and background downloads,
  each sent once per cycle.
- Weekly, monthly, daily and custom reports with PDF, CSV and JSON export.
- Universal (Apple Silicon + Intel) app bundle and DMG built by `scripts/build_app.sh --dmg`.
- 61 automated tests (`scripts/test.sh`).

### Performance
- Dashboard and popover views are released when closed, so the menu bar alone uses about 1 % CPU
  (measured on Apple Silicon; see README).

### Known limitations
- Signed ad-hoc, not notarized: the first launch of a downloaded copy needs **Open Anyway** in
  System Settings › Privacy & Security on macOS 15+, or right-click → Open on macOS 13–14 (see README › Install).
- The Intel slice compiles and links but has not been run on an Intel Mac.

[1.0.0]: https://github.com/ASHENDRA2004/NETORA-APP/releases/tag/v1.0.0
