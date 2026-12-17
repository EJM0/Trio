import Foundation
import Testing
@testable import Trio

/// The loop popup's pills and conclusion from a Boost reason.
@Suite("DeterminationReasonTests") struct DeterminationReasonTests {
    let reason = "Autosens ratio: 0.94, ISF: 55→58.50, Dosing sensitivity: 58.5 using lowest predicted BG;COB: 0, Dev: 14, "
        + "BGI: -0.35, ISF: 58.5, CR: 10, Target: 101, minPredBG 101, minGuardBG 88, IOBpredBG 95, UAMpredBG 88; "
        + "Eventual BG 101 >= 101, no temp, setting 1.2U/hr. boostV5[shadow]: state=observing score=0.42 wouldSMB=0.15U; "
        + "ml(hypo=0.02 meal=0.31) asleep nightMode(SMB suppressed)"

    @Test("Boost's dosing-ISF note is its own short pill") func parts() {
        let parts = DeterminationReason.parts(reason)
        #expect(parts.contains("Dosing ISF: 58.5"))
        #expect(parts.contains("COB: 0"))
        #expect(!parts.contains { $0.contains(";") })
    }

    @Test("The conclusion is oref's, Boost's part apart") func conclusion() {
        #expect(DeterminationReason.conclusion(reason) == "Eventual BG 101 >= 101, no temp, setting 1.2U/hr.")
        #expect(DeterminationReason.boost(reason)?.hasPrefix("boostV5[shadow]") == true)
        #expect(DeterminationReason.conclusion("COB: 0, Dev: 1; Eventual BG 90 < 100") == "Eventual BG 90 < 100")
        #expect(DeterminationReason.boost("COB: 0; Eventual BG 90") == nil)
    }

    @Test("The pills leave out what the Boost rows show") func withoutBoostRows() {
        let parts = DeterminationReason.parts(
            "Autosens ratio: 0.95, ISF: 55→87.20, Dosing sensitivity: 87.2 using current BG;COB: 52.6, Dev: 67, ISF: 87.2, "
                + "CR: 9, COBpredBG: 263; Eventual BG 263"
        )
        #expect(DeterminationReason.withoutBoostRows(parts) == ["Autosens ratio: 0.95", "Dev: 67", "CR: 9", "COBpredBG: 263"])
    }

    @Test("Boost's state as pills") func boostTags() {
        #expect(DeterminationReason.boostTags(reason) == [
            "Boost: shadow", "V5: observing 0.42", "V5 would: 0.15 U",
            "Hypo: 2 %", "Meal: 31 %", "Asleep", "Night mode: no SMB"
        ])
    }
}
