import Foundation

/// Which configured glucose alarms fire or retract for a reading or a determination, given the
/// alarms already firing. `GlucoseAlertCoordinator` issues and retracts the alerts it returns.
enum GlucoseAlarmEvaluation {
    enum Action: Equatable {
        case fire(GlucoseAlert, valueMgDL: Decimal)
        case retract(GlucoseAlert)
    }

    /// 5 mg/dL recovery margin before we retract a fired alert. Prevents flap
    /// at the threshold boundary.
    static let recoveryMarginMgDL: Decimal = 5

    /// Readings older than this are considered stale and won't drive new
    /// alarms — matches `APSManager`'s loop-input freshness gate (12 min,
    /// allowing for one missed CGM transmission on a 5-min schedule).
    /// Without this gate, force-quitting the app and reopening it after a
    /// CGM blackout could fire an alarm based on a 19-min-old reading.
    static let readingFreshnessWindow: TimeInterval = 12 * 60

    /// Pure breach predicate. Low family (low/urgentLow/forecastedLow) breaches
    /// when the value is at or below threshold; high breaches at or above.
    /// `carbsRequired` is determination-driven and evaluated separately.
    static func breached(type: GlucoseAlertType, latestMgDL: Decimal, thresholdMgDL: Decimal) -> Bool {
        switch type {
        case .forecastedLow,
             .low,
             .urgentLow:
            return latestMgDL <= thresholdMgDL
        case .high:
            return latestMgDL >= thresholdMgDL
        case .carbsRequired,
             .fallingFast,
             .risingFast:
            return false
        }
    }

    /// Pure retract predicate. A fired low-family alert retracts once the value
    /// recovers to threshold + margin; a high alert once it falls to
    /// threshold - margin.
    static func shouldRetract(
        type: GlucoseAlertType,
        latestMgDL: Decimal,
        thresholdMgDL: Decimal,
        recoveryMarginMgDL: Decimal = recoveryMarginMgDL
    ) -> Bool {
        switch type {
        case .forecastedLow,
             .low,
             .urgentLow:
            return latestMgDL >= thresholdMgDL + recoveryMarginMgDL
        case .high:
            return latestMgDL <= thresholdMgDL - recoveryMarginMgDL
        case .carbsRequired,
             .fallingFast,
             .risingFast:
            return false
        }
    }

    /// Window the rate is measured over, ending at the latest reading.
    static let rateWindow: TimeInterval = 15 * 60
    /// Shortest span the rate is computed over. Rejects single-reading jumps.
    static let minimumRateSpan: TimeInterval = 10 * 60
    /// 5 mg/dL per 5 minutes recovery margin before a fired rate alert retracts.
    static let rateRecoveryMarginMgDLPer5Minutes: Decimal = 5

    /// Glucose rate of change in mg/dL per 5 minutes (negative = falling) between the
    /// newest reading and the oldest one within `rateWindow` of it. Nil with
    /// fewer than 3 readings, a span under `minimumRateSpan`, or when the
    /// latest reading no longer moves in the rate's direction. `readings` is
    /// newest first.
    static func rateMgDLPer5Minutes(readings: [(date: Date, glucose: Decimal)]) -> Decimal? {
        guard let newest = readings.first else { return nil }
        let windowed = readings.filter { newest.date.timeIntervalSince($0.date) <= rateWindow }
        guard windowed.count >= 3, let oldest = windowed.last else { return nil }
        let span = newest.date.timeIntervalSince(oldest.date)
        guard span >= minimumRateSpan else { return nil }
        let rate = (newest.glucose - oldest.glucose) / Decimal(span / (5 * 60))
        let latestDelta = windowed[0].glucose - windowed[1].glucose
        guard rate != 0, latestDelta != 0, (rate > 0) == (latestDelta > 0) else { return nil }
        return rate
    }

    /// Falling Fast breaches at or below -threshold while glucose is at or
    /// below its limit, Rising Fast at or above threshold while glucose is at
    /// or above its limit. Level-driven types never breach here.
    static func rateBreached(
        type: GlucoseAlertType,
        rateMgDLPer5Minutes: Decimal?,
        thresholdMgDLPer5Minutes: Decimal,
        latestMgDL: Decimal,
        glucoseLimitMgDL: Decimal?
    ) -> Bool {
        guard let rateMgDLPer5Minutes else { return false }
        switch type {
        case .fallingFast:
            return rateMgDLPer5Minutes <= -thresholdMgDLPer5Minutes && latestMgDL <= (glucoseLimitMgDL ?? latestMgDL)
        case .risingFast:
            return rateMgDLPer5Minutes >= thresholdMgDLPer5Minutes && latestMgDL >= (glucoseLimitMgDL ?? latestMgDL)
        default: return false
        }
    }

    /// Retracts once the rate slows by the margin, or can no longer be
    /// computed.
    static func rateShouldRetract(
        type: GlucoseAlertType,
        rateMgDLPer5Minutes: Decimal?,
        thresholdMgDLPer5Minutes: Decimal
    ) -> Bool {
        guard let rateMgDLPer5Minutes else { return true }
        switch type {
        case .fallingFast: return rateMgDLPer5Minutes > -thresholdMgDLPer5Minutes + rateRecoveryMarginMgDLPer5Minutes
        case .risingFast: return rateMgDLPer5Minutes < thresholdMgDLPer5Minutes - rateRecoveryMarginMgDLPer5Minutes
        default: return false
        }
    }

    /// Urgent low, low, high, Falling Fast and Rising Fast alarms for the latest reading. Updates `firing`.
    static func evaluateReading(
        latestMgDL: Decimal,
        rateMgDLPer5Minutes: Decimal?,
        alarms: [GlucoseAlert],
        configuration: GlucoseAlertConfiguration,
        firing: inout Set<UUID>,
        now: Date,
        timeZone: TimeZone
    ) -> [Action] {
        var actions: [Action] = []
        // Iterate in type priority order so we can suppress lesser low-family
        // alarms when a more severe one is firing (urgent low > low). Without
        // this, glucose=60 with both urgent-low (54) AND low (70) configured
        // would surface two in-app alerts for the same low event. Falling
        // Fast is likewise suppressed while either low alarm is firing, and
        // Rising Fast while High is.
        let sorted = alarms.sorted { $0.type.priority < $1.type.priority }
        var urgentLowFiring = false
        var lowFiring = false
        var highFiring = false
        for alarm in sorted where alarm.type.isReadingDriven {
            if alarm.type == .low, urgentLowFiring {
                retractIfFiring(alarm, firing: &firing, actions: &actions)
                continue
            }
            if alarm.type == .fallingFast, urgentLowFiring || lowFiring {
                retractIfFiring(alarm, firing: &firing, actions: &actions)
                continue
            }
            if alarm.type == .risingFast, highFiring {
                retractIfFiring(alarm, firing: &firing, actions: &actions)
                continue
            }
            if isEligible(alarm, at: now, configuration: configuration, timeZone: timeZone) {
                if alarm.type.isRateDriven {
                    if rateBreached(
                        type: alarm.type,
                        rateMgDLPer5Minutes: rateMgDLPer5Minutes,
                        thresholdMgDLPer5Minutes: alarm.thresholdMgDL,
                        latestMgDL: latestMgDL,
                        glucoseLimitMgDL: alarm.glucoseLimitMgDL
                    ) {
                        fireIfNeeded(alarm, valueMgDL: latestMgDL, firing: &firing, actions: &actions)
                    } else if rateShouldRetract(
                        type: alarm.type,
                        rateMgDLPer5Minutes: rateMgDLPer5Minutes,
                        thresholdMgDLPer5Minutes: alarm.thresholdMgDL
                    ) {
                        retractIfFiring(alarm, firing: &firing, actions: &actions)
                    }
                } else if breached(type: alarm.type, latestMgDL: latestMgDL, thresholdMgDL: alarm.thresholdMgDL) {
                    fireIfNeeded(alarm, valueMgDL: latestMgDL, firing: &firing, actions: &actions)
                } else if shouldRetract(type: alarm.type, latestMgDL: latestMgDL, thresholdMgDL: alarm.thresholdMgDL) {
                    retractIfFiring(alarm, firing: &firing, actions: &actions)
                }
            } else {
                retractIfFiring(alarm, firing: &firing, actions: &actions)
            }
            if alarm.type == .urgentLow, firing.contains(alarm.id) {
                urgentLowFiring = true
            }
            if alarm.type == .low, firing.contains(alarm.id) {
                lowFiring = true
            }
            if alarm.type == .high, firing.contains(alarm.id) {
                highFiring = true
            }
        }
        return actions
    }

    /// Forecasted-low alarms for a determination's forecast. Updates `firing`.
    static func evaluateForecast(
        _ determination: Determination,
        alarms: [GlucoseAlert],
        configuration: GlucoseAlertConfiguration,
        firing: inout Set<UUID>,
        now: Date,
        timeZone: TimeZone
    ) -> [Action] {
        var actions: [Action] = []
        // Suppress forecasted-low if any urgent-low or low alarm is already
        // firing — the forecast came true (or worse), no point preempting
        // it with a second alert.
        let lowFamilyFiring = alarms.contains { alarm in
            (alarm.type == .urgentLow || alarm.type == .low) && firing.contains(alarm.id)
        }
        let forecast = ForecastedGlucoseEvaluator.evaluate(determination: determination)

        for alarm in alarms where alarm.type == .forecastedLow {
            guard !lowFamilyFiring,
                  isEligible(alarm, at: now, configuration: configuration, timeZone: timeZone),
                  let forecast
            else {
                retractIfFiring(alarm, firing: &firing, actions: &actions)
                continue
            }
            if forecast.predictedGlucose <= alarm.thresholdMgDL {
                fireIfNeeded(alarm, valueMgDL: forecast.predictedGlucose, firing: &firing, actions: &actions)
            } else if shouldRetract(type: alarm.type, latestMgDL: forecast.predictedGlucose, thresholdMgDL: alarm.thresholdMgDL) {
                retractIfFiring(alarm, firing: &firing, actions: &actions)
            }
        }
        return actions
    }

    /// Carbs-required alarms for a determination's `carbsReq` (grams; the threshold is stored in
    /// `thresholdMgDL`). Updates `firing`.
    static func evaluateCarbsRequired(
        _ carbsRequired: Decimal?,
        alarms: [GlucoseAlert],
        configuration: GlucoseAlertConfiguration,
        firing: inout Set<UUID>,
        now: Date,
        timeZone: TimeZone
    ) -> [Action] {
        var actions: [Action] = []
        for alarm in alarms where alarm.type == .carbsRequired {
            guard isEligible(alarm, at: now, configuration: configuration, timeZone: timeZone),
                  let carbsRequired, carbsRequired >= alarm.thresholdMgDL
            else {
                retractIfFiring(alarm, firing: &firing, actions: &actions)
                continue
            }
            fireIfNeeded(alarm, valueMgDL: carbsRequired, firing: &firing, actions: &actions)
        }
        return actions
    }

    /// Enabled (urgent low always is), not snoozed, and inside its day or night window.
    static func isEligible(
        _ alarm: GlucoseAlert,
        at date: Date,
        configuration: GlucoseAlertConfiguration,
        timeZone: TimeZone
    ) -> Bool {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        guard alarm.shouldEvaluate else { return false }
        if let until = alarm.snoozedUntil, until > date { return false }
        switch alarm.activeOption {
        case .always: return true
        case .day: return !configuration.isNight(at: date, calendar: calendar)
        case .night: return configuration.isNight(at: date, calendar: calendar)
        }
    }

    private static func fireIfNeeded(
        _ alarm: GlucoseAlert,
        valueMgDL: Decimal,
        firing: inout Set<UUID>,
        actions: inout [Action]
    ) {
        guard firing.insert(alarm.id).inserted else { return }
        actions.append(.fire(alarm, valueMgDL: valueMgDL))
    }

    private static func retractIfFiring(_ alarm: GlucoseAlert, firing: inout Set<UUID>, actions: inout [Action]) {
        guard firing.remove(alarm.id) != nil else { return }
        actions.append(.retract(alarm))
    }
}
