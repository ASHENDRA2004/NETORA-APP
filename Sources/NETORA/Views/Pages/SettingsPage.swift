import SwiftUI
import UniformTypeIdentifiers
import CoreLocation
import NetoraCore

struct SettingsPage: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var settings: SettingsStore
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var launchError: String?
    @State private var confirmDelete = false
    @State private var dbSize: UInt64 = 0
    @State private var storageMessage: String?
    @State private var notificationStatus = "Unknown"

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $settings.appearance) {
                    ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Show Dock icon while the dashboard is open", isOn: $settings.showDockIconWithDashboard)
            }

            Section("Menu bar") {
                Picker("Display", selection: $settings.menuBarMode) {
                    ForEach(MenuBarMode.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Show connection icon (Wi‑Fi / Ethernet / Hotspot)", isOn: $settings.showWiFiIconInMenuBar)
                if settings.menuBarMode == .remaining {
                    Picker("Allowance shown", selection: $settings.primaryPlanID) {
                        Text("First plan").tag("")
                        ForEach(model.plans) { Text($0.name).tag($0.id.uuidString) }
                    }
                }
                Text("Right-click the menu bar item for Dashboard, Settings and Quit.").font(.caption).foregroundStyle(.secondary)
            }

            Section("Monitoring") {
                Picker("Sampling interval", selection: $settings.sampleInterval) {
                    ForEach([1.0, 2, 3, 5, 10], id: \.self) { Text("\(Int($0)) second\($0 == 1 ? "" : "s")").tag($0) }
                }
                Toggle("Per-application monitoring (uses /usr/bin/nettop)", isOn: $settings.perAppMonitoring)
                Picker("Units", selection: $settings.unitStyle) {
                    ForEach(UnitStyle.allCases) { Text($0.title).tag($0) }
                }
                Text("Totals come from the kernel's 64-bit counters for physical interfaces (Wi‑Fi, Ethernet, tethering). VPN tunnels, loopback and AirDrop links are excluded so nothing is counted twice. Totals include local-network (LAN) traffic, which macOS does not separate at interface level.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Notifications") {
                Toggle("Enable notifications", isOn: $settings.notificationsEnabled)
                LabeledContent("System permission", value: notificationStatus)
                Group {
                    Toggle("Allowance thresholds (50 / 75 / 90 / 100 % + each plan's warning & critical)", isOn: $settings.alertPrefs.allowanceAlerts)
                    Toggle("Daily usage limit reached", isOn: $settings.alertPrefs.dailyLimitAlerts)
                    Toggle("Unusually high usage", isOn: $settings.alertPrefs.unusualUsageAlerts)
                    Toggle("Rapid background downloading", isOn: $settings.alertPrefs.backgroundDownloadAlerts)
                    if settings.alertPrefs.backgroundDownloadAlerts {
                        Picker("Background rate threshold", selection: $settings.alertPrefs.backgroundRateBytesPerSecond) {
                            ForEach([500_000.0, 1_000_000, 2_000_000, 5_000_000, 10_000_000], id: \.self) {
                                Text(ByteFormatter.rate($0, style: settings.unitStyle)).tag($0)
                            }
                        }
                    }
                    Toggle("Weekly & monthly report available", isOn: $settings.alertPrefs.reportAlerts)
                    Toggle("Billing cycle reset", isOn: $settings.alertPrefs.cycleResetAlerts)
                }
                .disabled(!settings.notificationsEnabled)
                Button("Open Notification Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.notifications")!)
                }
                .buttonStyle(.link)
                Text("Each alert is sent once per occurrence (per threshold per billing cycle, per day, or per app per hour).").font(.caption).foregroundStyle(.secondary)
            }

            Section("Reports") {
                Toggle("Generate weekly reports", isOn: $settings.reportSchedule.weeklyEnabled)
                Picker("Day", selection: $settings.reportSchedule.weekday) {
                    ForEach(1...7, id: \.self) { Text(Calendar.current.weekdaySymbols[$0 - 1]).tag($0) }
                }
                .disabled(!settings.reportSchedule.weeklyEnabled)
                Picker("Time", selection: $settings.reportSchedule.hour) {
                    ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
                }
                Toggle("Generate monthly reports (1st of each month)", isOn: $settings.reportSchedule.monthlyEnabled)
                Text("Reports cover Monday–Sunday. If the Mac is asleep or NETORA is closed at the scheduled time, the report is generated at the next launch or wake.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Storage") {
                Picker("Keep detailed history", selection: $settings.retentionDays) {
                    Text("Forever").tag(0)
                    Text("1 year").tag(365)
                    Text("2 years").tag(730)
                    Text("90 days").tag(90)
                }
                LabeledContent("Database size", value: ByteFormatter.string(dbSize, style: settings.unitStyle))
                LabeledContent("Location") {
                    Button(model.store.url?.deletingLastPathComponent().path ?? "In memory") {
                        if let url = model.store.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    .buttonStyle(.link)
                }
                HStack {
                    Button("Export usage history (CSV)…") {
                        model.flushAndRefresh()
                        do {
                            let csv = try model.store.exportUsageCSV()
                            storageMessage = nil
                            ExportService.save(data: Data(csv.utf8), suggestedName: "NETORA usage history.csv", type: .commaSeparatedText)
                        } catch {
                            StoreLog.failed("Exporting usage history", error)
                            storageMessage = StoreLog.message(error) + " Nothing was exported."
                        }
                    }
                    Button("Export app history (CSV)…") {
                        model.flushAndRefresh()
                        do {
                            let csv = try model.store.exportAppUsageCSV()
                            storageMessage = nil
                            ExportService.save(data: Data(csv.utf8), suggestedName: "NETORA app history.csv", type: .commaSeparatedText)
                        } catch {
                            StoreLog.failed("Exporting app history", error)
                            storageMessage = StoreLog.message(error) + " Nothing was exported."
                        }
                    }
                }
                if let storageMessage {
                    Text(storageMessage).font(.caption).foregroundStyle(.orange)
                }
                Button("Delete all data…", role: .destructive) { confirmDelete = true }
            }

            Section("Privacy") {
                Text("NETORA is local-first: no account, no analytics, no telemetry, no network requests of its own. It reads byte counters only — never packet contents, URLs, browsing history, passwords or messages. All history stays in a SQLite file on this Mac.")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                LabeledContent("Wi‑Fi name access (Location Services)", value: locationText)
                HStack {
                    Button("Allow Wi‑Fi name access") { model.network.requestSSIDAccess() }
                    Button("Open Location Services") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
                    }
                    .buttonStyle(.link)
                }
                Text("macOS requires Location permission for any app to read the Wi‑Fi network name. NETORA uses it only to separate usage per network and never requests or stores your location.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Startup") {
                Toggle("Launch NETORA at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { on in
                        do { try LaunchAtLogin.set(on); launchError = nil }
                        catch { launchError = error.localizedDescription; launchAtLogin = LaunchAtLogin.isEnabled }
                    }
                if LaunchAtLogin.requiresApproval {
                    Button("Approve in Login Items settings") { LaunchAtLogin.openSystemSettings() }.buttonStyle(.link)
                }
                if let launchError {
                    Text("Could not change login item: \(launchError). Move NETORA to /Applications and try again.").font(.caption).foregroundStyle(.orange)
                }
            }

            Section("About NETORA") {
                LabeledContent("Version", value: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")
                               + " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") + ")")
                LabeledContent("Tracking since", value: trackingSinceText)
                Text("NETORA measures data used by this Mac. Your provider may count differently; NETORA never purchases data.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .navigationTitle("Settings")
        .onAppear {
            updateDatabaseSize()
            launchAtLogin = LaunchAtLogin.isEnabled
            NotificationService.shared.authorizationStatus { s in
                switch s {
                case .authorized, .provisional: notificationStatus = "Allowed"
                case .denied: notificationStatus = Bundle.main.bundlePath.hasSuffix(".app") ? "Denied" : "Unavailable (not running as .app)"
                case .notDetermined: notificationStatus = "Not requested"
                default: notificationStatus = "Unknown"
                }
                if s == .notDetermined { NotificationService.shared.requestAuthorization() }
            }
        }
        .confirmationDialog("Delete all NETORA data?", isPresented: $confirmDelete) {
            Button("Delete everything", role: .destructive) { model.deleteAllData(); updateDatabaseSize() }
        } message: {
            Text("This permanently erases all usage history, network profiles, data plans and reports from this Mac. It cannot be undone. Consider exporting your history first.")
        }
    }

    private func updateDatabaseSize() {
        do {
            dbSize = try model.store.databaseSizeBytes()
        } catch {
            // Keep showing the last size that could be read.
            StoreLog.failed("Reading the database size", error)
        }
    }

    private var trackingSinceText: String {
        do {
            guard let value = try model.store.meta("firstLaunch").flatMap(Double.init) else { return "—" }
            return Fmt.dateTime.string(from: Date(timeIntervalSince1970: value))
        } catch {
            StoreLog.failed("Reading the tracking start date", error)
            return "Couldn’t read the date"
        }
    }

    private var locationText: String {
        switch model.network.locationAuthorizationStatus {
        case .authorized, .authorizedAlways: return model.connectivity.ssid != nil || !model.connectivity.wifiAssociated ? "Allowed" : "Allowed"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        default: return "Not requested"
        }
    }
}
