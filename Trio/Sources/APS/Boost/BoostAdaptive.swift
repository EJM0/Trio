import Foundation

/// Stage 7: Boost's other adaptive and learning parts (github.com/Diabettech/Boost, AGPL-3.0: `calculateBoostIsf`,
/// `SleepHistoryTracker`, `MealTimeLearner`, `InsulinNeedWatch`, `DailyStepHistoryTracker`, `HypoFourColumnShadow`,
/// night mode and the post-rescue rebound scale in `OpenAPSBoostPlugin.kt` / `DetermineBasalBoost.kt`, post-exercise
/// recovery). Night mode and the rebound scale only take insulin away and have switches; everything else is logged,
/// never applied to oref's inputs.
///
/// Left out on purpose: the volume-weighted TDD shadow (Boost itself rejected the candidate and only logs it) and the
/// post-rescue tight-ramp crossover trial (a research arm).
enum BoostAdaptive {
    /// The switches on the Boost page; all off by default.
    enum Key {
        static let nightMode = "BoostShadow.nightMode"
        static let rebound = "BoostShadow.rebound"
        static let recovery = "BoostShadow.recovery.on"
        /// Stages 3 and 7 changing oref's inputs: the activity profile and targets, the inactivity raise, the
        /// recovery target, the pre-meal target.
        static let activityDosing = "BoostShadow.activityDosing"
        static let inactivityDosing = "BoostShadow.inactivityDosing"
        static let recoveryTargetDosing = "BoostShadow.recoveryTargetDosing"
        static let preMealDosing = "BoostShadow.preMealDosing"
        static let nightModeOffset = "BoostShadow.nightModeOffset"
        static let nightModeAutoBySleep = "BoostShadow.nightModeAutoBySleep"
        static let nightModeDisableWithCob = "BoostShadow.nightModeDisableWithCob"
        static let nightModeDisableWithLowTt = "BoostShadow.nightModeDisableWithLowTt"
        static let recoveryHours = "BoostShadow.recoveryHours"
        static let recoveryTarget = "BoostShadow.recoveryTarget"
        static let recoveryMinMinutes = "BoostShadow.recoveryMinMinutes"
        static let preMealTarget = "BoostShadow.preMealTarget"
        static let preMealLeadMinutes = "BoostShadow.preMealLeadMinutes"
    }

    static func isOn(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }

    /// Boost's values for night mode, post-exercise recovery and the pre-meal target; a missing key is Boost's default.
    struct Settings: Equatable {
        var nightModeOffset = 27.0
        var nightModeAutoBySleep = false
        var nightModeDisableWithCob = false
        var nightModeDisableWithLowTt = false
        var recoveryHours = 2.0
        var recoveryTarget = 144.0
        var recoveryMinMinutes = 10
        var preMealTarget = 72.0
        var preMealLeadMinutes = 60

        static var stored: Settings {
            let d = UserDefaults.standard
            var s = Settings()
            s.nightModeOffset = d.object(forKey: Key.nightModeOffset) as? Double ?? s.nightModeOffset
            s.nightModeAutoBySleep = d.bool(forKey: Key.nightModeAutoBySleep)
            s.nightModeDisableWithCob = d.bool(forKey: Key.nightModeDisableWithCob)
            s.nightModeDisableWithLowTt = d.bool(forKey: Key.nightModeDisableWithLowTt)
            s.recoveryHours = d.object(forKey: Key.recoveryHours) as? Double ?? s.recoveryHours
            s.recoveryTarget = d.object(forKey: Key.recoveryTarget) as? Double ?? s.recoveryTarget
            s.recoveryMinMinutes = d.object(forKey: Key.recoveryMinMinutes) as? Int ?? s.recoveryMinMinutes
            s.preMealTarget = d.object(forKey: Key.preMealTarget) as? Double ?? s.preMealTarget
            s.preMealLeadMinutes = d.object(forKey: Key.preMealLeadMinutes) as? Int ?? s.preMealLeadMinutes
            return s
        }
    }

    // MARK: - Stages 3 and 7 in oref's inputs

    /// What Boost changes before oref runs: a profile percentage (basal, ISF and carb ratio, as Boost's profile switch)
    /// and a target. Trio's oref takes it as an override.
    struct Adjustment: Codable, Equatable {
        var percent: Int
        var target: Double?
        var reason: String
    }

    struct Switches: Equatable {
        var activity = false
        var inactivity = false
        var recoveryTarget = false
        var preMeal = false

        static var stored: Switches {
            Switches(
                activity: isOn(Key.activityDosing),
                inactivity: isOn(Key.inactivityDosing),
                recoveryTarget: isOn(Key.recoveryTargetDosing),
                preMeal: isOn(Key.preMealDosing)
            )
        }
    }

    /// Nil when nothing changes. The user's own override wins over all of it; a temp target over every target (oref
    /// takes a temp target before an override's). The recovery target comes first, as Boost's is a temp target the
    /// activity target then leaves alone; the pre-meal target is suppressed in exercise and recovery already.
    static func adjustment(
        activity: BoostActivity.Shadow?,
        recoveryTarget: Double?,
        preMealTarget: Double?,
        userOverride: Bool,
        tempTarget: Bool,
        switches: Switches
    ) -> Adjustment? {
        guard !userOverride else { return nil }
        var percent = 100
        var reasons: [String] = []
        if let classification = activity?.classification {
            let inactive = classification.state == "INACTIVE"
            if inactive ? switches.inactivity : switches.activity, classification.profilePercent != 100 {
                percent = classification.profilePercent
                reasons.append("\(classification.state.lowercased()) \(percent) %")
            }
        }
        var target: Double?
        if !tempTarget {
            if switches.recoveryTarget, let recoveryTarget {
                target = recoveryTarget
                reasons.append("recovery target \(Int(recoveryTarget))")
            } else if switches.activity, let activityTarget = activity?.classification.target {
                target = activityTarget
                reasons.append("activity target \(Int(activityTarget))")
            } else if switches.preMeal, let preMealTarget {
                target = preMealTarget
                reasons.append("pre-meal target \(Int(preMealTarget))")
            }
        }
        guard percent != 100 || target != nil else { return nil }
        return Adjustment(percent: percent, target: target, reason: reasons.joined(separator: " + "))
    }

    // MARK: - Boost's dynamic ISF

    struct TDD: Equatable {
        var sevenDay: Double
        var lastDay: Double
        var last24h: Double
    }

    /// Boost's ISF for this loop (`calculateBoostIsf`). In Boost's default mode (TDD off) it is the profile's ISF:
    /// glucose has no effect ("velocity" is 0). In TDD mode the ISF at Boost's normal target (99 mg/dL) comes from the
    /// blended TDD, `1800 / (TDD × ln(99 / divisor + 1))`, and glucose bends it on the log curve, above 210 mg/dL at a
    /// third of the slope.
    static func boostISF(profileSens: Double, bg: Double, insulinPeak: Double, tdd: TDD?) -> Double? {
        guard profileSens > 0, bg > 0 else { return nil }
        guard let tdd, tdd.sevenDay > 0 else { return profileSens }
        let normalTarget = 99.0
        let bgCap = 210.0
        let peak = min(75, max(30, insulinPeak))
        let divisor = peak < 60 ? (90 - peak) + 30 : (90 - peak) + 40
        let bgCurrent = bg > bgCap ? bgCap + (bg - bgCap) / 3 : bg
        let logTerm = log(normalTarget / divisor + 1)
        // Boost blends a weighted 8 hours too; Trio keeps no 4- and 8-hour totals, so the last 24 hours stand in
        let blended = tdd.last24h * 0.33 + tdd.sevenDay * 0.34 + tdd.lastDay * 0.33
        // a TDD far below what the profile implies is incomplete history: Boost keeps the profile's ISF
        guard blended >= 1800 / profileSens * 0.35, logTerm > 0 else { return profileSens }
        let sensAtTarget = 1800 / (blended * logTerm)
        return sensAtTarget * logTerm / log(bgCurrent / divisor + 1)
    }

    // MARK: - Learned sleep window and resting heart rate (SleepHistoryTracker)

    struct SleepSession: Codable, Equatable {
        var start: Date
        var wake: Date
        var sleepHrP10: Int?
        var daytimeHrP10: Int?
        var wakeReason: String?
    }

    struct SleepHistory: Codable, Equatable {
        var sessions: [SleepSession] = []
        var openStart: Date?
        /// Heart rates gathered while asleep and while awake since the last wake, for the 10th percentiles.
        var sleepHr: [Double] = []
        var dayHr: [Double] = []
        var lastHrSample: Date?
    }

    struct LearnedSleep: Equatable {
        var nightStartMinute: Int?
        var wakeMinute: Int?
        var restingHr: Int?
        var daytimeHr: Int?
        var sessions: Int
    }

    static let sleepWindowDays = 28.0
    static let minSessions = 7
    static let learnedBandMinutes = 90

    static func p10(_ values: [Double], minSamples: Int = 30) -> Int? {
        let valid = values.filter { $0.isFinite && $0 > 0 }.sorted()
        guard valid.count >= minSamples else { return nil }
        return Int(valid[Int(Double(valid.count - 1) * 0.10)])
    }

    static func circularMean(_ minutes: [Int]) -> Int? {
        guard !minutes.isEmpty else { return nil }
        let angles = minutes.map { 2 * Double.pi * Double($0) / 1440 }
        let mean = atan2(angles.map(sin).reduce(0, +), angles.map(cos).reduce(0, +))
        // rounded, where Boost truncates and so returns a minute early for identical times
        return Int(((mean + 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi) / (2 * .pi) * 1440).rounded()) % 1440
    }

    /// Feeds the detector's transitions and this loop's heart rates into the history.
    static func track(
        _ h: inout SleepHistory,
        previous: BoostActivity.SleepState,
        next: BoostActivity.SleepState,
        wakeReason: String?,
        heartRates: [BoostActivity.HeartRate],
        now: Date
    ) {
        let fresh = heartRates.filter { $0.date > (h.lastHrSample ?? .distantPast) }
        if let newest = fresh.map(\.date).max() { h.lastHrSample = newest }
        if next == .sleeping { h.sleepHr = Array((h.sleepHr + fresh.map(\.bpm)).suffix(3000)) }
        else { h.dayHr = Array((h.dayHr + fresh.map(\.bpm)).suffix(3000)) }

        if previous != .sleeping, next == .sleeping {
            h.openStart = now
        } else if previous == .sleeping, next != .sleeping, let start = h.openStart {
            h.sessions.append(SleepSession(
                start: start, wake: now, sleepHrP10: p10(h.sleepHr), daytimeHrP10: p10(h.dayHr), wakeReason: wakeReason
            ))
            h.sessions.removeAll { now.timeIntervalSince($0.start) > sleepWindowDays * 24 * 60 * 60 }
            h.openStart = nil
            h.sleepHr = []
            h.dayHr = []
        }
    }

    static func learned(_ h: SleepHistory, calendar: Calendar = .current) -> LearnedSleep {
        func minute(_ date: Date) -> Int {
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }
        func median(_ values: [Int]) -> Int? { values.isEmpty ? nil : values.sorted()[values.count / 2] }
        let resting = h.sessions.compactMap(\.sleepHrP10)
        let daytime = h.sessions.compactMap(\.daytimeHrP10)
        let genuineWakes = h.sessions.filter { ["hr_steps", "resume", "steps"].contains($0.wakeReason ?? "") }
            .map { minute($0.wake) }
        return LearnedSleep(
            nightStartMinute: h.sessions.count >= minSessions ? circularMean(h.sessions.map { minute($0.start) }) : nil,
            wakeMinute: genuineWakes.count >= minSessions ? circularMean(genuineWakes) : nil,
            restingHr: resting.count >= minSessions ? median(resting) : nil,
            daytimeHr: daytime.count >= minSessions ? median(daytime) : nil,
            sessions: h.sessions.count
        )
    }

    /// Sleep onset and wake as the watch recorded them in Health, over the last 28 days.
    struct HealthNight: Codable, Equatable {
        var startMinute: Int
        var wakeMinute: Int
        var nights: Int
    }

    /// Asleep periods merged across gaps under 90 minutes; each night's longest block of 3 hours or more; their mean
    /// onset and wake from 7 nights.
    static func healthNight(_ periods: [(start: Date, end: Date)], calendar: Calendar = .current) -> HealthNight? {
        var blocks: [(start: Date, end: Date)] = []
        for period in periods.sorted(by: { $0.start < $1.start }) {
            if let last = blocks.last, period.start.timeIntervalSince(last.end) < 90 * 60 {
                blocks[blocks.count - 1].end = max(last.end, period.end)
            } else {
                blocks.append(period)
            }
        }
        // a night runs from noon to noon
        let byNight = Dictionary(grouping: blocks.filter { $0.end.timeIntervalSince($0.start) >= 3 * 3600 }) {
            calendar.startOfDay(for: $0.start.addingTimeInterval(-12 * 3600))
        }
        let nights = byNight.values
            .compactMap { $0.max { $0.end.timeIntervalSince($0.start) < $1.end.timeIntervalSince($1.start) } }
        guard nights.count >= minSessions else { return nil }
        func minute(_ date: Date) -> Int {
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }
        guard let start = circularMean(nights.map { minute($0.start) }), let wake = circularMean(nights.map { minute($0.end) })
        else { return nil }
        return HealthNight(startMinute: start, wakeMinute: wake, nights: nights.count)
    }

    /// A learned time moves the configured one by at most the band; with `allowEarlier` off only later.
    static func clampToBand(_ learned: Int?, configured: Int, allowEarlier: Bool = true) -> Int {
        guard let learned else { return configured }
        let delta = ((learned - configured + 1440 + 720) % 1440) - 720
        let clamped = min(learnedBandMinutes, max(allowEarlier ? -learnedBandMinutes : 0, delta))
        return ((configured + clamped) % 1440 + 1440) % 1440
    }

    // MARK: - Meal times and the pre-meal target (MealTimeLearner)

    struct MealTimes: Codable, Equatable {
        var events: [Date] = []
    }

    struct MealMode: Equatable {
        var centreMinute: Int
        var events: Int
        var days: Int
    }

    static func record(_ m: inout MealTimes, at date: Date) {
        m.events.append(date)
        m.events.removeAll { date.timeIntervalSince($0) > 60 * 24 * 60 * 60 }
    }

    static func modes(_ m: MealTimes, calendar: Calendar = .current) -> [MealMode] {
        guard m.events.count >= 6 else { return [] }
        func distance(_ a: Int, _ b: Int) -> Int { min(abs(a - b), 1440 - abs(a - b)) }
        var points = m.events.map { date -> (minute: Int, day: Date) in
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return ((parts.hour ?? 0) * 60 + (parts.minute ?? 0), calendar.startOfDay(for: date))
        }
        var result: [MealMode] = []
        while points.count >= 6 {
            guard let best = points.max(by: { a, b in
                points.filter { distance($0.minute, a.minute) <= 45 }.count < points
                    .filter { distance($0.minute, b.minute) <= 45 }.count
            }) else { break }
            let cluster = points.enumerated().filter { distance($0.element.minute, best.minute) <= 45 }
            let days = Set(cluster.map(\.element.day)).count
            guard cluster.count >= 6, days >= 4, let centre = circularMean(cluster.map(\.element.minute)) else { break }
            result.append(MealMode(centreMinute: centre, events: cluster.count, days: days))
            let taken = Set(cluster.map(\.offset))
            points = points.enumerated().filter { !taken.contains($0.offset) }.map(\.element)
        }
        return result
    }

    /// The learned meal 45 to 60 minutes ahead, if any.
    static func preMeal(
        _ m: MealTimes,
        nowMinute: Int,
        leadMinutes: Int = 60,
        calendar: Calendar = .current
    ) -> (mode: MealMode, ahead: Int)? {
        let open = max(leadMinutes, 45 + 10)
        for mode in modes(m, calendar: calendar) {
            let ahead = ((mode.centreMinute - nowMinute) % 1440 + 1440) % 1440
            if (45 ... open).contains(ahead) { return (mode, ahead) }
        }
        return nil
    }

    static let preMealTarget = 72.0

    // MARK: - Post-exercise recovery

    struct Recovery: Codable, Equatable {
        var wasActive = false
        var exerciseStart: Date?
        var lastState: String?
        var until: Date?
        var target: Double?
        /// What V5's budget is multiplied by inside the window.
        var scale: Double?
    }

    static let recoveryStates: Set<String> = ["ACTIVE", "VIGOROUS_AEROBIC", "MODERATE_AEROBIC", "LIGHT_AEROBIC", "RESISTANCE"]

    /// Opens a window after ten minutes or more of exercise, sized by the kind of exercise; a rebound after a low
    /// closes it.
    static func updateRecovery(
        _ r: inout Recovery,
        state: String,
        now: Date,
        recentLow: Double,
        bg: Double,
        hours: Double = 2,
        baseTarget: Double = 144,
        baseScale: Double = 0.5,
        minMinutes: Int = 10
    ) {
        let active = recoveryStates.contains(state)
        if active, !r.wasActive {
            r.exerciseStart = now
        } else if !active, r.wasActive, let start = r.exerciseStart, now.timeIntervalSince(start) >= Double(minMinutes) * 60 {
            let (window, offset, scale): (Double, Double, Double) = switch r.lastState {
            case "VIGOROUS_AEROBIC": (1.25, 0, 0.8)
            case "RESISTANCE": (1.5, 10, 1.2)
            case "LIGHT_AEROBIC": (0.5, 0, 1.4)
            default: (1, 0, 1)
            }
            r.until = now.addingTimeInterval(hours * 3600 * window)
            r.target = baseTarget + offset
            r.scale = min(1, max(0.1, baseScale * scale))
        }
        if active { r.lastState = state }
        r.wasActive = active
        if recentLow < 100, bg > recentLow + 20, r.until.map({ now < $0 }) == true {
            r.until = nil
        }
    }

    // MARK: - Night mode and the post-rescue rebound scale (insulin down only)

    static let nightModeOffset = 27.0

    /// Boost's night mode: no SMB in the night window or while asleep, below target + 27 mg/dL. (Boost's options to
    /// lift it for COB or a low temp target are off by default and not ported.)
    static func nightModeBlocksSMB(inNight: Bool, bg: Double, target: Double, offset: Double = nightModeOffset) -> Bool {
        inNight && bg < target + offset
    }

    /// After a low under 75 in 45 minutes, no COB and under 170 mg/dL: 0.3 below 120, rising to 1 at 170.
    static func reboundScale(bg: Double) -> Double {
        bg < 120 ? 0.3 : bg < 170 ? 0.3 + 0.7 * (bg - 120) / 50 : 1
    }

    // MARK: - Insulin-need watch

    struct NeedDay: Equatable {
        var start: Date
        var tdd: Double
        /// The basal profile's 24-hour total that day, as recorded; nil before recording began.
        var scheduledBasal: Double?
    }

    /// A basal profile's 24-hour total.
    static func dailyBasal(_ entries: [(minutes: Int, rate: Double)]) -> Double? {
        let sorted = entries.sorted { $0.minutes < $1.minutes }
        guard !sorted.isEmpty else { return nil }
        return sorted.indices.map { i in
            let end = i + 1 < sorted.count ? sorted[i + 1].minutes : 1440
            return sorted[i].rate * Double(end - sorted[i].minutes) / 60
        }.reduce(0, +)
    }

    /// For the page.
    static func needText(_ status: NeedStatus) -> String {
        switch status {
        case .fewDays: String(localized: "Not enough days yet")
        case .profileChanged: String(localized: "Basal profile changed")
        case .within: String(localized: "Unchanged")
        case .above: String(localized: "Higher")
        case .below: String(localized: "Lower")
        }
    }

    enum NeedStatus: String, Codable { case fewDays, profileChanged, within, above, below }

    struct Need: Codable, Equatable {
        var status: NeedStatus
        var recentMean: Double?
        var baselineMean: Double?
        var percent: Double?
        var baselineDays: Int
    }

    static func percentile(_ xs: [Double], _ p: Double) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        let r = p / 100 * Double(s.count - 1)
        let lo = Int(r)
        return s[lo] + (s[min(lo + 1, s.count - 1)] - s[lo]) * (r - Double(lo))
    }

    /// The last 5 complete days' mean TDD against the 30 days before: a change beyond 1.5 day-to-day standard
    /// deviations. A change in the profile's basal over 15 % is reported as that instead.
    static func insulinNeed(_ days: [NeedDay]) -> Need {
        let sorted = days.sorted { $0.start < $1.start }
        guard sorted.count >= 5, let last = sorted.last?.start else { return Need(status: .fewDays, baselineDays: 0) }
        let day = 24.0 * 60 * 60
        let windowStart = last.addingTimeInterval(-4 * day)
        let baselineStart = windowStart.addingTimeInterval(-30 * day)
        let span = sorted.filter { $0.start >= baselineStart.addingTimeInterval(-day / 2) }
        let median = percentile(span.map(\.tdd).filter { $0 > 0 }, 50)
        let usable = span.filter { $0.tdd > 0 && $0.tdd >= 0.25 * median }
        let window = usable.filter { $0.start > windowStart.addingTimeInterval(-day / 2) }
        let baseline = usable.filter { $0.start <= windowStart.addingTimeInterval(-day / 2) }
        guard window.count >= 5, baseline.count >= 20 else { return Need(status: .fewDays, baselineDays: baseline.count) }
        let basals = baseline.compactMap(\.scheduledBasal).filter { $0 > 0 }
        if !basals.isEmpty {
            let reference = percentile(basals, 50)
            if span
                .contains(where: {
                    ($0.scheduledBasal ?? reference) > 0 && abs(($0.scheduledBasal ?? reference) - reference) > 0.15 * reference
                })
            {
                return Need(status: .profileChanged, baselineDays: baseline.count)
            }
        }
        let recent = window.map(\.tdd).reduce(0, +) / Double(window.count)
        let mean = baseline.map(\.tdd).reduce(0, +) / Double(baseline.count)
        let sd = sqrt(baseline.map { ($0.tdd - mean) * ($0.tdd - mean) }.reduce(0, +) / Double(baseline.count - 1))
        let status: NeedStatus = sd <= 0 ? .within : recent - mean > 1.5 * sd ? .above : mean - recent > 1.5 * sd ? .below :
            .within
        return Need(
            status: status,
            recentMean: recent,
            baselineMean: mean,
            percent: 100 * (recent - mean) / mean,
            baselineDays: baseline.count
        )
    }

    // MARK: - Activity load (DailyStepHistoryTracker)

    /// The share of a day's steps usually walked by each hour.
    static let diurnal = [
        0.00, 0.00, 0.00, 0.00, 0.00, 0.01, 0.03, 0.07, 0.13, 0.20, 0.28, 0.36,
        0.44, 0.52, 0.59, 0.66, 0.73, 0.80, 0.86, 0.91, 0.95, 0.98, 0.99, 1.00
    ]

    /// Median of the complete days before the last two, with at least seven.
    static func stepBaseline(_ daily: [Date: Int], today: Date, calendar: Calendar = .current) -> Int? {
        let cutoff = calendar.date(byAdding: .day, value: -2, to: calendar.startOfDay(for: today))!
        let values = daily.filter { $0.key < cutoff }.map(\.value).sorted()
        return values.count >= 7 ? values[values.count / 2] : nil
    }

    /// What Boost's activity-load ISF modifier would do, in percent (+ raises ISF after activity, − lowers it after
    /// inactivity), from yesterday and the day before against the baseline.
    static func activityLoad(yesterday: Int?, dayBefore: Int?, baseline: Int?) -> Double? {
        guard let baseline, baseline > 0, let yesterday else { return nil }
        let load = (Double(yesterday) + 0.5 * Double(dayBefore ?? baseline)) / 1.5
        let ratio = load / Double(baseline)
        return ratio >= 1
            ? 15 * min(1, max(0, (ratio - 1) / (2 - 1)))
            : -8 * min(1, max(0, (1 - ratio) / (1 - 0.4)))
    }

    /// Today so far against the steps usually walked by this hour.
    static func intradayLoad(stepsToday: Int, baseline: Int?, hour: Int) -> Double? {
        guard let baseline, baseline > 0 else { return nil }
        let expected = Double(baseline) * max(0.02, diurnal[min(23, max(0, hour))])
        return 15 * min(1, max(0, (Double(stepsToday) / expected - 1) / (2 - 1)))
    }

    // MARK: - One loop

    struct Shadow: Codable, Equatable {
        /// Boost's 4-feature hypo models (glucose and its deltas only): sustained and near lows within 90 minutes.
        var fourColumnSustained: Double?
        var fourColumnNear: Double?
        /// The target Boost would lower to before a learned meal.
        var preMealTarget: Double?
        var preMealMinutes: Int?
        /// The recovery target and window after exercise.
        var recoveryTarget: Double?
        var recoveryUntil: Date?
        /// What the activity-load ISF modifier would do, in percent.
        var activityLoadPercent: Double?
        var intradayLoadPercent: Double?
        /// Night mode or the rebound scale took the SMB down (with their switches on), or would have.
        var nightModeBlocked: Bool?
        var reboundScale: Double?
    }
}
