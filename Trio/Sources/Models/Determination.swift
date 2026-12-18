import Foundation

struct Determination: JSON, Equatable {
    let id: UUID?
    var reason: String
    var units: Decimal?
    var insulinReq: Decimal?
    var eventualBG: Int?
    let sensitivityRatio: Decimal?
    var rate: Decimal?
    var duration: Decimal?
    let iob: Decimal?
    let cob: Decimal?
    var predictions: Predictions?
    var deliverAt: Date?
    let carbsReq: Decimal?
    let temp: TempType?
    var bg: Decimal?
    let reservoir: Decimal?
    var isf: Decimal?
    var timestamp: Date?

    /// `tdd` (Total Daily Dose) is included so it can be part of the
    /// enacted and suggested devicestatus data that gets uploaded to Nightscout.
    var tdd: Decimal?

    var current_target: Decimal?
    var minDelta: Decimal?
    var expectedDelta: Decimal?
    var minGuardBG: Decimal?
    var minPredBG: Decimal?
    var threshold: Decimal?
    let carbRatio: Decimal?
    let received: Bool?

    /// Remaining COB per 5 min forecast step; display-only,
    /// not part of CodingKeys so the serialized JSON is unchanged.
    var cobProjection: [Decimal]? = nil

    /// What the Boost V1 engine computed that the V6 seam reads; nil outside Boost active mode.
    /// Not part of CodingKeys, so the serialized JSON is unchanged.
    var boostV1: BoostV1Telemetry? = nil

    /// The Boost record of this cycle, set only on the copy uploaded to Nightscout (`suggested.boost`,
    /// `enacted.boost`, as AAPS writes it). Nil elsewhere, and a nil optional is left out of the JSON.
    var boost: BoostRecord? = nil
}

struct Predictions: JSON, Equatable {
    let iob: [Int]?
    let zt: [Int]?
    let cob: [Int]?
    let uam: [Int]?
}

extension Determination {
    private enum CodingKeys: String, CodingKey {
        case id
        case reason
        case units
        case insulinReq
        case eventualBG
        case sensitivityRatio
        case rate
        case duration
        case iob = "IOB"
        case cob = "COB"
        case predictions = "predBGs"
        case deliverAt
        case carbsReq
        case temp
        case bg
        case reservoir
        case timestamp
        case isf = "ISF"
        case current_target
        case tdd = "TDD"
        case minDelta
        case expectedDelta
        case minGuardBG
        case minPredBG
        case threshold
        case carbRatio = "CR"
        case received
    }
}

extension Predictions {
    private enum CodingKeys: String, CodingKey {
        case iob = "IOB"
        case zt = "ZT"
        case cob = "COB"
        case uam = "UAM"
    }
}

protocol DeterminationObserver {
    func determinationDidUpdate(_ determination: Determination)
}

extension Determination {
    var reasonParts: [String] { DeterminationReason.parts(reason) }

    var reasonConclusion: String { DeterminationReason.conclusion(reason) }
}

/// The reason as the loop popup shows it: oref's values as pills, its conclusion, and Boost's part (from `boostV5[`)
/// as its own pills and text.
enum DeterminationReason {
    static let boostStart = "boostV5["

    /// oref's values before the first "; ". Boost's V1 engine ends its dosing-ISF note with ";" and no space.
    static func parts(_ reason: String) -> [String] {
        (reason.components(separatedBy: "; ").first ?? "")
            .components(separatedBy: ", ")
            .flatMap { $0.components(separatedBy: ";") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map(shortened)
    }

    /// The parts without those the loop popup's Boost rows already show (ISF, dosing ISF, IOB and COB).
    static func withoutBoostRows(_ parts: [String]) -> [String] {
        parts.filter { part in !["ISF: ", "Dosing ISF: ", "IOB: ", "COB: "].contains { part.hasPrefix($0) } }
    }

    /// Boost names its dosing ISF in a sentence ("Dosing sensitivity: 58.5 using lowest predicted BG").
    static func shortened(_ part: String) -> String {
        let prefix = "Dosing sensitivity: "
        guard part.hasPrefix(prefix), let value = part.dropFirst(prefix.count).split(separator: " ").first else { return part }
        return "Dosing ISF: \(value)"
    }

    /// oref's conclusion: after the first "; ", up to Boost's part.
    static func conclusion(_ reason: String) -> String {
        let rest = reason.components(separatedBy: "; ").dropFirst().joined(separator: "; ")
        let oref = rest.range(of: boostStart).map { String(rest[..<$0.lowerBound]) } ?? rest
        return oref.trimmingCharacters(in: .whitespaces)
    }

    /// Boost's part of the reason, nil without one.
    static func boost(_ reason: String) -> String? {
        reason.range(of: boostStart).map { String(reason[$0.lowerBound...]).trimmingCharacters(in: .whitespaces) }
    }

    /// Boost's state as short pills.
    static func boostTags(_ reason: String) -> [String] {
        guard let boost = boost(reason) else { return [] }
        func groups(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: boost, range: NSRange(boost.startIndex..., in: boost))
            else { return nil }
            return (1 ..< match.numberOfRanges).map { i in
                Range(match.range(at: i), in: boost).map { String(boost[$0]) } ?? ""
            }
        }
        func percent(_ text: String) -> String {
            Double(text).map { "\(Int(($0 * 100).rounded())) %" } ?? text
        }
        var tags: [String] = []
        if let v5 = groups(#"boostV5\[(\w+)\]: state=(\w+) score=([0-9.]+) wouldSMB=([0-9.]+)U"#) {
            // Only the first says Boost: the colour marks the rest as Boost's.
            tags.append("Boost: \(v5[0])")
            tags.append("V5: \(v5[1]) \(v5[2])")
            tags.append(v5[0] == "active" ? "V5 SMB: \(v5[3]) U" : "V5 would: \(v5[3]) U")
        }
        if let ml = groups(#"ml\(hypo=([0-9.]+|n/a) meal=([0-9.]+|n/a)\)((?: (?:exercise|postEx|asleep))*)"#) {
            tags.append("Hypo: \(percent(ml[0]))")
            tags.append("Meal: \(percent(ml[1]))")
            for (word, tag) in [("exercise", "Exercise"), ("postEx", "After exercise"), ("asleep", "Asleep")]
                where ml[2].contains(word)
            {
                tags.append(tag)
            }
        }
        for (marker, tag) in [
            ("nightMode(SMB suppressed)", "Night mode: no SMB"),
            ("calibration(SMB blocked", "After fingerstick: no SMB"),
            ("V6 suppressed (SLEEPING)", "V6: asleep"),
            ("Boost inactive: night", "V6: night"),
            ("Boost inactive: morning", "V6: lie-in"),
            ("V6 suppressed (cumulative", "V6: 60-min cap"),
            ("V6 suppressed (SMB off", "V6: SMB off"),
            ("non-meal-capped", "V6: capped (no meal)"),
            ("post-rescue-capped", "V6: capped (after low)"),
            ("withheld (still in", "SMB interval")
        ] where boost.contains(marker) {
            tags.append(tag)
        }
        return tags
    }
}
