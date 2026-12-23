import Foundation
import Testing
@testable import Trio

/// Boost's state handed between phone and watch around a loan: the newer side wins, so a late batch never rolls the
/// phone back.
@Suite("BoostLoanStateTests") struct BoostLoanStateTests {
    private func defaults() -> UserDefaults {
        let name = "BoostLoanStateTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func stamp(_ defaults: UserDefaults, _ seconds: Double, ring: String) {
        defaults.set(seconds, forKey: "boost.loanState.writtenAt")
        defaults.set(ring, forKey: "boost_ml_ring_buffer_v12")
    }

    @Test("Nothing to hand over before Boost ever ran") func empty() {
        #expect(BoostLoanState.export(defaults()) == nil)
    }

    @Test("The newer state is taken, an older one is not") func newerWins() {
        let phone = defaults()
        let watch = defaults()
        stamp(phone, 1000, ring: "phone")
        stamp(watch, 500, ring: "old watch")
        watch.set("stale", forKey: "boost_mealtime_history")

        #expect(BoostLoanState.adopt(BoostLoanState.export(phone), into: watch))
        #expect(watch.string(forKey: "boost_ml_ring_buffer_v12") == "phone")
        // a key the newer side doesn't have is dropped with the rest of the old state
        #expect(watch.object(forKey: "boost_mealtime_history") == nil)

        // the watch loops on; the phone takes the result
        stamp(watch, 2000, ring: "watch")
        #expect(BoostLoanState.adopt(BoostLoanState.export(watch), into: phone))
        #expect(phone.string(forKey: "boost_ml_ring_buffer_v12") == "watch")

        // the phone loops again, then a late batch from the loan arrives
        let late = BoostLoanState.export(watch)
        stamp(phone, 3000, ring: "phone again")
        #expect(!BoostLoanState.adopt(late, into: phone))
        #expect(phone.string(forKey: "boost_ml_ring_buffer_v12") == "phone again")
    }

    @Test("Workout times, a running target before a workout and meal times go both ways") func workoutAndMealTimes() {
        let phone = defaults()
        let watch = defaults()
        let starts = [1_798_000_000_123.4, 1_798_600_000_000]
        stamp(phone, 1000, ring: "phone")
        phone.set(starts, forKey: BoostWorkoutTimes.startsKey)
        phone.set(Data("running".utf8), forKey: BoostWorkoutTimes.stateKey)
        phone.set(Data("meals".utf8), forKey: "boost_mealtime_history")

        #expect(BoostLoanState.adopt(BoostLoanState.export(phone), into: watch))
        #expect(watch.array(forKey: BoostWorkoutTimes.startsKey) as? [Double] == starts)
        #expect(watch.data(forKey: BoostWorkoutTimes.stateKey) == Data("running".utf8))
        #expect(watch.data(forKey: "boost_mealtime_history") == Data("meals".utf8))

        // started or changed on the watch, back with its records
        stamp(watch, 2000, ring: "watch")
        watch.set(Data("ended".utf8), forKey: BoostWorkoutTimes.stateKey)
        #expect(BoostLoanState.adopt(BoostLoanState.export(watch), into: phone))
        #expect(phone.data(forKey: BoostWorkoutTimes.stateKey) == Data("ended".utf8))
        #expect(phone.array(forKey: BoostWorkoutTimes.startsKey) as? [Double] == starts)
    }
}
