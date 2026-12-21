import Foundation

/// A Trio on Watch loop as a Nightscout devicestatus, shaped like the phone's (`NightscoutStatus`).
struct WatchNightscoutStatus: Encodable {
    struct OpenAPS: Encodable {
        let iob: IobResult?
        let suggested: Determination
        let enacted: Determination?
        let version: String
        let dosingMode: String
    }

    struct Pump: Encodable {
        struct Status: Encodable {
            let status: String
            let bolusing: Bool
            let suspended: Bool
            let timestamp: Date
        }

        let clock: Date
        let reservoir: Decimal?
        let status: Status
    }

    struct Uploader: Encodable {
        let battery: Int
    }

    let device = "Trio"
    /// The loop's time; Nightscout would stamp a status the phone sends later with its arrival.
    let created_at: Date
    let openaps: OpenAPS
    let pump: Pump
    let uploader: Uploader?

    /// `enacted` when the pump confirmed the loop's commands; `reservoir` nil when the pump doesn't report it.
    static func encoded(
        _ determination: Determination,
        enacted: Bool,
        iob: IobResult?,
        dosingMode: DosingMode,
        units: GlucoseUnits,
        preferences: Preferences,
        reservoir: Decimal?,
        suspended: Bool,
        bolusing: Bool,
        battery: Float?,
        now: Date
    ) throws -> Data {
        let mmol = units == .mmolL
        var base = determination
        if mmol {
            base.reason = NightscoutReason.mmolL(base.reason)
            base.current_target = base.current_target?.asMmolL
            base.minGuardBG = base.minGuardBG?.asMmolL
            base.minPredBG = base.minPredBG?.asMmolL
            base.threshold = base.threshold?.asMmolL
        }
        var suggested = BoostRecord.withSummary(base, delivered: false, mmol: mmol) ?? base
        suggested.timestamp = suggested.deliverAt
        suggested.boost = BoostRecord.forUpload(suggested, enacted: false, preferences: preferences, now: now)

        var enactedCopy: Determination?
        if enacted, dosingMode.automation != .off {
            var copy = BoostRecord.withSummary(base, delivered: true, mmol: mmol) ?? base
            copy.received = true
            copy.timestamp = now
            copy.boost = BoostRecord.forUpload(copy, enacted: true, preferences: preferences, now: now)
            if suggested.boost?.settings != nil { copy.boost?.settings = nil }
            enactedCopy = copy
        }
        // the phone may be the one that sends it; either way it goes out once
        BoostRecord.settingsSent([suggested.boost, enactedCopy?.boost], now: now)

        let status = WatchNightscoutStatus(
            created_at: now,
            openaps: OpenAPS(
                iob: iob,
                suggested: suggested,
                enacted: enactedCopy,
                version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown",
                dosingMode: dosingMode.rawValue
            ),
            pump: Pump(
                clock: now,
                reservoir: reservoir,
                status: Pump.Status(
                    status: suspended ? "suspended" : (bolusing ? "bolusing" : "normal"),
                    bolusing: bolusing,
                    suspended: suspended,
                    timestamp: now
                )
            ),
            uploader: battery.flatMap { $0 < 0 ? nil : Uploader(battery: Int($0 * 100)) }
        )
        return try JSONCoding.encoder.encode(status)
    }
}
