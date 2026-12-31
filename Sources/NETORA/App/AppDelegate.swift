import AppKit
import SwiftUI
import Combine
import NetoraCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    let settings = SettingsStore()
    lazy var model = AppModel(settings: settings)
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var dashboardWindow: NSWindow?
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Headless verification hook: `NETORA --render-report-pdf <file.pdf>` renders this week's
        // report from the real database and exits (used by scripts/verify_pdf.sh).
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-report-pdf"), i + 1 < args.count {
            let cal = settings.calendar
            let r: WeeklyReport
            do {
                r = try ReportBuilder(store: model.store, calendar: cal).weekly(for: cal.weekInterval(containing: Date()))
            } catch {
                print("PDF failed: " + StoreLog.message(error))
                exit(1)
            }
            let ok = PDFExporter.write(report: ReportDisplay(weekly: r, title: "Weekly Report"), unit: settings.unitStyle,
                                       to: URL(fileURLWithPath: args[i + 1]))
            print(ok ? "PDF written" : "PDF failed")
            exit(ok ? 0 : 1)
        }
        NotificationService.shared.setUp()
        NotificationService.shared.onOpenReport = { [weak self] id in
            self?.model.pendingReportID = id
            self?.openDashboard(page: .reports)
        }

        setUpStatusItem()
        setUpPopover()
        applyAppearance()
        model.start()

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.monitor.willSleep() }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.monitor.didWake()
                self?.model.housekeeping() // generates any report that became due while asleep
            }
        }
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.model.monitor.frontmostBundlePath = app?.bundleURL?.path }
        }
        NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }

        // Menu bar text refreshes at most once per second.
        model.objectWillChange
            .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updateStatusItem() } }
            .store(in: &cancellables)
        settings.objectWillChange
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updateStatusItem(); self?.applyAppearance() } }
            .store(in: &cancellables)

        if !settings.hasCompletedOnboarding {
            settings.hasCompletedOnboarding = true
            NotificationService.shared.requestAuthorization()
            openDashboard(page: .overview)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.shutdown()
        return .terminateNow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openDashboard(page: nil)
        return true
    }

    // MARK: - Status item

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageLeading
        button.setAccessibilityTitle("NETORA")
        updateStatusItem()
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "Open Dashboard", action: #selector(openDashboardAction), keyEquivalent: "d").target = self
            menu.addItem(withTitle: "Settings…", action: #selector(openSettingsAction), keyEquivalent: ",").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit NETORA", action: #selector(quit), keyEquivalent: "q").target = self
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
            return
        }
        togglePopover()
    }

    func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let s = settings.unitStyle
        let down = ByteFormatter.rate(model.downloadRate, style: s)
        let up = ByteFormatter.rate(model.uploadRate, style: s)
        let today = ByteFormatter.string(model.today.total, style: s)
        let remaining = model.primaryPlan.map { ByteFormatter.string($0.remainingBytes, style: s) + " left" } ?? "No plan"
        let title: String
        switch settings.menuBarMode {
        case .iconOnly: title = ""
        case .speeds: title = "↓ \(down)  ↑ \(up)"
        case .todayUsage: title = today
        case .remaining: title = remaining
        case .speedAndTotal: title = "↓ \(down) | ↑ \(up) | \(today)"
        }

        let active = model.downloadRate + model.uploadRate > 20_000
        var symbol: String
        if settings.menuBarMode == .iconOnly || !settings.showWiFiIconInMenuBar {
            symbol = active ? "arrow.up.arrow.down.circle.fill" : "arrow.up.arrow.down.circle"
        } else if !model.connectivity.isConnected {
            symbol = "wifi.slash"
        } else {
            switch model.connectivity.primaryKind {
            case .ethernet: symbol = "cable.connector.horizontal"
            case .hotspot: symbol = "personalhotspot"
            default: symbol = "wifi"
            }
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Network activity")
        image?.isTemplate = true
        button.image = image?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        button.attributedTitle = NSAttributedString(string: title.isEmpty ? "" : " " + title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        ])
        button.toolTip = "NETORA — ↓ \(down)  ↑ \(up) · Today \(today)"
    }

    // MARK: - Popover

    private func setUpPopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    /// The popover's SwiftUI tree is built when it opens and released when it closes. A hosting
    /// controller kept alive while hidden still observes `AppModel` and re-renders on every sample,
    /// which is pure wasted CPU for a menu bar app that sits idle most of the time.
    private func makePopoverContent() -> NSViewController {
        let root = PopoverView(
            openDashboard: { [weak self] in self?.popover.performClose(nil); self?.openDashboard(page: .overview) },
            openSettings: { [weak self] in self?.popover.performClose(nil); self?.openDashboard(page: .settings) },
            quit: { NSApp.terminate(nil) })
            .environmentObject(model)
            .environmentObject(settings)
        let host = NSHostingController(rootView: root)
        host.sizingOptions = [.preferredContentSize]
        return host
    }

    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
        trimMemory()
    }

    /// After a window or the popover goes away, most of the memory its views used is free but still held by the
    /// allocator. Hand it back to macOS so NETORA's footprint drops back to its menu-bar-only size.
    private func trimMemory() {
        model.store.releaseMemory()
        // SwiftUI frees some of a closed window's objects a few seconds later, so release twice.
        for delay in [2.0, 12.0] {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
                _ = malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            model.refresh()
            if popover.contentViewController == nil { popover.contentViewController = makePopoverContent() }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    // MARK: - Dashboard

    @objc private func openDashboardAction() { openDashboard(page: .overview) }
    @objc private func openSettingsAction() { openDashboard(page: .settings) }
    @objc private func quit() { NSApp.terminate(nil) }

    func openDashboard(page: DashboardPage?) {
        if let page { model.page = page }
        if dashboardWindow == nil {
            let root = DashboardView()
                .environmentObject(model)
                .environmentObject(settings)
            let controller = NSHostingController(rootView: root)
            let window = NSWindow(contentViewController: controller)
            window.title = "NETORA"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.toolbarStyle = .unified
            window.toolbar = NSToolbar(identifier: "netora.dashboard")
            window.setContentSize(NSSize(width: 1120, height: 760))
            window.minSize = NSSize(width: 860, height: 580)
            window.center()
            window.setFrameAutosaveName("NETORADashboard")
            window.isReleasedWhenClosed = false
            window.delegate = self
            dashboardWindow = window
        }
        if settings.showDockIconWithDashboard { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
        dashboardWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === dashboardWindow else { return }
        NSApp.setActivationPolicy(.accessory)
        // Tear the dashboard down instead of hiding it: a closed-but-retained hosting controller keeps
        // re-rendering charts on every sample. The frame is restored from its autosave name next time.
        window.saveFrame(usingName: "NETORADashboard")
        DispatchQueue.main.async { [weak self] in
            window.contentViewController = nil
            window.delegate = nil
            if self?.dashboardWindow === window { self?.dashboardWindow = nil }
            AppIconCache.removeAll()
            self?.trimMemory()
        }
    }

    private func applyAppearance() {
        switch settings.appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
