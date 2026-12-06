import SwiftUI
import NetoraCore

struct DataPlansPage: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var settings: SettingsStore
    @State private var editing: DataPlan?

    var body: some View {
        PageScroll {
            HStack(alignment: .bottom) {
                PageHeader(title: "Data Plans", subtitle: "Allowances, billing cycles and forecasts")
                Button {
                    editing = DataPlan(name: "Home Internet", limitBytes: 100_000_000_000, resetDay: 1)
                } label: { Label("New Plan", systemImage: "plus") }
                .controlSize(.large)
            }

            NoticeBanner(text: "NETORA measures traffic on this Mac only. Your provider bills all devices on the connection and may count differently (headers, rounding, other devices), so its figure can differ. NETORA never buys data or changes your plan.")

            if model.plans.isEmpty {
                Card {
                    EmptyStateView(symbol: "gauge.with.dots.needle.0percent", title: "No data plans",
                                   message: "Create a plan to track a monthly allowance, get threshold alerts and see forecasts.")
                }
            }

            ForEach(model.plans) { plan in
                let status = model.planStatuses.first { $0.plan.id == plan.id }
                planCard(plan, status: status)
            }
        }
        .sheet(item: $editing) { plan in
            PlanEditor(plan: plan, networks: model.networks, onSave: { model.savePlan($0); editing = nil }, onCancel: { editing = nil })
                .environmentObject(settings)
        }
    }

    private func planCard(_ plan: DataPlan, status: PlanStatus?) -> some View {
        let isPrimary = settings.primaryPlanID == plan.id.uuidString || (settings.primaryPlanID.isEmpty && model.plans.first?.id == plan.id)
        return Card(plan.name, symbol: "gauge.with.dots.needle.50percent", trailing: AnyView(HStack(spacing: 8) {
            if isPrimary { Pill(text: "Menu bar", symbol: "menubar.rectangle") }
            if !plan.isEnabled { Pill(text: "Paused") }
            Menu {
                Button("Edit…") { editing = plan }
                Button("Show in menu bar") { settings.primaryPlanID = plan.id.uuidString; model.objectWillChange.send() }
                Button(plan.isEnabled ? "Pause" : "Resume") { var p = plan; p.isEnabled.toggle(); model.savePlan(p) }
                Divider()
                Button("Delete", role: .destructive) { model.deletePlan(plan) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).frame(width: 26)
        })) {
            if let s = status {
                HStack(alignment: .center, spacing: 24) {
                    ProgressRing(fraction: s.fractionUsed, color: Theme.levelColor(s.level), label: Fmt.percent(s.fractionUsed), caption: "used")
                        .frame(width: 110, height: 110)
                    Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 12) {
                        GridRow {
                            metric("Allowance", settings.bytes(plan.limitBytes))
                            metric("Consumed", settings.bytes(s.usedBytes))
                            metric("Remaining", settings.bytes(s.remainingBytes))
                            metric("Days left", "\(s.remainingWholeDays)")
                        }
                        GridRow {
                            metric("Recommended / day", settings.bytes(s.recommendedDailyBytes))
                            metric("Average / day", settings.bytes(s.averageDailyBytes))
                            metric("Est. cycle end", settings.bytes(s.projectedCycleBytes), estimate: true)
                            metric("Est. runs out", s.estimatedExhaustion.map { Fmt.date.string(from: $0) } ?? "Not before reset", estimate: true)
                        }
                    }
                }
                UsageBar(fraction: s.fractionUsed, color: Theme.levelColor(s.level))
                HStack {
                    Text("Cycle \(Fmt.range(s.cycle)) · resets on day \(plan.resetDay)")
                    Spacer()
                    Text(scopeText(plan))
                }
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                if let off = plan.offPeak {
                    Text("Off-peak \(String(format: "%02d:00–%02d:00", off.startHour, off.endHour)): \(settings.bytes(s.offPeakUsedBytes)) of \(settings.bytes(off.limitBytes)) used (not counted against the main allowance).")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                if let daily = plan.dailyLimitBytes {
                    Text("Today: \(settings.bytes(s.todayBytes)) of \(settings.bytes(daily)) daily limit").font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                Text("Estimates assume your average daily usage so far this cycle continues.").font(.system(size: 9.5)).foregroundStyle(.tertiary)
            } else {
                Text(plan.isEnabled ? "Calculating…" : "This plan is paused.").foregroundStyle(.secondary).font(.system(size: 12))
            }
        }
    }

    private func scopeText(_ plan: DataPlan) -> String {
        if plan.networkIDs.isEmpty { return "Applies to all networks" }
        let names = plan.networkIDs.map { id in model.networks.first { $0.id == id }?.displayName ?? id }
        return "Applies to: " + names.joined(separator: ", ")
    }

    private func metric(_ k: String, _ v: String, estimate: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(v).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(k + (estimate ? " (estimate)" : "")).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

struct PlanEditor: View {
    @State var plan: DataPlan
    var networks: [NetworkProfile]
    var onSave: (DataPlan) -> Void
    var onCancel: () -> Void
    @EnvironmentObject var settings: SettingsStore
    @State private var limitText = ""
    @State private var dailyText = ""
    @State private var useDaily = false
    @State private var useOffPeak = false
    @State private var offStart = 0
    @State private var offEnd = 8
    @State private var offLimitText = ""
    @State private var allNetworks = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Data Plan").font(.system(size: 16, weight: .semibold)).padding([.horizontal, .top], 20)
            Form {
                Section {
                    TextField("Name", text: $plan.name)
                    TextField("Monthly allowance", text: $limitText, prompt: Text("e.g. 100 GB"))
                    Stepper("Billing cycle resets on day \(plan.resetDay)", value: $plan.resetDay, in: 1...31)
                    Text("Days past the end of a short month reset on its last day.").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Section("Alert thresholds") {
                    Slider(value: $plan.warningThreshold, in: 0.5...0.99, step: 0.01) { Text("Warning \(Fmt.percent(plan.warningThreshold))") }
                    Slider(value: $plan.criticalThreshold, in: 0.6...1.0, step: 0.01) { Text("Critical \(Fmt.percent(plan.criticalThreshold))") }
                }
                Section("Networks") {
                    Toggle("All networks (including unattributed traffic)", isOn: $allNetworks)
                    if !allNetworks {
                        if networks.isEmpty { Text("No networks recorded yet.").foregroundStyle(.secondary) }
                        ForEach(networks) { n in
                            Toggle(n.displayName, isOn: Binding(
                                get: { plan.networkIDs.contains(n.id) },
                                set: { on in
                                    if on { plan.networkIDs.append(n.id) } else { plan.networkIDs.removeAll { $0 == n.id } }
                                }))
                        }
                    }
                }
                Section("Optional limits") {
                    Toggle("Daily usage limit", isOn: $useDaily)
                    if useDaily { TextField("Daily limit", text: $dailyText, prompt: Text("e.g. 3 GB")) }
                    Toggle("Separate off-peak allowance", isOn: $useOffPeak)
                    if useOffPeak {
                        Picker("Off-peak starts", selection: $offStart) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }
                        Picker("Off-peak ends", selection: $offEnd) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }
                        TextField("Off-peak allowance", text: $offLimitText, prompt: Text("e.g. 50 GB"))
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if ByteFormatter.parse(limitText) == nil {
                    Text("Enter an allowance like “100 GB”.").font(.system(size: 11)).foregroundStyle(.orange)
                }
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(ByteFormatter.parse(limitText) == nil || plan.name.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 520, height: 640)
        .onAppear {
            limitText = ByteFormatter.string(plan.limitBytes, style: settings.unitStyle)
            useDaily = plan.dailyLimitBytes != nil
            dailyText = plan.dailyLimitBytes.map { ByteFormatter.string($0, style: settings.unitStyle) } ?? ""
            useOffPeak = plan.offPeak != nil
            offStart = plan.offPeak?.startHour ?? 0
            offEnd = plan.offPeak?.endHour ?? 8
            offLimitText = plan.offPeak.map { ByteFormatter.string($0.limitBytes, style: settings.unitStyle) } ?? ""
            allNetworks = plan.networkIDs.isEmpty
        }
    }

    private func save() {
        guard let limit = ByteFormatter.parse(limitText) else { return }
        var p = plan
        p.limitBytes = limit
        p.criticalThreshold = max(p.criticalThreshold, p.warningThreshold)
        p.dailyLimitBytes = useDaily ? ByteFormatter.parse(dailyText) : nil
        p.offPeak = useOffPeak ? OffPeakWindow(startHour: offStart, endHour: offEnd, limitBytes: ByteFormatter.parse(offLimitText) ?? 0) : nil
        if allNetworks { p.networkIDs = [] }
        onSave(p)
    }
}
