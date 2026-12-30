import SwiftUI
import WatchKit

/// The host while it holds the pump and the watch's own first reading has arrived; nil otherwise.
@MainActor enum LoanTreatments {
    static var host: WatchLoanHost? {
        guard let host = WatchLoanRuntime.host, host.isInControl else { return nil }
        return host
    }

    /// Rounded down to the pump's increment: what the bolus screens show and what is sent.
    static func units(_ amount: Double, increment: Decimal) -> Decimal {
        guard increment > 0 else { return 0 }
        var steps = Decimal(amount) / increment + Decimal(string: "0.000001")!
        var whole = Decimal()
        NSDecimalRound(&whole, &steps, 0, .down)
        return whole * increment
    }

    /// Two decimals, three for a 0.025 U step.
    static func text(_ units: Decimal, unit: String) -> String {
        "\(units.formatted(.number.precision(.fractionLength(2 ... 3)))) \(unit)"
    }
}

/// A bolus sent while the watch holds the pump, for the navigation stack.
struct LoanBolusRequest: Hashable, Identifiable {
    var units: Decimal
    var withCarbs: Bool
    var requestedAt: Date
    var id: Date { requestedAt }
}

/// Carbs saved on the watch, for the navigation stack.
struct LoanCarbsSaved: Hashable {
    var grams: Int
    var requestedAt = Date()
}

/// W7: asks to confirm a bolus over a limit, and tells what became of one after a tap on its message under the bubble.
struct LoanBolusProgressView: View {
    @Binding var navigationPath: NavigationPath
    let request: LoanBolusRequest
    let actions: TrioOnWatchActions
    /// When shown as a cover, closing dismisses the cover instead of popping the stack.
    var onClose: (() -> Void)?

    @State private var showingDoses = false

    var body: some View {
        let status = TrioOnWatchSource.status ?? TrioOnWatchStatus()
        let carbsSaved = status.bolusAnswer?.carbsSaved == true ||
            request.withCarbs && TrioOnWatchSource.carbsSaved(since: request.requestedAt)
        let view = status.bolusView(units: request.units, carbsSaved: carbsSaved)
        if case let .needsConfirmation(reason) = status.bolus {
            BolusOverrideConfirmationView(
                amount: request.units,
                reason: TrioOnWatchStatus.confirmationText(reason, carbsSaved: carbsSaved),
                confirm: {
                    Task { await actions.confirmBolus() }
                    // the line under the bubble shows the rest
                    onClose?()
                },
                cancel: close
            )
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden)
        } else {
            progress(view, delivery: status.bolus == .delivering ? status.bolusDelivery : nil, doses: status.recentDoses)
        }
    }

    private func progress(
        _ view: TrioOnWatchStatus.BolusView,
        delivery: WatchLoanBolusProgress?,
        doses: [TrioOnWatchStatus.Dose]
    ) -> some View {
        let isChecking = delivery.map { $0.delivered >= $0.units } ?? false
        return ScrollView {
            VStack(spacing: 8) {
                if let symbol = view.symbol {
                    Image(systemName: symbol).font(.title2).foregroundStyle(view.tint)
                        .accessibilityHidden(true)
                } else {
                    ProgressView()
                }
                Text(
                    isChecking ? String(localized: "Checking with pump", comment: "Bolus bar once the bolus should be done") :
                        view.title
                )
                .font(.headline)
                Text(view.detail).font(.footnote).multilineTextAlignment(.center)
                if let delivery {
                    ProgressView(value: NSDecimalNumber(decimal: delivery.fraction).doubleValue).tint(.insulin)
                    Text(String(
                        localized: "\(TrioOnWatchRules.insulin(delivery.delivered)) of \(TrioOnWatchRules.insulin(delivery.units))",
                        comment: "Watch bolus progress: delivered of total, each with its unit"
                    ))
                        .font(.footnote.monospacedDigit())
                }

                if view.showsCancel {
                    Button {
                        Task { await actions.cancelBolus() }
                    } label: {
                        Label(
                            String(localized: "Cancel Bolus", comment: "Watch button to cancel a running bolus"),
                            systemImage: "xmark.app"
                        )
                    }
                    .tint(.loopRed)
                }
                if view.showsRecentDoses {
                    Button(String(localized: "Recent Doses", comment: "Watch button to the recent doses list")) {
                        showingDoses = true
                    }
                }
                if view.needsAcknowledgement {
                    Button(String(localized: "OK", comment: "Dismiss button")) { close() }
                }
            }
            .padding()
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden)
        .sheet(isPresented: $showingDoses) {
            RecentDosesView(doses: doses)
        }
        .task(id: view) {
            if view.needsAcknowledgement {
                WKInterfaceDevice.current().play(.failure)
            } else if view.isFinished {
                WKInterfaceDevice.current().play(.success)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if !Task.isCancelled { close() }
            }
        }
    }

    private func close() {
        if let onClose {
            onClose()
        } else {
            navigationPath.removeLast(navigationPath.count)
        }
    }
}

/// The small list the unconfirmed-bolus screen links to. No retry from here.
struct RecentDosesView: View {
    let doses: [TrioOnWatchStatus.Dose]

    var body: some View {
        List {
            if doses.isEmpty {
                Text(String(localized: "No boluses in the last 6 hours.", comment: "Watch recent doses, empty"))
                    .font(.footnote)
            }
            ForEach(doses, id: \.date) { dose in
                let kind = dose.isExternal ? String(localized: "External", comment: "Watch: insulin the pump didn't give")
                    : dose.isAutomatic
                    ? String(localized: "SMB", comment: "Watch recent doses: automatic bolus")
                    : String(localized: "Bolus", comment: "Watch recent doses: manual bolus")
                let state = dose.isUnconfirmed
                    ? String(localized: "not confirmed", comment: "Watch recent doses: dose the pump hasn't confirmed")
                    : nil
                VStack(alignment: .leading) {
                    Text("\(kind) \(TrioOnWatchRules.insulin(dose.units))").font(.footnote.weight(.semibold))
                    Text([dose.date.formatted(date: .omitted, time: .shortened), state].compactMap { $0 }.joined(separator: ", "))
                        .font(.caption2)
                        .foregroundStyle(dose.isUnconfirmed ? Color.orange : Color.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .navigationTitle(String(localized: "Recent Doses", comment: "Watch recent doses title"))
    }
}

/// W8 result: carbs stay on the watch until they reach the phone, so "saved", not "logged". Shown once the save is
/// on disk (G-M14).
struct LoanCarbsSavedView: View {
    @Binding var navigationPath: NavigationPath
    let saved: LoanCarbsSaved

    @State private var outcome: Bool?

    var body: some View {
        VStack(spacing: 8) {
            switch outcome {
            case nil:
                ProgressView()
                Text(String(localized: "Saving carbs…", comment: "Watch: carbs being saved while in control"))
            case true?:
                Image(systemName: "checkmark.circle").font(.title2).foregroundStyle(Color.loopGreen)
                    .accessibilityHidden(true)
                Text(String(localized: "Carbs saved on your watch.", comment: "Watch carbs saved while in control"))
            case false?:
                Image(systemName: "xmark").font(.title2).foregroundStyle(Color.loopRed)
                    .accessibilityHidden(true)
                Text(String(localized: "Carbs not saved. Enter them again.", comment: "Watch: carbs couldn't be saved"))
                Button(String(localized: "OK", comment: "Dismiss button")) { navigationPath.removeLast(navigationPath.count) }
            }
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden)
        .task {
            for _ in 0 ..< 20 where !TrioOnWatchSource.carbsSaved(since: saved.requestedAt) {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            outcome = TrioOnWatchSource.carbsSaved(since: saved.requestedAt)
            WKInterfaceDevice.current().play(outcome == true ? .success : .failure)
            guard outcome == true else { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { navigationPath.removeLast(navigationPath.count) }
        }
    }
}

/// External insulin being saved on the watch, for the navigation stack.
struct LoanExternalInsulin: Hashable {
    let id: UUID
}

/// Waits for the save however long it takes: "not saved" too early would make the user log it twice.
struct LoanExternalInsulinView: View {
    @Binding var navigationPath: NavigationPath
    let entry: LoanExternalInsulin

    @State private var outcome: WatchLoanHost.ExternalInsulinOutcome?

    var body: some View {
        VStack(spacing: 8) {
            if let problem = outcome?.problem {
                Image(systemName: "xmark").font(.title2).foregroundStyle(Color.loopRed)
                    .accessibilityHidden(true)
                Text(problem)
                Button(String(localized: "OK", comment: "Dismiss button")) { navigationPath.removeLast(navigationPath.count) }
            } else if outcome != nil {
                Image(systemName: "checkmark.circle").font(.title2).foregroundStyle(Color.loopGreen)
                    .accessibilityHidden(true)
                Text(String(localized: "External insulin saved on your watch.", comment: "Watch: saved while in control"))
            } else {
                ProgressView()
                Text(String(localized: "Saving external insulin…", comment: "Watch: being saved while in control"))
            }
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .contain)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden)
        .task {
            while !Task.isCancelled, outcome == nil {
                if let latest = WatchLoanRuntime.host?.externalInsulinOutcome, latest.id == entry.id {
                    outcome = latest
                } else {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
            guard let outcome else { return }
            WKInterfaceDevice.current().play(outcome.problem == nil ? .success : .failure)
            guard outcome.problem == nil else { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { navigationPath.removeLast(navigationPath.count) }
        }
    }
}

/// W9 while in control: the loan's override or temp target presets. Starting and stopping use the watch's own record
/// store, synced back to the phone at the loan's end.
struct LoanAdjustmentSheet: View {
    let kind: AdjustmentPickerView.Kind
    let adjustment: TrioOnWatchStatus.Adjustment?
    let stop: () async -> Bool
    var presets: [TrioOnWatchStatus.Preset] = []
    var start: (String) async -> Bool = { _ in false }

    var body: some View {
        AdjustmentPickerView(
            kind: kind,
            running: adjustment.map { .init(name: $0.name ?? fallbackName, detail: detail(of: $0)) },
            presets: presets,
            note: String(
                localized: "Presets come from your iPhone. Changing them needs your iPhone.",
                comment: "Watch: overrides and temp targets during Trio on Watch"
            ),
            stop: {
                await stop()
                    ? .success(
                        kind == .override
                            ? String(localized: "Override stopped.", comment: "Watch: override stopped")
                            : String(localized: "Temp target stopped.", comment: "Watch: temp target stopped")
                    )
                    : .failure(String(
                        localized: "Trio on Watch couldn't save. Nothing was changed.",
                        comment: "Watch: stopping an override or temp target failed"
                    ))
            },
            start: { preset in
                await start(preset.id)
                    ? .success(String(localized: "\(preset.name) started.", comment: "Watch: preset started"))
                    : .failure(String(
                        localized: "Trio on Watch couldn't save. Nothing was changed.",
                        comment: "Watch: starting an override or temp target failed"
                    ))
            }
        )
    }

    private var fallbackName: String {
        kind == .override
            ? String(localized: "Override", comment: "Fallback override name")
            : String(localized: "Temp target", comment: "Fallback temp target name")
    }

    private func detail(of adjustment: TrioOnWatchStatus.Adjustment) -> String {
        adjustment.endsAt.map {
            String(
                localized: "Runs until \($0.formatted(date: .omitted, time: .shortened))",
                comment: "Watch: end time of the running override or temp target"
            )
        } ?? String(localized: "No end time", comment: "Watch: override without an end")
    }
}

/// W1: who is in control and how fresh the loop is, as symbol plus word plus age. Opens the status page.
struct ControlLineView: View {
    let line: TrioOnWatchStatus.ControlLine
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(line.text)
            } icon: {
                Image(systemName: line.symbol)
            }
            .font(.footnote)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(line.tier == .unknown ? Color.primary : line.tier.color)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(line.accessibilityLabel))
        .accessibilityHint(Text(String(localized: "Opens Trio on Watch status", comment: "Watch accessibility hint")))
    }
}

/// The running bolus in the control line's place.
struct BolusProgressLine: View {
    let text: String

    var body: some View {
        Label {
            Text(text).monospacedDigit()
        } icon: {
            Image(systemName: "cross.vial.fill")
        }
        .font(.footnote)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .foregroundStyle(Color.insulin)
    }
}

/// A bolus error or message in the control line's place: in full where it fits, else its short text.
struct BolusNoticeLine: View {
    let notice: BolusNotice
    let fontSize: CGFloat

    var body: some View {
        ViewThatFits(in: .vertical) {
            if !notice.title.isEmpty {
                Text(notice.title).bold() + Text(verbatim: " ") + Text(notice.detail)
            }
            Text(notice.short)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .font(.system(size: fontSize))
        .multilineTextAlignment(.center)
        .foregroundStyle(notice.tint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(notice.spokenText))
    }
}
