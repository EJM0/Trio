import SwiftUI

struct BoostDosingSettingsView: View {
    @AppStorage(BoostShadow.brakeKey) private var brake = false
    @AppStorage(BoostAdaptive.Key.nightMode) private var nightMode = false
    @AppStorage(BoostAdaptive.Key.rebound) private var rebound = false
    @AppStorage(BoostAdaptive.Key.recovery) private var recovery = false
    @AppStorage(BoostAdaptive.Key.nightModeOffset) private var nightModeOffset = BoostAdaptive.Settings().nightModeOffset

    var body: some View {
        BoostSettingsForm("Dosing") {
            Section {
                Toggle("Hypo Brake", isOn: $brake)
                Toggle("Night Mode", isOn: $nightMode)
                if nightMode {
                    Stepper("Night Mode BG Offset: \(Int(nightModeOffset)) mg/dL", value: $nightModeOffset, in: 0 ... 90)
                }
                Toggle("Post-Rescue Rebound Scale", isOn: $rebound)
                Toggle("Post-Exercise Recovery", isOn: $recovery)
            } footer: {
                Text(
                    "These options only reduce insulin and leave oref's temp basal unchanged. Hypo Brake scales SMBs above 30% hypo risk. Night Mode blocks SMBs below target + the BG offset during the night window. Rebound Scale reduces SMBs for 45 minutes after a low below 75 mg/dL. Post-Exercise Recovery halves V5's dose after sustained activity and needs Activity and Sleep."
                )
            }
            .listRowBackground(Color.chart)
        }
    }
}
