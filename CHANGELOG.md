# Changelog

All notable changes to NETORA. Versions follow [Semantic Versioning](https://semver.org).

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
