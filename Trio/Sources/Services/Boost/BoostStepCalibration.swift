import Foundation

/// Boost's step thresholds from the person's own Apple Health steps (Boost › From Apple Health): the four exercise
/// thresholds at the top of their waking windows, the inactivity threshold at their quiet hours, the lie-in steps
/// from their mornings. Recalculated weekly; each run moves a value by at most `maxChange`, and a move that adds
/// insulin waits while auto-config's hypo guard is tripped. Pure but for `last`, so the rules are tested without
/// HealthKit.
enum BoostStepCalibration {
    struct Values: Codable, Equatable {
        var steps5: Double
        var steps15: Double
        var steps30: Double
        var steps60: Double
        var inactivity: Double
        var sleepIn: Double
    }

    struct Run: Codable, Equatable {
        var values: Values
        var days: Int
        var at: Date
    }

    static let windowDays = 28
    static let minDays = 7
    static let binsPerDay = 288
    /// A weekly run moves each value by at most this fraction, as auto-config's redrive does.
    static let maxChange = 0.25

    /// One rule per value. Exercise floors are a steady walk, so pottering about never reads as exercise; the ceilings
    /// are twice AAPS's defaults. `moreInsulinWhenHigher`: a higher exercise or inactivity threshold, or a lower lie-in
    /// one, means less exercise, more inactivity raise or fewer lie-ins, so more insulin.
    private struct Rule {
        let key: WritableKeyPath<Values, Double>
        let bounds: ClosedRange<Double>
        let step: Double
        let moreInsulinWhenHigher: Bool
    }

    private static let rules = [
        Rule(key: \.steps5, bounds: 300 ... 840, step: 10, moreInsulinWhenHigher: true),
        Rule(key: \.steps15, bounds: 600 ... 1600, step: 25, moreInsulinWhenHigher: true),
        Rule(key: \.steps30, bounds: 900 ... 2400, step: 50, moreInsulinWhenHigher: true),
        Rule(key: \.steps60, bounds: 1200 ... 3600, step: 50, moreInsulinWhenHigher: true),
        Rule(key: \.inactivity, bounds: 100 ... 500, step: 25, moreInsulinWhenHigher: true),
        Rule(key: \.sleepIn, bounds: 100 ... 600, step: 50, moreInsulinWhenHigher: false)
    ]

    /// The thresholds `bins` support: 5-minute step counts, oldest first, from a local midnight, `binsPerDay` a day.
    /// `awake` marks the bins outside the night window; `wakeBin` is the bin of the day the night ends. Days with
    /// no steps (a watch left off, a phone at home) are left out. nil below `minDays` days with steps.
    static func derive(bins: [Double], awake: [Bool], wakeBin: Int) -> (values: Values, days: Int)? {
        let days = bins.count / binsPerDay
        let dayHasSteps = (0 ..< days).map { d in bins[d * binsPerDay ..< (d + 1) * binsPerDay].contains { $0 > 0 } }
        let counted = dayHasSteps.filter { $0 }.count
        guard counted >= minDays else { return nil }

        var prefix = [0.0]
        for b in bins { prefix.append(prefix.last! + b) }
        var awakeRun = 0
        var runs: [Int] = [] // awake bins ending at each index
        for a in awake { awakeRun = a ? awakeRun + 1 : 0
            runs.append(awakeRun) }
        func windowSums(_ k: Int) -> [Double] {
            (k - 1 ..< min(bins.count, awake.count)).compactMap { i in
                guard runs[i] >= k, dayHasSteps[i / binsPerDay] else { return nil }
                return prefix[i + 1] - prefix[i + 1 - k]
            }.sorted()
        }
        func quantile(_ v: [Double], _ q: Double) -> Double { v.isEmpty ? 0 : v[min(v.count - 1, Int(q * Double(v.count)))] }

        let hour = windowSums(12)
        let mornings = (0 ..< days).filter { dayHasSteps[$0] }.compactMap { d -> Double? in
            let start = d * binsPerDay + wakeBin
            guard start + 12 <= bins.count else { return nil }
            return prefix[start + 12] - prefix[start]
        }.sorted()
        let raw = Values(
            steps5: quantile(windowSums(1), 0.95),
            steps15: quantile(windowSums(3), 0.95),
            steps30: quantile(windowSums(6), 0.95),
            steps60: quantile(hour, 0.95),
            inactivity: quantile(hour, 0.25),
            // below half an ordinary first hour up is still in bed
            sleepIn: quantile(mornings, 0.5) * 0.5
        )
        var values = raw
        for rule in rules {
            values[keyPath: rule.key] = (
                min(max(raw[keyPath: rule.key], rule.bounds.lowerBound), rule.bounds.upperBound)
                    / rule.step
            ).rounded() * rule.step
        }
        return (values, counted)
    }

    /// One run from `current` toward `target`. The first run applies the target at once, later ones move each value by
    /// at most `maxChange`; a move that adds insulin is held while `hypoGuardTripped`.
    static func next(current: Values, target: Values, firstRun: Bool, hypoGuardTripped: Bool) -> Values {
        var next = current
        for rule in rules {
            next[keyPath: rule.key] = move(
                current[keyPath: rule.key], toward: target[keyPath: rule.key], step: rule.step,
                moreInsulinWhenHigher: rule.moreInsulinWhenHigher, firstRun: firstRun, hypoGuardTripped: hypoGuardTripped
            )
        }
        return next
    }

    /// One value's run: the whole way on the first, `maxChange` at most after; held where it would add insulin while
    /// the hypo guard is tripped.
    static func move(
        _ from: Double, toward target: Double, step: Double, moreInsulinWhenHigher: Bool, firstRun: Bool,
        hypoGuardTripped: Bool
    ) -> Double {
        var to = target
        if !firstRun, from > 0 { to = min(max(to, from * (1 - maxChange)), from * (1 + maxChange)) }
        if hypoGuardTripped, to != from, (to > from) == moreInsulinWhenHigher { to = from }
        return (to / step).rounded() * step
    }

    // MARK: - Heart rate

    /// Resting and maximum heart rate from Health (Boost › Heart-rate values from Health): the median of Apple's daily
    /// resting heart rate, and the 90th percentile of the daily maxima but never the highest day, so one artefact does
    /// not set it. A higher
    /// value of either lowers the Karvonen zone and so lets the inactivity raise through more often: more insulin.
    struct HeartRate: Codable, Equatable {
        var resting: Double
        var max: Double
    }

    struct HeartRateRun: Codable, Equatable {
        var values: HeartRate
        var days: Int
        var at: Date
    }

    static let restingBounds: ClosedRange<Double> = 35 ... 100
    static let maxBounds: ClosedRange<Double> = 150 ... 220

    /// `resting`: Apple's daily resting heart rates; `dailyMax`: each day's highest. nil below `minDays` of each.
    static func deriveHeartRate(resting: [Double], dailyMax: [Double]) -> (values: HeartRate, days: Int)? {
        guard resting.count >= minDays, dailyMax.count >= minDays else { return nil }
        func quantile(_ v: [Double], _ q: Double) -> Double { let v = v.sorted()
            return v[min(v.count - 1, Int(q * Double(v.count)))] }
        let rest = min(max(quantile(resting, 0.5), restingBounds.lowerBound), restingBounds.upperBound)
        // never the single highest day: a higher max means more insulin, and an artefact is one day
        let maxima = dailyMax.sorted()
        let top = min(
            max(maxima[min(maxima.count - 2, Int(0.9 * Double(maxima.count)))], maxBounds.lowerBound),
            maxBounds.upperBound
        )
        return (HeartRate(resting: rest.rounded(), max: top.rounded()), min(resting.count, dailyMax.count))
    }

    static func nextHeartRate(current: HeartRate, target: HeartRate, firstRun: Bool, hypoGuardTripped: Bool) -> HeartRate {
        HeartRate(
            resting: move(
                current.resting, toward: target.resting, step: 1, moreInsulinWhenHigher: true, firstRun: firstRun,
                hypoGuardTripped: hypoGuardTripped
            ),
            max: move(
                current.max, toward: target.max, step: 1, moreInsulinWhenHigher: true, firstRun: firstRun,
                hypoGuardTripped: hypoGuardTripped
            )
        )
    }

    // MARK: - Store

    private static let lastKey = "boost_step_calibration_v1"

    private static let lastHeartRateKey = "boost_hr_calibration_v1"

    static var last: Run? {
        get { UserDefaults.standard.data(forKey: lastKey).flatMap { try? JSONDecoder().decode(Run.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: lastKey) }
    }

    static var lastHeartRate: HeartRateRun? {
        get {
            UserDefaults.standard.data(forKey: lastHeartRateKey)
                .flatMap { try? JSONDecoder().decode(HeartRateRun.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: lastHeartRateKey) }
    }

    /// Weekly, or daily while there were too few days to calibrate.
    static func isDue(now: Date) -> Bool { isDue(at: last?.at, days: last?.days, now: now) }
    static func isHeartRateDue(now: Date) -> Bool { isDue(at: lastHeartRate?.at, days: lastHeartRate?.days, now: now) }

    private static func isDue(at: Date?, days: Int?, now: Date) -> Bool {
        guard let at, let days else { return true }
        return now.timeIntervalSince(at) >= (days >= minDays ? 7 : 1) * 86400
    }
}

extension BoostStepCalibration.Values {
    init(_ p: Preferences) {
        func d(_ v: Decimal) -> Double { (v as NSDecimalNumber).doubleValue }
        self.init(
            steps5: d(p.boostActivitySteps5), steps15: d(p.boostActivitySteps15), steps30: d(p.boostActivitySteps30),
            steps60: d(p.boostActivitySteps60), inactivity: d(p.boostInactivitySteps), sleepIn: d(p.boostSleepInSteps)
        )
    }

    func apply(to p: inout Preferences) {
        p.boostActivitySteps5 = Decimal(steps5)
        p.boostActivitySteps15 = Decimal(steps15)
        p.boostActivitySteps30 = Decimal(steps30)
        p.boostActivitySteps60 = Decimal(steps60)
        p.boostInactivitySteps = Decimal(inactivity)
        p.boostSleepInSteps = Decimal(sleepIn)
    }
}

extension BoostStepCalibration.HeartRate {
    init(_ p: Preferences) {
        self.init(
            resting: (p.boostHrRestingBpm as NSDecimalNumber).doubleValue,
            max: (p.boostHrMaxBpm as NSDecimalNumber).doubleValue
        )
    }

    func apply(to p: inout Preferences) {
        p.boostHrRestingBpm = Decimal(resting)
        p.boostHrMaxBpm = Decimal(max)
    }
}
