import SwiftUI

struct BoostV5SettingsView: View {
    @State private var autoConfig: BoostAutoConfig.Operative?
    @State private var confirmsActiveDosing = false

    @AppStorage(BoostV6.Knobs.Key.dosing) private var activeDosing = false
    @AppStorage(BoostV6.Knobs.Key.aggression) private var aggression: Double?
    @AppStorage(BoostV6.Knobs.Key.hypoCaution) private var hypoCaution: Double?
    @AppStorage(BoostV6.Knobs.Key.sensitivity) private var sensitivity: Double?
    @AppStorage(BoostV6.Knobs.Key.confirmedCap) private var confirmedCap: Double?
    @AppStorage(BoostV6.Knobs.Key.committedCap) private var committedCap: Double?
    @AppStorage(BoostV6.Knobs.Key.composedFloor) private var composedFloor: Bool?
    @AppStorage(BoostV6.Knobs.Key.velocityBudget) private var velocityBudget: Bool?
    @AppStorage(BoostV6.Knobs.Key.primerCap) private var primerCap: Double?
    @AppStorage(BoostV6.Knobs.Key.primerUseTempBasal) private var primerUseTempBasal: Bool?
    @AppStorage(BoostV6.Knobs.Key.tranche) private var tranche: Bool?
    @AppStorage(BoostV6.Knobs.Key.trancheFraction) private var trancheFraction: Double?
    @AppStorage(BoostV6.Knobs.Key.trancheThreshold) private var trancheThreshold: Double?

    var body: some View {
        BoostSettingsForm("Active Dosing") {
            dosingSection
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private var dosingSection: some View {
        let automatic = BoostV6.Knobs.automatic(autoConfig)
        return Section {
            Toggle(
                "Active Dosing",
                isOn: Binding(
                    get: { activeDosing },
                    set: { on in
                        if on { confirmsActiveDosing = true } else { activeDosing = false }
                    }
                )
            )
            knob("Aggression", $aggression, automatic.aggression, BoostV6.Knobs.Key.aggression, step: 0.05, "%.2f")
            knob("Hypo Caution", $hypoCaution, automatic.hypoCaution, BoostV6.Knobs.Key.hypoCaution, step: 0.1, "%.1f")
            knob("Insulin Budget Scale", $sensitivity, automatic.sensitivity, BoostV6.Knobs.Key.sensitivity, step: 0.05, "%.2f")
            knob(
                "Confirmed Dose Cap",
                $confirmedCap,
                automatic.confirmedCapU,
                BoostV6.Knobs.Key.confirmedCap,
                step: 0.25,
                "%.2f U"
            )
            knob(
                "Committed Dose Cap",
                $committedCap,
                automatic.committedCapU,
                BoostV6.Knobs.Key.committedCap,
                step: 0.05,
                "%.2f U"
            )
            toggle("Composed Brake Floor", $composedFloor, automatic.composedFloor)
            toggle("Velocity-Budget Floor (High Tail)", $velocityBudget, automatic.velocityBudget)
            knob("Acceleration Primer", $primerCap, automatic.primerCapU, BoostV6.Knobs.Key.primerCap, step: 0.05, "%.2f U")
            toggle("Primer TBR Fallback", $primerUseTempBasal, automatic.primerUseTempBasal)
            toggle("Confirm Tranche", $tranche, automatic.tranche)
            if tranche ?? automatic.tranche {
                knob(
                    "Tranche Fraction Given Now",
                    $trancheFraction,
                    automatic.trancheFraction,
                    BoostV6.Knobs.Key.trancheFraction,
                    step: 0.05,
                    "%.2f"
                )
                knob(
                    "Tranche Release Threshold",
                    $trancheThreshold,
                    automatic.trancheThreshold,
                    BoostV6.Knobs.Key.trancheThreshold,
                    step: 0.01,
                    "%.2f"
                )
            }
            if BoostV6.Knobs.Key.all.contains(where: { UserDefaults.standard.object(forKey: $0) != nil }) {
                Button("Use Auto-Config Values") {
                    aggression = nil
                    hypoCaution = nil
                    sensitivity = nil
                    confirmedCap = nil
                    committedCap = nil
                    composedFloor = nil
                    velocityBudget = nil
                    primerCap = nil
                    primerUseTempBasal = nil
                    tranche = nil
                    trancheFraction = nil
                    trancheThreshold = nil
                }
            }
        } header: {
            Text("V5 Active Dosing (V6)")
        } footer: {
            Text(
                "During a confirmed or committed meal, V5 can give more than oref. Outside those states, during the night, and after a recent low, it cannot exceed oref. It runs on phone loops only and remains within Max IOB, pump bolus, and rolling SMB caps. Review the shadow data before enabling. Grey values come from auto-config; editing one uses your value."
            )
        }
        .listRowBackground(Color.chart)
        .confirmationDialog("Let V5 dose?", isPresented: $confirmsActiveDosing, titleVisibility: .visible) {
            Button("Turn On Active Dosing", role: .destructive) { activeDosing = true }
        } message: {
            Text("V5 can give more insulin than oref for a meal it detects. Check its shadow in the log first.")
        }
    }

    private func toggle(_ title: LocalizedStringKey, _ value: Binding<Bool?>, _ automatic: Bool) -> some View {
        Toggle(isOn: Binding(get: { value.wrappedValue ?? automatic }, set: { value.wrappedValue = $0 })) {
            Text(title).foregroundStyle(value.wrappedValue == nil ? .secondary : .primary)
        }
    }

    private func knob(
        _ title: LocalizedStringKey,
        _ value: Binding<Double?>,
        _ automatic: Double,
        _ key: String,
        step: Double,
        _ format: String
    ) -> some View {
        Stepper(
            value: Binding(get: { value.wrappedValue ?? automatic }, set: { value.wrappedValue = $0 }),
            in: BoostV6.Knobs.ranges[key] ?? 0 ... 10,
            step: step
        ) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value.wrappedValue ?? automatic))
                    .foregroundStyle(value.wrappedValue == nil ? .secondary : .primary)
            }
        }
    }

    private func load() async {
        autoConfig = await BoostAutoConfigStore.shared.operative
    }
}
