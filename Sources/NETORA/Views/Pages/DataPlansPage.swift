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

            if model.unreadablePlanCount > 0 {
                NoticeBanner(symbol: "exclamationmark.triangle", text: AppModel.unreadablePlansMessage(model.unreadablePlanCount))
            }

            if model.plans.isEmpty && model.unreadablePlanCount == 0 {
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
            PlanEditor(plan: plan, networks: model.networks, onSave: { if model.savePlan($0) { editing = nil } }, onCancel: { editing = nil })
                .environmentObject(settings)
                .modifier(ActionErrorAlert(model: model))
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
        if plan.appliesToAllNetworks { return "Applies to all networks" }
        if plan.networkIDs.isEmpty { return "Applies to no networks: edit the plan to choose one" }
        let names = plan.networkIDs.map { PlanEditor.networkName($0, profiles: model.networks) }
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
    let plan: DataPlan
    var networks: [NetworkProfile]
    var onSave: (DataPlan) -> Void
    var onCancel: () -> Void
    @EnvironmentObject var settings: SettingsStore
    /// Created when the sheet appears, so the allowance text uses the unit style in Settings.
    @State private var draft: PlanDraft?

    /// A readable name for a network ID, including IDs that no longer have a profile.
    static func networkName(_ id: String, profiles: [NetworkProfile]) -> String {
        if let p = profiles.first(where: { $0.id == id }) { return p.displayName }
        if NetworkProfile.isForgotten(id) { return NetworkProfile.forgottenName }
        if id == NetworkProfile.hiddenWiFiID { return "Wi‑Fi (name hidden)" }
        if id == NetworkProfile.legacyUnknownWiFiID { return NetworkProfile.legacyUnknownWiFiName }
        if id == NetworkProfile.unattributedID { return "Unattributed (gaps / sleep)" }
        return id + " (removed)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Data Plan").font(.system(size: 16, weight: .semibold)).padding([.horizontal, .top], 20)
            if let binding = Binding($draft) {
                form(binding)
                footer(binding.wrappedValue)
            } else {
                Spacer()
            }
        }
        .frame(width: 520, height: 660)
        .onAppear { if draft == nil { draft = PlanDraft(plan: plan, style: settings.unitStyle) } }
    }

    /// Networks to offer: every known profile, plus networks the plan already lists that have no profile
    /// (removed or forgotten), so they stay visible and can be turned off.
    private func networkChoices(_ d: PlanDraft) -> [(id: String, name: String)] {
        var out = networks.map { (id: $0.id, name: $0.displayName) }
        for id in d.networkIDs where !out.contains(where: { $0.id == id }) {
            out.append((id: id, name: Self.networkName(id, profiles: networks)))
        }
        return out
    }

    private func form(_ d: Binding<PlanDraft>) -> some View {
        Form {
            Section {
                TextField("Name", text: d.name)
                TextField("Monthly allowance", text: d.limitText, prompt: Text("e.g. 100 GB"))
                Stepper("Billing cycle resets on day \(d.wrappedValue.resetDay)", value: d.resetDay, in: 1...31)
                Text("Days past the end of a short month reset on its last day.").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Section("Alert thresholds") {
                Slider(value: d.warningThreshold, in: 0.5...0.99, step: 0.01) { Text("Warning \(Fmt.percent(d.wrappedValue.warningThreshold))") }
                Slider(value: d.criticalThreshold, in: 0.6...1.0, step: 0.01) { Text("Critical \(Fmt.percent(d.wrappedValue.criticalThreshold))") }
            }
            Section("Networks") {
                Toggle("All networks (including unattributed traffic)", isOn: d.allNetworks)
                if !d.wrappedValue.allNetworks {
                    let choices = networkChoices(d.wrappedValue)
                    if choices.isEmpty { Text("No networks recorded yet. Turn on “All networks”, or wait until NETORA has seen a network.").foregroundStyle(.secondary) }
                    ForEach(choices, id: \.id) { n in
                        Toggle(n.name, isOn: Binding(
                            get: { d.wrappedValue.networkIDs.contains(n.id) },
                            set: { on in
                                if on {
                                    if !d.wrappedValue.networkIDs.contains(n.id) { d.wrappedValue.networkIDs.append(n.id) }
                                } else {
                                    d.wrappedValue.networkIDs.removeAll { $0 == n.id }
                                }
                            }))
                    }
                }
            }
            Section("Optional limits") {
                Toggle("Daily usage limit", isOn: d.useDailyLimit)
                if d.wrappedValue.useDailyLimit { TextField("Daily limit", text: d.dailyText, prompt: Text("e.g. 3 GB")) }
                Toggle("Separate off-peak allowance", isOn: d.useOffPeak)
                if d.wrappedValue.useOffPeak {
                    Picker("Off-peak starts", selection: d.offPeakStart) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }
                    Picker("Off-peak ends", selection: d.offPeakEnd) { ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }
                    TextField("Off-peak allowance", text: d.offPeakLimitText, prompt: Text("e.g. 50 GB"))
                }
            }
        }
        .formStyle(.grouped)
    }

    private func footer(_ d: PlanDraft) -> some View {
        let problems = d.problems
        return HStack(alignment: .top) {
            if let first = problems.first {
                Text(first.message + (problems.count > 1 ? " (\(problems.count - 1) more to fix)" : ""))
                    .font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
            Button("Save") {
                if case .success(let p) = d.makePlan() { onSave(p) }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!problems.isEmpty)
        }
        .padding(20)
    }
}
