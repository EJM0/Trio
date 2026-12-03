import Charts
import SwiftUI

struct BoostDiagnosticsView: View {
    @AppStorage(BoostShadow.brakeKey) private var brake = false
    @AppStorage(BoostAdaptive.Key.rebound) private var rebound = false
    @AppStorage(BoostAdaptive.Key.nightMode) private var nightMode = false

    @State private var entries: [BoostShadow.Entry] = []
    @State private var logSize = 0
    @State private var confirmsReset = false

    private static let day = 288

    var body: some View {
        BoostSettingsForm("Last 24 Hours") {
            if let latest = entries.last {
                latestLoop(latest)
            } else {
                Section {
                    Text("No Loop Data")
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("Boost's models score each loop, including watch loops during a loan.")
                }
                .listRowBackground(Color.chart)
            }

            lastDay
            logSection
        }
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog("Reset the Boost log?", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("Reset Log", role: .destructive) {
                Task {
                    await BoostShadow.shared.resetLog()
                    await load()
                }
            }
        }
    }

    private func latestLoop(_ latest: BoostShadow.Entry) -> some View {
        Section {
            row("Hypo Risk", BoostShadow.Scores.percent(latest.scores.hypoRisk))
            row(brake ? "SMB Scaled To" : "SMB Would Be Scaled To", BoostShadow.Scores.percent(latest.scores.smbScale))
            if let orefSMB = latest.orefSMB {
                row("SMB", "\(orefSMB) U → \(latest.smb ?? orefSMB) U")
            }
            row("Hypo Risk (v13)", latest.scores.hypoRiskV13.map(BoostShadow.Scores.percent) ?? "–")
            row("Meal Likelihood", latest.scores.mealLikely.map(BoostShadow.Scores.percent) ?? "–")
            if let activity = latest.activity {
                row("Activity", activity.classification.state)
                row(
                    "Profile, Target",
                    "\(activity.classification.profilePercent) %"
                        + (activity.classification.target.map { ", \(Int($0)) mg/dL" } ?? "")
                )
                row("Sleep", activity.sleep.rawValue + (activity.gateOpen ? "" : String(localized: ", gate closed")))
                row(
                    "Steps 15/60 min",
                    "\(activity.steps15.map(String.init) ?? "–") / \(activity.steps60.map(String.init) ?? "–") (\(activity.stepsFeed))"
                )
                row("Heart Rate", activity.heartRate.map { "\(Int($0)) bpm" } ?? "–")
            }
            if let v5 = latest.v5 {
                row("V5 Meal State", "\(v5.state.rawValue), score \(String(format: "%.2f", v5.score))")
                row("V5 Would Give", String(format: "%.2f U", v5.wouldDose) + (v5.hardGate.map { " (\($0))" } ?? ""))
            }
            if let note = latest.v6 {
                row("V6 Gave", "\(latest.smb ?? 0) U, \(note)")
            }
            if let trio = latest.trio {
                row(
                    "ISF Trio / Boost",
                    [trio.isf, trio.boostISF, trio.boostISFTdd].map { $0.map { String(format: "%.0f", $0) } ?? "–" }
                        .joined(separator: " / ") + " (\(trio.dynamicISF))"
                )
            }
            if let adaptive = latest.adaptive {
                if let sustained = adaptive.fourColumnSustained {
                    row("4-Column Hypo Risk", BoostShadow.Scores.percent(sustained))
                }
                if let target = adaptive.preMealTarget {
                    row("Pre-Meal Target", "\(Int(target)) mg/dL, meal in \(adaptive.preMealMinutes ?? 0) min")
                }
                if let target = adaptive.recoveryTarget, let until = adaptive.recoveryUntil {
                    row("Recovery", "\(Int(target)) mg/dL until \(until.formatted(date: .omitted, time: .shortened))")
                }
                if let scale = adaptive.reboundScale {
                    row(rebound ? "Rebound Scale" : "Rebound Scale Would Be", BoostShadow.Scores.percent(scale))
                }
                if adaptive.nightModeBlocked == true {
                    row(nightMode ? "Night Mode" : "Night Mode Would", String(localized: "stop the SMB"))
                }
                if let load = adaptive.activityLoadPercent {
                    row("Activity Load ISF", String(format: "%+.0f %%", load))
                }
            }
            if let activity = latest.activity, let start = activity.nightStartMinute, let end = activity.nightEndMinute {
                row(
                    "Night Used",
                    "\(clockText(start)) – \(clockText(end)) (\(activity.nightSource ?? String(localized: "set"))), resting \(activity.restingHr ?? 0) bpm"
                )
            }
        } header: {
            Text("Latest Loop, \(latest.date.formatted(date: .omitted, time: .shortened))")
        } footer: {
            Text(
                "v13 is a comparison model and does not dose. Activity, V5, adaptive targets, and the 4-column model are logged as shadows."
            )
        }
        .listRowBackground(Color.chart)
    }

    private var lastDay: some View {
        Section {
            chart
            row("Loops", "\(entries.count)")
            row("Loops Without TDD", "\(entries.filter { ($0.features["sug_TDD"] ?? 0) <= 0 }.count)")
            if let tdd = entries.last?.features["sug_TDD"] {
                row("TDD Used", units(tdd))
            }
            row("Risk Over 30 %", "\(entries.filter { $0.scores.hypoRisk > 0.3 }.count)")
            row("Risk Over 60 %", "\(entries.filter { $0.scores.hypoRisk > 0.6 }.count)")
            row(brake ? "SMB Withheld" : "Brake Would Withhold", units(withheld))
            let v5Entries = entries.compactMap(\.v5)
            if !v5Entries.isEmpty {
                row("V5 Meal Sessions", "\(v5Entries.filter(\.sessionStarted).count)")
                row("V5 Would Give / oref SMB", units(v5Entries.map(\.wouldDose).reduce(0, +)) + " / " + units(orefSMBs))
            }
        } header: {
            Text("Last 24 Hours")
        }
        .listRowBackground(Color.chart)
    }

    private var logSection: some View {
        Section {
            row("Log Size", logSize.formatted(.byteCount(style: .file)))
            if logSize > 0 {
                ShareLink(item: BoostShadow.logURL) {
                    Label("Share Log", systemImage: "square.and.arrow.up")
                }
            }
            Button("Reset Log", role: .destructive) { confirmsReset = true }
                .disabled(logSize == 0)
        } header: {
            Text("Log")
        } footer: {
            Text(
                "The log contains loop scores, model inputs, activity, and V5 results. Share it to evaluate Boost or reset it to clear the history."
            )
        }
        .listRowBackground(Color.chart)
    }

    private var chart: some View {
        Chart {
            ForEach(entries, id: \.date) { (entry: BoostShadow.Entry) in
                LineMark(
                    x: .value("Time", entry.date),
                    y: .value("Hypo Risk", entry.scores.hypoRisk * 100)
                )
                .foregroundStyle(Color.loopRed)
            }
            RuleMark(y: .value("Scaling", 30))
                .foregroundStyle(.orange.opacity(0.5))
                .lineStyle(StrokeStyle(dash: [4]))
            RuleMark(y: .value("Tiers Off", 60))
                .foregroundStyle(.red.opacity(0.5))
                .lineStyle(StrokeStyle(dash: [4]))
        }
        .chartYScale(domain: 0 ... 100)
        .chartYAxis { AxisMarks(values: [0, 30, 60, 100]) }
        .chartYAxisLabel("%")
        .frame(height: 160)
    }

    private var withheld: Double {
        entries.reduce(0) { sum, entry in
            guard let orefSMB = entry.orefSMB?.double else { return sum }
            let given = entry.smb?.double ?? orefSMB
            return sum + (given < orefSMB ? orefSMB - given : orefSMB * (1 - entry.scores.smbScale))
        }
    }

    private var orefSMBs: Double {
        entries.filter { $0.v5 != nil }.compactMap { $0.orefSMB?.double }.reduce(0, +)
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }

    private func clockText(_ minute: Int) -> String {
        Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(minute) * 60)
            .formatted(date: .omitted, time: .shortened)
    }

    private func units(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2))) + " U"
    }

    private func load() async {
        let since = Date().addingTimeInterval(-24 * 60 * 60)
        entries = await BoostShadow.shared.entries(limit: Self.day * 2).filter { $0.date >= since }
        logSize = await BoostShadow.shared.logSize()
    }
}
