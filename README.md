# NETORA

A native, local-first macOS menu bar app that measures your Mac's internet data usage — live speed,
per-application traffic, per-network history, data plans, alerts, and weekly/monthly reports.
Built for people on limited monthly data packages.

Swift · SwiftUI · AppKit · Swift Charts · SQLite · macOS 13+ · Apple Silicon & Intel · no Electron, no web views.

**[Download the latest DMG](https://github.com/ASHENDRA2004/NETORA-APP/releases/latest)** · [Changelog](CHANGELOG.md) · [Releasing](docs/RELEASING.md) · [MIT License](LICENSE)

---

## Install

1. Download **NETORA-<version>.dmg** from the [latest release](https://github.com/ASHENDRA2004/NETORA-APP/releases/latest)
   (or build it yourself, see *Build from source*), open it and drag **NETORA** to **Applications**.
2. First launch: the app is signed **ad-hoc** (no Apple Developer ID), so macOS blocks a downloaded copy the first
   time with a message that it can't verify NETORA. Click **Done**, then:
   * **macOS 15 Sequoia and later:** open **System Settings › Privacy & Security**, scroll to *Security*, click
     **Open Anyway** next to NETORA, confirm with your password, then click **Open**.
   * **macOS 13–14:** right-click NETORA.app in Applications → **Open** → **Open**.
   * **Any version, from Terminal:**
     ```bash
     xattr -dr com.apple.quarantine /Applications/NETORA.app
     ```
   This is needed only once. A copy you built yourself on this Mac is not quarantined and opens normally.
3. NETORA appears in the menu bar (no Dock icon). The dashboard opens once on first launch.
4. Optional permissions (asked only when needed — see *Permissions*):
   **Notifications** for alerts and reports, **Location Services** only to read the Wi‑Fi name.
5. Settings › Startup › **Launch NETORA at login** (uses Apple's `SMAppService`).

The installed app is a self-contained binary: it does not need Python, Node.js, Xcode or a terminal to keep running.

## Build from source

```bash
scripts/build_app.sh --dmg     # universal NETORA.app + NETORA.dmg in build/
scripts/test.sh                # automated tests (Swift Testing)
```

* Works with full **Xcode 15+** or with **Command Line Tools only**. With CLT and the macOS 27 SDK, SwiftUI's
  `@State` is a compiler macro whose plugin ships only in Xcode, so `scripts/sdk_env.sh` automatically builds against
  an installed older SDK (macOS 26) instead. With Xcode selected nothing changes.
* Xcode: open `Package.swift` (fastest), or generate a native project with
  `brew install xcodegen && xcodegen generate` using `project.yml`.
  Note: running the SwiftPM executable directly from Xcode has no `Info.plist`, so notifications are disabled in that
  mode — use the `.app` from `build_app.sh` (or the XcodeGen project) for full behaviour.
* Developer ID signing + notarization (to distribute without Gatekeeper warnings):
  ```bash
  SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" scripts/build_app.sh --dmg
  xcrun notarytool submit build/NETORA.dmg --keychain-profile <profile> --wait
  xcrun stapler staple build/NETORA.dmg
  ```

## Features

| Area | What NETORA does |
|---|---|
| Menu bar | Icon only · ↓/↑ speed · today's usage · remaining allowance · speed + total (`↓ 2.4 MB/s \| ↑ 120 KB/s \| 4.82 GB`). Connection icon (Wi‑Fi / Ethernet / Hotspot / offline). Right-click for Dashboard / Settings / Quit. |
| Popover | Today total, downloaded, uploaded, live graph, Wi‑Fi name, VPN badge, 7-day chart, top 5 apps, remaining allowance, Open Dashboard / Settings / Quit. |
| Dashboard | Collapsible sidebar: Overview, Live Monitor, Applications, Networks, Reports, Data Plans, Settings. Resizable, dark/light, translucent. |
| Live | Download/upload rate, 10-minute interactive graph (hover read-out), active interfaces, VPN tunnel throughput (shown, never added to totals), live per-app speeds. |
| Applications | Searchable list, sort by total/download/upload/name, share %, donut chart, per-app daily history, system-service filter, explicit **Unattributed** row. |
| History | Session, today, yesterday, last 7 days, this/previous week, last 30 days, this/previous month, this year, custom range, all time. |
| Networks | Per-network today/week/month totals, last connected, rename, remove profile, 30-day chart, linked plans. |
| Data plans | Multiple plans; limit, reset day, warning/critical %, per-network scope, daily limit, optional off-peak window/allowance; remaining, days left, recommended/day, average/day, estimated exhaustion and cycle-end (labelled estimates). |
| Reports | Weekly (Mon 08:00 for previous Mon–Sun, configurable, missed reports generated at next launch/wake), monthly, daily (hourly chart), custom range. Export **PDF** (A4, monochrome, charts + tables), **CSV**, **JSON**. |
| Alerts | 50/75/90/100 % + each plan's warning/critical, daily limit, unusual usage, rapid background downloading, report ready, billing reset — each sent once (deduplicated in SQLite). |
| Charts | Real-time lines, daily stacked bars, monthly trend, app donut, download vs upload, allowance rings/bars, 7×24 hourly heatmap. |
| Privacy | Delete all data, export full history (CSV), configurable retention. |

## How measurement works (and its limits)

Accuracy is prioritised over appearance. NETORA has three separate layers:

1. **Interface totals (authoritative).** Every *n* seconds NETORA reads the kernel's **64-bit** per-interface byte
   counters (`sysctl NET_RT_IFLIST2` → `if_data64`, the same source as `netstat -ib`).
   * Only **physical** interfaces are summed: Wi‑Fi, Ethernet, USB/Bluetooth tethering (`en*`, `bnep*`).
   * **VPN tunnels** (`utun`, `ipsec`, `ppp`) are excluded from totals — their traffic is already counted, encrypted,
     on the physical interface — so VPN traffic is never double counted. Loopback, AWDL/AirDrop, bridges and VM
     interfaces are excluded.
   * Counter **resets**, 32/64-bit **wrap-around**, **re-created interfaces** (new kernel index) and **implausible
     jumps** (> 50 Gbit/s) are handled explicitly; the first reading is a baseline, so nothing from before NETORA
     started is ever claimed.
2. **Per-application attribution.** Apple's built-in `/usr/bin/nettop` (no root, no kernel extension, no Network
   Extension) gives cumulative per-process socket bytes on Wi‑Fi/wired interfaces. NETORA:
   * keys processes by **PID + start time** (correct under PID reuse) and baselines processes that existed before
     monitoring started;
   * groups helpers under their parent **.app bundle** via the executable path (e.g. all Chrome helpers → Google
     Chrome); system daemons are shown individually with a *System* tag;
   * shows **Unattributed traffic** = interface total − attributed total. It includes processes that exited between
     samples, kernel/system traffic, and time when per-app monitoring was off. Values are never fabricated.
   * Exact per-app accounting with no gaps would require a Network Extension (content filter) with a paid Developer
     ID entitlement and user approval; NETORA deliberately avoids that.
3. **Historical aggregation.** Usage is stored in **15-minute buckets** per network. Every real UTC offset is a
   multiple of 15 minutes (e.g. +05:30), so days, weeks and months aggregate exactly in your current time zone,
   including DST days (23/25 h) and after time-zone changes.

**Persistence and crash safety.** Writes are batched (every 30 s, plus on sleep and quit) in one SQLite transaction
that also stores the current counter checkpoint. After a crash or restart **within the same boot**, NETORA resumes
from the checkpoint: the bytes in between are real OS-measured traffic, recorded as *approximate* and *unattributed*
(their exact time and network are unknown). After a **reboot**, counters restart from zero and traffic while NETORA was
not running **cannot be measured** — it is not claimed. Reports show **monitoring coverage** and days without data.

**Sleep / wake / network switching.** On sleep NETORA samples and flushes; the first sample after wake (Power Nap
traffic) is flagged approximate and unattributed. If an interface's network changes within one sample, that sample's
bytes stay unattributed rather than guessed.

**Total vs. internet-only.** Interface counters include **local network (LAN)** traffic (e.g. to a NAS or AirPlay).
macOS does not separate LAN from internet at interface level, so NETORA labels its figures as total network traffic.
Locally measured usage can differ from your ISP's billing (other devices, protocol overhead, rounding).

## Permissions

| Permission | Why | Without it |
|---|---|---|
| Notifications | Allowance / report alerts | Everything else works |
| Location Services | macOS 14+ only reveals the **Wi‑Fi name (SSID)** to apps with Location permission. NETORA never reads or stores your location. | Wi‑Fi traffic is recorded as “Wi‑Fi (name hidden)”; totals unaffected |
| Login item | Start at login (`SMAppService`) | Start manually |

No administrator password, kernel extension, Network Extension, Full Disk Access or Screen Recording is needed.
The app is **not sandboxed** because the App Sandbox forbids launching `/usr/bin/nettop`; it runs with the Hardened
Runtime. It makes **no network requests of its own**: no account, analytics, telemetry, ads or subscription, and it
never inspects packet contents, URLs, browsing history, passwords or messages.

Data: `~/Library/Application Support/NETORA/netora.sqlite` (schema: `Sources/NetoraCore/Database/schema.sql`).
Preferences: `~/Library/Preferences/app.netora.NETORA.plist`.

## Project structure

```
NETORA/
├── Package.swift            SwiftPM manifest (open in Xcode)
├── project.yml              XcodeGen spec for a native .xcodeproj
├── Config/                  Info.plist, NETORA.entitlements
├── scripts/                 build_app.sh, test.sh, sdk_env.sh, make_icon.swift
├── Sources/
│   ├── NetoraCore/          UI-free, fully tested logic
│   │   ├── Models/          Usage models, DataPlan, BillingCycle, PlanStatus
│   │   ├── NetworkMonitoring/  InterfaceReader (sysctl), CounterMath, InterfaceAccountant,
│   │   │                       ProcessAccounting (nettop parser, PID reuse, app grouping), UsageEngine
│   │   ├── Database/        SQLite wrapper, UsageStore, Aggregator, schema.sql
│   │   ├── Reports/         ReportBuilder, ReportScheduler, ReportExporter (CSV/JSON)
│   │   ├── Notifications/   AlertEngine (thresholds, dedupe keys, background-download detection)
│   │   └── Utilities/       ByteFormatter (decimal/binary), periods & 15-min buckets
│   └── NETORA/              The app (MVVM)
│       ├── App/             main.swift, AppDelegate (status item, popover, window, sleep/wake)
│       ├── Services/        MonitorService, NetworkInfoService (NWPathMonitor + CoreWLAN),
│       │                    ProcessSampler (nettop), notifications, launch at login
│       ├── ViewModels/      AppModel, SettingsStore, period selection
│       ├── Views/           Components (cards, charts, heatmap, donut), Popover, Pages (+ PDF rendering)
│       └── Resources/       AppIcon.icns (generated by scripts/make_icon.swift; other concepts: scripts/icon_concepts.swift)
└── Tests/NetoraCoreTests/   157 tests
```

## Tests

`scripts/test.sh` runs 61 Swift Testing tests covering: counter deltas, resets, 32/64-bit overflow, plausibility
guard, VPN/loopback exclusion, re-created interfaces, baselines, sleep/wake and gap flagging, checkpoint resume and
crash safety (no double counting), reboot refusal, network switching attribution, coverage across bucket boundaries,
nettop parsing, PID reuse, process termination, helper grouping, unit conversions (decimal/binary/parsing), SQLite
persistence across reopen, upsert accumulation, network filtering/renaming, retention pruning, delete-all, CSV escaping,
daily/weekly/monthly aggregation, +05:30 time zone, time-zone changes, DST (23 h / 25 h days), period ranges, heatmap,
off-peak split, billing cycles (incl. day 31 in February and midnight resets), plan forecasts, threshold alerts
(once each, re-armed per cycle), daily/unusual/background alerts, report scheduling (Monday 08:00, catch-up of missed
reports, monthly), report contents and CSV/JSON export. Test fixtures are synthetic and labelled as such; one test reads
this Mac's real counters.

## Troubleshooting

* **“NETORA can't be opened because Apple cannot check it”** — see Install step 2 (*Open Anyway* in Privacy & Security on macOS 15+).
* **Wi‑Fi shows “name hidden”** — Settings › Privacy › *Allow Wi‑Fi name access*, then enable NETORA in
  System Settings › Privacy & Security › Location Services.
* **No notifications** — System Settings › Notifications › NETORA. Running the bare binary (not the `.app`) disables them.
* **Launch at login fails** — move NETORA.app to /Applications first; approve it in System Settings › General › Login Items.
* **No per-app data** — check Settings › Monitoring › Per-application monitoring, and that `/usr/bin/nettop` exists.
* **Numbers differ from my ISP** — expected; see *Total vs. internet-only*.
* **Reset everything** — Settings › Storage › Delete all data (export first if you want a copy).
* **Build: `external macro implementation type 'SwiftUIMacros.StateMacro' could not be found`** — you are on Command
  Line Tools with the macOS 27 SDK; use `scripts/build_app.sh` / `scripts/test.sh`, which select a compatible SDK.

## Research notes (reference apps)

Inspired by, not copied from: **Bandwidth+** (simple menu bar totals), **TripMode** (per-app usage, hotspot
awareness, daily/weekly/monthly reports), **NetTop** and **NetSpeed** (live menu bar speeds), **Quota** (per-network
usage tracking with alerts before a limit, local-only), and similar tools such as Bytetally (per-Wi‑Fi budgets) and
DataCever (per-app session quotas). I could not find an App Store listing for **Packetly** to verify its features.
NETORA does not block or throttle apps (that requires a Network Extension) and never purchases data.

## Measured performance (this build, Apple Silicon, 2 s interval)

Measured from the process's CPU-time delta over 20–60 s windows on the development Mac:

| State | CPU (one core) | Memory (Activity Monitor) |
|---|---|---|
| Menu bar only, just launched | ~1.1 % | ~14 MB |
| Dashboard open, every page visited | ~3–8 % | ~60–77 MB |
| Menu bar only, after the dashboard was opened and closed | ~1.3 % | ~58 MB |

Memory is the physical footprint (what Activity Monitor shows), measured for 1.0.1. After the dashboard closes, only
about 21 MB is still in use (mostly Apple's framework caches); the rest is freed memory the system allocator keeps
until macOS needs it.

The dashboard and popover views are created when shown and released when closed, so closed views stop
rendering (before this, a closed dashboard kept re-rendering and held menu-bar-only use at ~4 %; the popover gets the
same treatment but was not measured separately). The `nettop` snapshot runs as
a separate process and is not included in NETORA's own figure. Your numbers will vary; check Activity Monitor.
A longer interval (Settings › Monitoring) reduces energy use further. The Intel (x86_64) slice compiles and links but was not run here.

## License

NETORA is released under the [MIT License](LICENSE).
