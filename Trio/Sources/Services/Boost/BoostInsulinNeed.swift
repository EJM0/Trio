import CoreData
import Foundation
import UserNotifications

/// Boost's insulin-need watch: once a day, the last 5 complete days' mean daily insulin against the 30 days before. A
/// change beyond 1.5 day-to-day standard deviations sends a notification, at most every 14 days per direction. A change
/// in the basal profile's 24-hour total over 15 % in the span is reported as that instead, as the totals then follow it.
enum BoostInsulinNeed {
    struct Day: Equatable {
        var start: Date
        var tdd: Double
        /// The basal profile's 24-hour total that day, as recorded; nil before recording began.
        var profileBasal: Double?
    }

    enum Status: String, Codable { case fewDays, profileChanged, within, above, below }

    struct Result: Codable, Equatable {
        var status: Status
        var recentMean: Double?
        var baselineMean: Double?
        var percent: Double?
        var baselineDays: Int
    }

    /// A basal profile's 24-hour total.
    static func dailyBasal(_ entries: [BasalProfileEntry]) -> Double? {
        let sorted = entries.sorted { $0.minutes < $1.minutes }
        guard !sorted.isEmpty else { return nil }
        return sorted.indices.map { i in
            let end = i + 1 < sorted.count ? sorted[i + 1].minutes : 1440
            return (sorted[i].rate as NSDecimalNumber).doubleValue * Double(end - sorted[i].minutes) / 60
        }.reduce(0, +)
    }

    static func percentile(_ xs: [Double], _ p: Double) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        let r = p / 100 * Double(s.count - 1)
        let lo = Int(r)
        return s[lo] + (s[min(lo + 1, s.count - 1)] - s[lo]) * (r - Double(lo))
    }

    static func evaluate(_ days: [Day]) -> Result {
        let sorted = days.sorted { $0.start < $1.start }
        guard sorted.count >= 5, let last = sorted.last?.start else { return Result(status: .fewDays, baselineDays: 0) }
        let day = 24.0 * 60 * 60
        let windowStart = last.addingTimeInterval(-4 * day)
        let baselineStart = windowStart.addingTimeInterval(-30 * day)
        let span = sorted.filter { $0.start >= baselineStart.addingTimeInterval(-day / 2) }
        // a day with a fraction of the usual insulin is missing data, not a change of need
        let median = percentile(span.map(\.tdd).filter { $0 > 0 }, 50)
        let usable = span.filter { $0.tdd > 0 && $0.tdd >= 0.25 * median }
        let window = usable.filter { $0.start > windowStart.addingTimeInterval(-day / 2) }
        let baseline = usable.filter { $0.start <= windowStart.addingTimeInterval(-day / 2) }
        guard window.count >= 5, baseline.count >= 20 else { return Result(status: .fewDays, baselineDays: baseline.count) }
        let basals = baseline.compactMap(\.profileBasal).filter { $0 > 0 }
        if !basals.isEmpty {
            let reference = percentile(basals, 50)
            if span.contains(where: { abs(($0.profileBasal ?? reference) - reference) > 0.15 * reference }) {
                return Result(status: .profileChanged, baselineDays: baseline.count)
            }
        }
        let recent = window.map(\.tdd).reduce(0, +) / Double(window.count)
        let mean = baseline.map(\.tdd).reduce(0, +) / Double(baseline.count)
        let sd = sqrt(baseline.map { ($0.tdd - mean) * ($0.tdd - mean) }.reduce(0, +) / Double(baseline.count - 1))
        let status: Status = sd <= 0 ? .within : recent - mean > 1.5 * sd ? .above : mean - recent > 1.5 * sd ? .below : .within
        return Result(
            status: status,
            recentMean: recent,
            baselineMean: mean,
            percent: 100 * (recent - mean) / mean,
            baselineDays: baseline.count
        )
    }

    // MARK: - The daily check

    private static let profileBasalKey = "Boost.insulinNeed.profileBasal"
    private static let checkedKey = "Boost.insulinNeed.checkedDay"
    private static let noticeKey = "Boost.insulinNeed.notices"
    static let resultKey = "Boost.insulinNeed.result"

    /// From the loop. Records today's profile basal total, then checks once a day.
    static func check(now: Date, basalProfile: [BasalProfileEntry]?) async {
        let defaults = UserDefaults.standard
        let today = Calendar.current.startOfDay(for: now)
        var recorded = defaults.dictionary(forKey: profileBasalKey) as? [String: Double] ?? [:]
        let key = String(Int(today.timeIntervalSince1970))
        if let total = basalProfile.flatMap(dailyBasal), recorded[key] == nil {
            recorded[key] = total
            recorded = recorded.filter { (Double($0.key) ?? 0) > today.timeIntervalSince1970 - 40 * 86400 }
            defaults.set(recorded, forKey: profileBasalKey)
        }
        guard defaults.double(forKey: checkedKey) < today.timeIntervalSince1970 else { return }
        defaults.set(today.timeIntervalSince1970, forKey: checkedKey)
        guard var days = try? await storedDays(from: today.addingTimeInterval(-36 * 86400), before: today) else { return }
        for i in days.indices {
            days[i].profileBasal = recorded[String(Int(days[i].start.timeIntervalSince1970))]
        }
        let result = evaluate(days)
        defaults.set(try? JSONEncoder().encode(result), forKey: resultKey)
        debug(
            .algorithm,
            "Boost insulin-need watch: \(result.status.rawValue), \(result.percent.map { String(format: "%+.0f %%", $0) } ?? "-")"
        )
        guard result.status == .above || result.status == .below, let percent = result.percent else { return }
        var notices = defaults.dictionary(forKey: noticeKey) as? [String: Double] ?? [:]
        if let last = notices[result.status.rawValue], now.timeIntervalSince1970 - last < 14 * 86400 { return }
        notices[result.status.rawValue] = now.timeIntervalSince1970
        defaults.set(notices, forKey: noticeKey)
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Boost insulin need")
        content.body = String(
            format: String(
                localized: "Your daily insulin over the last 5 days is %+.0f %% against the month before (%.1f U vs %.1f U)."
            ),
            percent, result.recentMean ?? 0, result.baselineMean ?? 0
        )
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "BoostInsulinNeed.\(result.status.rawValue)", content: content, trigger: nil)
        )
    }

    /// The median of the stored daily totals of the complete days since `start`; nil with fewer than 3 days.
    static func medianDailyTDD(since start: Date, now: Date = Date()) async -> Double? {
        let today = Calendar.current.startOfDay(for: now)
        guard let days = try? await storedDays(from: Calendar.current.startOfDay(for: start), before: today),
              days.count >= 3
        else { return nil }
        return percentile(days.map(\.tdd), 50)
    }

    private static func storedDays(from start: Date, before today: Date) async throws -> [Day] {
        let context = CoreDataStack.shared.newTaskContext()
        return try await context.perform {
            let request = NSFetchRequest<TDDStored>(entityName: "TDDStored")
            request.predicate = NSPredicate(format: "date >= %@ AND date < %@", start as NSDate, today as NSDate)
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            // the day's last row holds its total
            var byDay: [Date: Day] = [:]
            for row in try context.fetch(request) {
                guard let date = row.date, let total = row.total?.doubleValue else { continue }
                let day = Calendar.current.startOfDay(for: date)
                byDay[day] = Day(start: day, tdd: total)
            }
            return byDay.values.sorted { $0.start < $1.start }
        }
    }
}
