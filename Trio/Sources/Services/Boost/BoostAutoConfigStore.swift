import CoreData
import Foundation
import UserNotifications

/// Keeps Boost's auto-configuration current from Trio's own history: derived and applied from 14 days first, then
/// every 7 days re-derived from 28 and moved by Boost's rules (`BoostAutoConfig.redrive`). With too little history it
/// tries again a day later. Each change is kept in the history and sent as a notification.
actor BoostAutoConfigStore {
    static let shared = BoostAutoConfigStore()

    private static let key = "BoostShadow.autoConfig.operative"
    private static let suggestionKey = "BoostShadow.autoConfig.suggestion"
    private static let checkedKey = "BoostShadow.autoConfig.checkedAt"
    private static let floorKey = "BoostShadow.autoConfig.composedFloor"

    @BoostStored(key) private(set) var operative: BoostAutoConfig.Operative? = nil

    /// The latest derivation, before Boost's rules moved the operative values towards it.
    @BoostStored(suggestionKey) private(set) var suggestion: BoostAutoConfig.Suggestion? = nil

    /// Composed floor's gate: time below 63 under 2 % and below 70 under 3.5 % over 14 days, checked daily.
    private var floorGate: (checkedAt: Date, allowed: Bool)?

    /// The values V5 runs with, re-derived first when it's due.
    func current(now: Date) async -> BoostAutoConfig.Operative? {
        let checkedAt = UserDefaults.standard.object(forKey: Self.checkedKey) as? Date
        let due = operative.map { now.timeIntervalSince($0.updatedAt) >= BoostAutoConfig.interval }
            ?? checkedAt.map { now.timeIntervalSince($0) >= 24 * 60 * 60 } ?? true
        if due { await derive(now: now) }
        return operative
    }

    @discardableResult func derive(now: Date) async -> BoostAutoConfig.Operative? {
        UserDefaults.standard.set(now, forKey: Self.checkedKey)
        let days = operative == nil ? BoostAutoConfig.firstLookbackDays : BoostAutoConfig.lookbackDays
        do {
            let history = try await Self.history(days: days, now: now)
            let tranche = await trancheDerivation(now: now)
            guard let derived = BoostAutoConfig.compute(history, now: now, lookbackDays: days, tranche: tranche) else {
                info(
                    .algorithm,
                    "Boost auto-config: \(history.days) days with a TDD, \(history.readings) readings, not enough yet"
                )
                return operative
            }
            suggestion = derived
            var next = operative ?? BoostAutoConfig.Operative(derived)
            let changes: [String]
            if operative == nil {
                changes = ["Set from \(days) days: "] + derived.rationale
            } else {
                changes = BoostAutoConfig.redrive(&next, with: derived)
            }
            let stamp = now.formatted(date: .abbreviated, time: .shortened)
            next.history = Array((next.history + changes.map { "\(stamp): \($0)" }).suffix(60))
            operative = next
            info(
                .algorithm,
                "Boost auto-config from \(days) days: " + (changes.isEmpty ? "no change" : changes.joined(separator: "; "))
            )
            if !changes.isEmpty { notify(changes) }
        } catch {
            warning(.algorithm, "Boost auto-config: reading the history failed", error: error)
        }
        return operative
    }

    func composedFloorAllowed(now: Date) async -> Bool {
        if let gate = floorGate, now.timeIntervalSince(gate.checkedAt) < 24 * 60 * 60 { return gate.allowed }
        let allowed: Bool
        do {
            let readings = try await Self.readings(since: now.addingTimeInterval(-14 * 24 * 60 * 60))
            let count = Double(max(readings.count, 1))
            allowed = readings.count >= BoostAutoConfig.minReadings
                && 100 * Double(readings.filter { $0.glucose < 63 }.count) / count < 2
                && 100 * Double(readings.filter { $0.glucose < 70 }.count) / count < 3.5
        } catch {
            allowed = false
        }
        floorGate = (now, allowed)
        UserDefaults.standard.set(allowed, forKey: Self.floorKey)
        return allowed
    }

    private static let needKey = "BoostShadow.insulinNeed"
    private static let needNoticeKey = "BoostShadow.insulinNeedNotice"

    /// Boost's insulin-need watch, from the last 35 complete days: shown on the Boost page, a notice when the daily
    /// dose has moved, at most every 14 days per direction. It never doses.
    private(set) var need = UserDefaults.standard.data(forKey: needKey)
        .flatMap { try? JSONDecoder().decode(BoostAdaptive.Need.self, from: $0) }
    private var needCheckedDay: Date?

    private static let profileBasalKey = "BoostShadow.profileDailyBasal"

    /// `profileDailyBasal`: today's basal profile total. Kept per day, so a later change of the profile shows.
    func checkInsulinNeed(now: Date, profileDailyBasal: Double?) async {
        let today = Calendar.current.startOfDay(for: now)
        var recorded = UserDefaults.standard.dictionary(forKey: Self.profileBasalKey) as? [String: Double] ?? [:]
        let key = String(Int(today.timeIntervalSince1970))
        if let profileDailyBasal, recorded[key] == nil {
            recorded[key] = profileDailyBasal
            recorded = recorded.filter { (Double($0.key) ?? 0) > today.timeIntervalSince1970 - 40 * 24 * 3600 }
            UserDefaults.standard.set(recorded, forKey: Self.profileBasalKey)
        }
        guard needCheckedDay != today else { return }
        needCheckedDay = today
        guard var days = try? await Self.needDays(before: today) else { return }
        for i in days.indices {
            days[i].scheduledBasal = recorded[String(Int(days[i].start.timeIntervalSince1970))]
        }
        let result = BoostAdaptive.insulinNeed(days)
        need = result
        UserDefaults.standard.set(try? JSONEncoder().encode(result), forKey: Self.needKey)
        guard result.status == .above || result.status == .below, let percent = result.percent else { return }
        var notices = UserDefaults.standard.dictionary(forKey: Self.needNoticeKey) as? [String: Date] ?? [:]
        if let last = notices[result.status.rawValue], now.timeIntervalSince(last) < 14 * 24 * 60 * 60 { return }
        notices[result.status.rawValue] = now
        UserDefaults.standard.set(notices, forKey: Self.needNoticeKey)
        let line = String(
            format: "Your daily insulin over the last 5 days is %+.0f %% against the month before (%.1f U vs %.1f U).",
            percent, result.recentMean ?? 0, result.baselineMean ?? 0
        )
        info(.algorithm, "Boost insulin-need watch: \(result.status.rawValue), " + line)
        notify([line])
    }

    private static func needDays(before today: Date) async throws -> [BoostAdaptive.NeedDay] {
        let start = today.addingTimeInterval(-36 * 24 * 60 * 60)
        let context = CoreDataStack.shared.newTaskContext()
        return try await context.perform {
            let request = NSFetchRequest<TDDStored>(entityName: "TDDStored")
            request.predicate = NSPredicate(format: "date >= %@ AND date < %@", start as NSDate, today as NSDate)
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            var byDay: [Date: BoostAdaptive.NeedDay] = [:]
            for row in try context.fetch(request) {
                guard let date = row.date, let total = row.total?.doubleValue else { continue }
                let day = Calendar.current.startOfDay(for: date)
                byDay[day] = BoostAdaptive.NeedDay(start: day, tdd: total)
            }
            return byDay.values.sorted { $0.start < $1.start }
        }
    }

    private func notify(_ changes: [String]) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Boost auto-config")
        content.body = changes.joined(separator: "\n")
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "BoostAutoConfig.\(UUID().uuidString)", content: content, trigger: nil)
        )
    }

    /// Boost's tranche threshold from the confirm episodes of the last 45 days in the Boost log.
    private func trancheDerivation(now: Date) async -> BoostAutoConfig.Tranche.Derivation? {
        let start = now.addingTimeInterval(-Double(BoostAutoConfig.Tranche.lookbackDays) * 24 * 60 * 60)
        let cycles = await BoostShadow.shared.entries(limit: BoostAutoConfig.Tranche.lookbackDays * 288)
            .filter { $0.date >= start && $0.v5 != nil }
            .map { (date: $0.date, confirmed: $0.v5?.state == .confirmed) }
        let confirms = BoostAutoConfig.Tranche.confirmOnsets(cycles)
        guard !confirms.isEmpty, let readings = try? await Self.readings(since: start) else { return nil }
        let episodes = BoostAutoConfig.Tranche.episodes(
            confirms: confirms,
            glucose: readings.map { (date: $0.date, glucose: Double($0.glucose)) }
        )
        return BoostAutoConfig.Tranche.derive(episodes)
    }

    private static func readings(since start: Date) async throws -> [(date: Date, glucose: Int)] {
        let context = CoreDataStack.shared.newTaskContext()
        return try await context.perform {
            let request = NSFetchRequest<GlucoseStored>(entityName: "GlucoseStored")
            request.predicate = NSPredicate(format: "date >= %@ AND isManual == NO", start as NSDate)
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            return try context.fetch(request).compactMap { row in
                row.date.map { (date: $0, glucose: Int(row.glucose)) }
            }.filter { $0.glucose > 0 }
        }
    }

    private static func history(days: Int, now: Date) async throws -> BoostAutoConfig.History {
        let start = now.addingTimeInterval(-Double(days) * 24 * 60 * 60)
        let readings = try await readings(since: start).map(\.glucose)
        let context = CoreDataStack.shared.newTaskContext()
        return try await context.perform {
            let boluses = NSFetchRequest<BolusStored>(entityName: "BolusStored")
            boluses.predicate = NSPredicate(format: "pumpEvent.timestamp >= %@", start as NSDate)
            let doses = try context.fetch(boluses).compactMap { bolus -> (Double, Bool)? in
                guard let amount = bolus.amount?.doubleValue, amount > 0 else { return nil }
                return (amount, bolus.isSMB)
            }

            // the newest row of each day holds that day's total
            let tdd = NSFetchRequest<TDDStored>(entityName: "TDDStored")
            tdd.predicate = NSPredicate(format: "date >= %@", start as NSDate)
            tdd.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            var byDay: [Date: Double] = [:]
            for row in try context.fetch(tdd) {
                guard let date = row.date, let total = row.total?.doubleValue else { continue }
                byDay[Calendar.current.startOfDay(for: date)] = total
            }
            let totals = byDay.values.filter { $0 > 0 }

            let count = Double(max(readings.count, 1))
            return BoostAutoConfig.History(
                days: totals.count,
                readings: readings.count,
                tddMedian: BoostAutoConfig.percentile(Array(totals), 50),
                manualBoluses: doses.filter { !$0.1 }.map(\.0),
                smbs: doses.filter(\.1).map(\.0),
                below70: 100 * Double(readings.filter { $0 < 70 }.count) / count,
                below54: 100 * Double(readings.filter { $0 < 54 }.count) / count
            )
        }
    }
}
