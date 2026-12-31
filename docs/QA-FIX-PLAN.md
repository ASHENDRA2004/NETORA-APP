# NETORA QA fix plan (review of commit 7054bcc)

Source: the external QA review `NETORA-QA.md`. Every finding below is checked against the code before it is fixed.

## Ground rules for every fix

- **Fix the cause, don't hide the symptom.** No `try?` that swallows an error, no `// TODO`, no silenced
  warnings, no deleted or weakened tests.
- **Errors reach the user in plain words** ("Couldn't save the data plan. Your changes were not saved."), never
  raw codes like "SQLite error 11".
- **Never lose or rewrite usage data silently.** If something fails, keep the old data and say so.
- **Every behaviour fix gets a regression test** in NetoraCore where it can be tested there. Each test fails on
  the old code and passes on the new.
- **Keep macOS 13 support** and the low memory use from 1.0.1.
- All 62 existing tests must still pass. The app must build with no new compiler warnings.

## Phases

Phases run in order. Inside phase 2 the two groups own different files, so they run at the same time in
separate git worktrees and are merged afterwards.

### Phase 1: storage and data safety (one agent; owns `Database/`, `Models/UsageModels.swift`)

| ID | Finding | Fix |
|---|---|---|
| S1 | A failed integrity check deletes the WAL, even if the move failed | Tell "couldn't check" apart from "confirmed corrupt". On confirmed corruption, close the connection, move the db, `-wal` and `-shm` together, check each move worked, then start fresh. Otherwise keep the files and report the error |
| S2 | Query failures come back as zero usage or empty lists | Store reads and writes throw. Callers decide what to show (the last good snapshot plus a message) |
| S3 | "Delete everything" can fail silently or bring old data back | `deleteAll` throws, runs on the store queue as one transaction, and supports clearing pending writes (the app side is done in phase 2) |
| S4 | Failed writes look successful | Writes and prune report success or failure, so callers only move markers forward after a commit |
| S5 | Removing a profile keeps the SSID in history | "Remove profile" explains what it removes. A separate "Forget network name" anonymises history rows, plans and saved reports |
| S6 | A real network called "unknown" merges with hidden Wi-Fi | Separate ID namespaces for named and hidden networks. Migrate old rows without guessing |
| S7 | SQLite binding errors are ignored | Check the parameter count and every bind return code, and reset statements on every exit path |
| S8 | Compiler concurrency warning in `UsageStore.swift:89` | Keep the store on its own queue in a way the compiler can check |

### Phase 2a: monitoring pipeline (agent; owns `Services/`, `ViewModels/`, `NetworkMonitoring/`, `Notifications/`, `App/`, `ApplicationsPage`, `SettingsPage`, `Popover/`, `DashboardView`)

| ID | Finding | Fix |
|---|---|---|
| M1 | Per-app monitoring counts the time it was switched off | Reset per-app baselines, timing and sustained alerts when monitoring is turned off or on. Throw away samples that were in flight |
| M2 | Settings are read and written from two threads | Apply an immutable settings snapshot on the monitor queue |
| M3 | Delete everything (app side) | Pause sampling, clear pending writes, delete, reset session totals and app lists. Show an error if it fails |
| M4 | Failed flushes, reports and prunes are marked as done | Only mark success after a commit. Retry with backoff. A report is only announced once it's saved |
| M5 | A failed interface read looks like zero traffic | Tell a failed read apart from an empty one. Don't count failed time as monitored time. Base rates on the last good reading |
| M6 | Bytes that cross midnight all go to the next day | Split bytes across the boundary in proportion to time, keeping the total exact |
| M7 | Per-app rates spike after a sampler failure | Track attempts and successes separately. Expire stale rates and reset alerts after a gap |
| M8 | Notifications count as delivered before they're sent | Record suppressed, queued and failed separately. Don't log full alert text |
| M9 | The UI can freeze while sampling or exporting | Don't wait on the sampler from the main thread. Put a time limit on shutdown. Build CSV exports in the background |
| M10 | Per-app totals grow without limit over long sessions | Keep session totals separate from live rates and expire inactive entries |
| M11 | "Current Session" includes earlier history | Use in-memory session counters, not a 15-minute bucket rounded down |
| M12 | A threshold slider can drop by one point | Store whole-number percentages and round consistently |
| M13 | Plan and network edits fail silently | Show the error. Confirm the edit only after it is saved |
| M14 | Applications detail chart shows the wrong range | Use the chosen dates, and cancel loads that are out of date |
| M15 | Concurrency warnings in `ProcessSampler.swift` and `Services/SystemServices.swift` | Fix them properly, without `@unchecked` workarounds |
| M16 | The PDF debug hook opens the real database and points to a missing script | Remove the hook, or point it at a temporary test database |

### Phase 2b: plans and reports (agent; owns `Reports/`, `Models/DataPlan.swift`, `Utilities/`, `DataPlansPage`, `ReportsPage`, `ReportViews`, `NetworksPage`)

| ID | Finding | Fix |
|---|---|---|
| R1 | Past reports include traffic from after the report date | Stop queries at the report date |
| R2 | Editing a plan can change its allowance | Keep the exact stored bytes for fields that weren't edited, and make formatting and parsing match both ways |
| R3 | Typing a huge number can crash the plan editor | Convert safely, reject invalid or zero allowances, and check boundary values |
| R4 | No networks selected means "all networks" | Require at least one network. Validate daily and off-peak fields, and reject identical off-peak start and end times |
| R5 | "Days left" is off by one around daylight saving changes | Count calendar days |
| R6 | Daily and custom CSV exports say "Weekly" | Pass the period type and comparison label to the exporter |
| R7 | Saved reports silently rebuild from today's data | Show the load error and label rebuilt reports |
| R8 | Reports can export the wrong selection | Cancel old loads, check a request ID, and disable export while loading (same for the Networks page) |
| R9 | Monthly app lists don't add up | Add an "Other apps" row and use the same limits in screen, PDF and CSV |
| R10 | Networks and plans overflow the PDF's second page | Paginate |
| R11 | Networks detail goes stale after a refresh | Reload the selected network on refresh |
| R12 | Coverage text says "no data" even when there were bytes | Say "no continuous monitoring" and keep recovered bytes |

### Phase 3: docs and release (done by me)

| ID | Finding | Fix |
|---|---|---|
| D1 | The release guide hashes the DMG before the signed rebuild | Sign and staple first, then copy, hash and attach that same file |
| D2 | README says 61 tests | Update the count after the fixes |

### Phase 4: verification

1. Merge phases 2a and 2b, then build a clean release.
2. Run every test with `scripts/test.sh`.
3. Run an independent code review of the whole change.
4. Install the app, click through every page, and check memory use against the 1.0.1 figures.
5. Update CHANGELOG (1.0.3), and commit without a co-author line.
