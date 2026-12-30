import Foundation
import LoopKit

/// What the watch recorded during a loan, kept for oref and sent to the phone until it acknowledges. Pump events follow
/// the phone's pump history rules (`WatchLoopInputs.store`). Called from the kit's queue and the file queue.
final class WatchLoanRecordStore {
    struct Contents: Codable {
        var epoch: Int64 = 0
        var pulseUnits: Double = 0.05
        var pumpEvents: [String: WatchLoanStoredPumpEvent] = [:]
        var glucose: [BloodGlucose] = []
        var carbs: [CarbsEntry] = []
        var acknowledgedGlucose: Set<String> = []
        var acknowledgedCarbs: Set<String> = []
        var tddHistory: [OrefInputs.TDDRow] = []
        /// `tddKey` of the rows the phone has; optional so records saved before it still load.
        var acknowledgedTDD: Set<String>? = nil
        var overrideChange: WatchLoanAdjustmentChange?
        var tempTargetChange: WatchLoanAdjustmentChange?
        /// Meals (ids and fpuIDs) and readings removed during the loan, on either side: hidden from the grant's
        /// snapshot too, and sent to the phone with every batch.
        var deletedCarbIDs: [String]?
        var deletedGlucoseDates: [Date]?
        /// Determinations the phone hasn't acknowledged yet.
        var determinations: [WatchLoanRecordBatch.DeterminationRecord]?
        /// Batches sent and not acknowledged yet; optional so records saved before it still load.
        var pending: [PendingBatch]? = nil
    }

    struct PendingBatch: Codable {
        let id: UUID
        let keys: [String]
        var sentAt: Date
    }

    /// Which batches go again. They keep their ID, so the phone stores a batch that arrives twice once.
    enum Resend {
        case none
        /// Unacknowledged for `resendAfter`.
        case stale
        case all
    }

    static let resendAfter: TimeInterval = 5 * 60
    /// Records per batch. WatchConnectivity refuses a payload over 64 KB, which one batch of a long loan would exceed.
    static let batchSize = 50
    /// A determination counts as this many records: one the watch couldn't upload carries its devicestatus, about 20 KB.
    static let determinationWeight = 30

    private let files: WatchLoanFiles
    private let lock = NSLock()
    private var contents: Contents

    init(files: WatchLoanFiles) {
        self.files = files
        contents = Contents()
    }

    /// Reads the saved records; on the file queue.
    func load() {
        do {
            let saved = try files.load(Contents.self, from: .records) ?? Contents()
            lock.withLock { contents = saved }
        } catch {
            WatchLogger.shared.error(.loop, "Watch records can't be read; starting empty", error: error)
        }
    }

    var snapshot: Contents { lock.withLock { contents } }

    /// A new loan starts with no records.
    func reset(epoch: Int64, pulseUnits: Double) throws {
        try mutate { $0 = Contents(epoch: epoch, pulseUnits: pulseUnits) }
    }

    private func mutate<T>(_ change: (inout Contents) -> T) throws -> T {
        try lock.withLock {
            var updated = contents
            let result = change(&updated)
            try files.save(updated, to: .records)
            contents = updated
            return result
        }
    }

    // MARK: - Pump events

    func storePumpEvents(_ events: [NewPumpEvent], replacePendingEvents: Bool, at now: Date) throws {
        try mutate { contents in
            WatchLoopInputs.store(
                events,
                into: &contents.pumpEvents,
                replacePendingEvents: replacePendingEvents,
                at: now,
                pulseUnits: contents.pulseUnits
            )
        }
    }

    /// Books the dose of a command whose outcome stayed unknown, tagged so it is never mistaken for the kit's record.
    func book(_ intent: WatchDoseIntent) throws {
        let raw = Data("trio-watch-intent-\(intent.id.uuidString)".utf8)
        let dose: DoseEntry
        switch intent.kind {
        case let .bolus(units, automatic):
            let value = Double(truncating: units as NSNumber)
            dose = DoseEntry(
                type: .bolus,
                startDate: intent.createdAt,
                endDate: intent.createdAt,
                value: value,
                unit: .units,
                doseId: nil,
                deliveredUnits: value,
                automatic: automatic
            )
        case let .tempBasal(rate, minutes):
            dose = DoseEntry(
                type: .tempBasal,
                startDate: intent.createdAt,
                endDate: intent.createdAt.addingTimeInterval(TimeInterval(minutes * 60)),
                value: Double(truncating: rate as NSNumber),
                unit: .unitsPerHour,
                doseId: nil,
                automatic: true
            )
        case .resume,
             .suspend:
            return
        }
        let event = NewPumpEvent(date: intent.createdAt, dose: dose, raw: raw, title: "Unconfirmed command booked as delivered")
        guard let key = event.dose?.syncIdentifier, let booked = event.dose else { return }
        try mutate { contents in
            contents.pumpEvents[key] = WatchLoanStoredPumpEvent(
                record: .init(date: event.date, raw: raw, title: event.title, dose: booked),
                storedAt: intent.createdAt,
                bookedIntent: true,
                acknowledged: false
            )
        }
    }

    /// Insulin the copy's records don't explain (the phone's doses since the copy), as a bolus in the watch's own
    /// history: IOB errs high, so dosing errs low. Acknowledged at once: the phone has the doses themselves.
    func bookUnexplained(_ units: Double, at date: Date) throws {
        let raw = Data("trio-watch-copy-check-\(Int(date.timeIntervalSince1970))".utf8)
        let dose = DoseEntry(
            type: .bolus, startDate: date, endDate: date, value: units, unit: .units,
            doseId: nil, deliveredUnits: units, automatic: true
        )
        let event = NewPumpEvent(date: date, dose: dose, raw: raw, title: "Insulin the copy doesn't explain")
        guard let key = event.dose?.syncIdentifier, let booked = event.dose else { return }
        try mutate { contents in
            contents.pumpEvents[key] = WatchLoanStoredPumpEvent(
                record: .init(date: date, raw: raw, title: event.title, dose: booked),
                storedAt: date,
                bookedIntent: false,
                acknowledged: true
            )
        }
    }

    /// Insulin the pump didn't give, with the carbs entered next to it: both or neither. The same `id` is stored once.
    func storeExternalInsulin(
        units: Decimal,
        at date: Date,
        id: UUID,
        carbs: CarbsEntry?,
        now: Date
    ) throws {
        let raw = Data("trio-watch-external-\(id.uuidString)".utf8)
        let dose = DoseEntry(
            type: .bolus,
            startDate: date,
            value: units.nearestDouble,
            unit: .units,
            doseId: nil,
            deliveredUnits: units.nearestDouble,
            automatic: false,
            manuallyEntered: true
        )
        let event = NewPumpEvent(date: date, dose: dose, raw: raw, title: "External insulin")
        guard let external = event.dose, let key = external.syncIdentifier else { throw WatchLoanHostError.notStored }
        try mutate { contents in
            guard contents.pumpEvents[key] == nil else { return }
            contents.pumpEvents[key] = WatchLoanStoredPumpEvent(
                record: .init(date: date, raw: raw, title: event.title, dose: external),
                storedAt: now,
                bookedIntent: false,
                acknowledged: false
            )
            if let carbs { contents.carbs.insert(carbs, at: 0) }
        }
    }

    /// Whether the kit recorded this command's dose.
    func kitRecorded(_ intent: WatchDoseIntent) -> Bool {
        lock.withLock {
            contents.pumpEvents.values
                .contains { !$0.bookedIntent && intent.matches($0.record.dose, pulseUnits: contents.pulseUnits) }
        }
    }

    // MARK: - Glucose, carbs, TDD, adjustments

    /// Keeps readings at least the phone's filter time after the newest one known. Returns the ones kept.
    /// Keeps each reading no known or stored one covers (`glucoseFilterTime`), older ones too: a backfill fills a gap.
    @discardableResult func storeGlucose(_ readings: [BloodGlucose], known: [Date]) throws -> [BloodGlucose] {
        try mutate { contents in
            var taken = known + contents.glucose.map(\.dateString)
            var kept: [BloodGlucose] = []
            for reading in readings.sorted(by: { $0.dateString < $1.dateString })
                where !taken
                .contains(where: { abs($0.timeIntervalSince(reading.dateString)) < WatchLoopPolicy.glucoseFilterTime })
            {
                kept.append(reading)
                taken.append(reading.dateString)
            }
            guard !kept.isEmpty else { return [] }
            contents.glucose = (contents.glucose + kept).sorted { $0.dateString > $1.dateString }
            return kept
        }
    }

    func storeCarbs(_ entry: CarbsEntry) throws {
        try mutate { $0.carbs.insert(entry, at: 0) }
    }

    /// Removes a meal; with `wholeMeal`, its carb equivalents too (an edit keeps them, the phone rebuilds its own).
    func deleteCarbs(_ entry: CarbsEntry, wholeMeal: Bool) throws {
        let ids = [entry.id, wholeMeal ? entry.fpuID : nil].compactMap { $0 }
        try mutate { contents in
            contents.carbs.removeAll { WatchLoanPhoneChanges.isDeleted($0, by: ids) }
            contents.deletedCarbIDs = Self.union(contents.deletedCarbIDs, ids)
        }
    }

    /// What the phone changed in its history. Its edited meals are stored as acknowledged: the phone has them.
    func apply(_ changes: WatchLoanPhoneChanges) throws {
        try mutate { contents in
            contents.carbs.removeAll { WatchLoanPhoneChanges.isDeleted($0, by: changes.deletedCarbIDs) }
            contents.glucose.removeAll { WatchLoanPhoneChanges.isDeleted($0, by: changes.deletedGlucoseDates) }
            contents.deletedCarbIDs = Self.union(contents.deletedCarbIDs, changes.deletedCarbIDs)
            contents.deletedGlucoseDates = Self.union(contents.deletedGlucoseDates, changes.deletedGlucoseDates)
            let known = Set(contents.carbs.compactMap(\.id))
            let new = changes.carbs.filter { !known.contains($0.id ?? "") }
            contents.carbs.insert(contentsOf: new, at: 0)
            contents.acknowledgedCarbs.formUnion(new.compactMap(\.id))
        }
    }

    /// A deletion can come back from the other side.
    private static func union<T: Hashable>(_ kept: [T]?, _ new: [T]) -> [T] {
        Array(Set(kept ?? []).union(new))
    }

    /// The grant's snapshot without what was deleted during the loan.
    func pruned(_ snapshot: WatchLoanSnapshot) -> WatchLoanSnapshot {
        let contents = self.snapshot
        var snapshot = snapshot
        snapshot.oref.carbs.removeAll { WatchLoanPhoneChanges.isDeleted($0, by: contents.deletedCarbIDs ?? []) }
        snapshot.oref.glucose.removeAll { WatchLoanPhoneChanges.isDeleted($0, by: contents.deletedGlucoseDates ?? []) }
        return snapshot
    }

    func storeDetermination(
        _ determination: Determination,
        enacted: Bool,
        boostLog: BoostCycleLog.Entry? = nil,
        deviceStatus: Data? = nil,
        nightscout: WatchLoanRecordBatch.NightscoutUpload? = nil
    ) throws {
        try mutate {
            $0
                .determinations = ($0.determinations ?? []) +
                [.init(
                    determination: determination,
                    enacted: enacted,
                    boostLog: boostLog,
                    deviceStatus: deviceStatus,
                    nightscout: nightscout
                )]
        }
    }

    /// Sent: the phone doesn't send it, and the batch no longer carries it.
    func markDeviceStatus(_ id: UUID, _ upload: WatchLoanRecordBatch.NightscoutUpload?) throws {
        try mutate {
            guard let index = $0.determinations?.firstIndex(where: { $0.determination.id == id }) else { return }
            $0.determinations?[index].nightscout = upload
            if upload == .sent { $0.determinations?[index].deviceStatus = nil }
        }
    }

    func storeTDD(_ row: OrefInputs.TDDRow) throws {
        try mutate { $0.tddHistory.append(row) }
    }

    static func tddKey(_ row: OrefInputs.TDDRow) -> String {
        "tdd:\(row.date.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) } ?? 0)"
    }

    func cancelOverride(at date: Date) throws {
        try mutate { $0.overrideChange = WatchLoanAdjustmentChange(id: UUID(), kind: .override, at: date) }
    }

    func startAdjustment(_ kind: WatchLoanAdjustmentChange.Kind, presetID: String, name: String, at date: Date) throws {
        let change = WatchLoanAdjustmentChange(id: UUID(), kind: kind, presetID: presetID, presetName: name, at: date)
        try mutate { contents in
            switch kind {
            case .override: contents.overrideChange = change
            case .tempTarget: contents.tempTargetChange = change
            }
        }
    }

    func startBoostRecovery(_ recovery: BoostRecoveryTarget) throws {
        try mutate {
            $0.tempTargetChange = WatchLoanAdjustmentChange(
                id: UUID(),
                kind: .tempTarget,
                presetName: BoostRecoveryTarget.name,
                at: recovery.start,
                recovery: .init(target: recovery.targetMgdl, minutes: recovery.minutes)
            )
        }
    }

    func cancelTempTarget(at date: Date) throws {
        try mutate { $0.tempTargetChange = WatchLoanAdjustmentChange(id: UUID(), kind: .tempTarget, at: date) }
    }

    // MARK: - For oref

    func loopRecords(bolusIncrement: Decimal) -> WatchLoopRecords {
        let contents = snapshot
        var records = WatchLoopRecords()
        records.pumpHistory = contents.pumpEvents.values
            .sorted { $0.record.date > $1.record.date }
            .flatMap {
                WatchLoopInputs.pumpHistoryEvents($0.record.newPumpEvent, storedAt: $0.storedAt, bolusIncrement: bolusIncrement)
            }
        records.glucose = contents.glucose
        records.carbs = contents.carbs
        records.tddHistory = contents.tddHistory
        records.overrideChange = contents.overrideChange
        records.tempTargetChange = contents.tempTargetChange
        return records
    }

    // MARK: - To the phone

    /// Everything not sent yet, oldest first: finalized doses, readings, carbs and TDD rows. The last batch goes even
    /// without records, for the running temp and the loop status. The running temp is shown, not stored.
    func nextBatches(epoch: Int64, now: Date, resend: Resend) throws -> [WatchLoanRecordBatch] {
        try mutate { contents in
            var pending = contents.pending ?? []
            var ids: [(id: UUID, keys: [String])] = []
            for index in pending.indices where resend == .all || (resend == .stale && Self.isStale(pending[index], at: now)) {
                pending[index].sentAt = now
                ids.append((pending[index].id, pending[index].keys))
            }
            let sent = Set(pending.flatMap(\.keys))
            let unsent = Self.unacknowledged(contents).filter { !sent.contains($0.key) }
                .sorted { $0.date < $1.date }
                .map(\.key)
            for keys in Self.chunks(unsent) {
                let id = UUID()
                ids.append((id, keys))
                if !keys.isEmpty { pending.append(PendingBatch(id: id, keys: keys, sentAt: now)) }
            }
            contents.pending = pending
            return ids.map { Self.batch($0.id, keys: Set($0.keys), of: contents, epoch: epoch, now: now) }
        }
    }

    /// Whether the phone has had time to acknowledge a batch and hasn't.
    func hasStaleBatch(at now: Date) -> Bool {
        (snapshot.pending ?? []).contains { Self.isStale($0, at: now) }
    }

    private static func isStale(_ batch: PendingBatch, at now: Date) -> Bool {
        now.timeIntervalSince(batch.sentAt) >= resendAfter
    }

    private static func unacknowledged(_ contents: Contents) -> [(key: String, date: Date)] {
        let records: [(key: String, date: Date)] = contents.pumpEvents
            .filter { !$0.value.acknowledged && !$0.value.record.dose.isMutable }
            .map { ($0.key, $0.value.record.date) }
            + contents.carbs.filter { !contents.acknowledgedCarbs.contains($0.id ?? "") }.map { (carbsKey($0), $0.createdAt) }
            + contents.glucose.filter { !contents.acknowledgedGlucose.contains($0.id) }.map { (glucoseKey($0), $0.dateString) }
            + contents.tddHistory.filter { !(contents.acknowledgedTDD ?? []).contains(tddKey($0)) }
            .map { (tddKey($0), $0.date ?? .distantPast) }
        let determinations: [(key: String, date: Date)] = (contents.determinations ?? []).compactMap { record in
            guard let key = determinationKey(record) else { return nil }
            return (key: key, date: record.determination.deliverAt ?? record.determination.timestamp ?? .distantPast)
        }
        return records + determinations
    }

    /// Unsent keys, oldest first, cut into batches that stay under the payload limit. At least one, empty if nothing is
    /// unsent, for the running temp and the loop status.
    private static func chunks(_ keys: [String]) -> [[String]] {
        var chunks: [[String]] = [[]]
        var filled = 0
        for key in keys {
            let weight = key.hasPrefix(determinationPrefix) ? determinationWeight : 1
            if filled + weight > batchSize {
                chunks.append([])
                filled = 0
            }
            chunks[chunks.count - 1].append(key)
            filled += weight
        }
        return chunks
    }

    private static func batch(
        _ id: UUID,
        keys: Set<String>,
        of contents: Contents,
        epoch: Int64,
        now: Date
    ) -> WatchLoanRecordBatch {
        var batch = WatchLoanRecordBatch(
            version: WatchLoanRecordBatch.currentVersion,
            batchID: id,
            epoch: epoch,
            sentAt: now,
            pumpEvents: contents.pumpEvents.filter { keys.contains($0.key) }.values.map(\.record).sorted { $0.date < $1.date },
            runningTemp: contents.pumpEvents.values.map(\.record.dose)
                .first { $0.isMutable && $0.type == .tempBasal && $0.endDate > now },
            carbs: contents.carbs.filter { keys.contains(carbsKey($0)) },
            deletedCarbIDs: contents.deletedCarbIDs ?? [],
            glucose: contents.glucose.filter { keys.contains(glucoseKey($0)) },
            adjustmentChanges: [contents.overrideChange, contents.tempTargetChange].compactMap { $0 },
            tddRows: contents.tddHistory.filter { keys.contains(tddKey($0)) }
        )
        batch.deletedGlucoseDates = contents.deletedGlucoseDates
        batch.determinations = (contents.determinations ?? []).filter { record in
            determinationKey(record).map { keys.contains($0) } ?? false
        }
        return batch
    }

    private static func carbsKey(_ entry: CarbsEntry) -> String { "carbs:\(entry.id ?? "")" }
    private static func glucoseKey(_ reading: BloodGlucose) -> String { "glucose:\(reading.id)" }
    private static let determinationPrefix = "determination:"
    private static func determinationKey(_ record: WatchLoanRecordBatch.DeterminationRecord) -> String? {
        record.determination.id.map { determinationPrefix + $0.uuidString }
    }

    func acknowledge(_ ack: WatchLoanRecordAck, now: Date) throws {
        try mutate { contents in
            guard let index = contents.pending?.firstIndex(where: { $0.id == ack.batchID }),
                  let batch = contents.pending?.remove(at: index) else { return }
            for key in batch.keys {
                if key.hasPrefix("carbs:") {
                    contents.acknowledgedCarbs.insert(String(key.dropFirst(6)))
                } else if key.hasPrefix("glucose:") {
                    contents.acknowledgedGlucose.insert(String(key.dropFirst(8)))
                } else if key.hasPrefix("tdd:") {
                    contents.acknowledgedTDD = (contents.acknowledgedTDD ?? []).union([key])
                } else if key.hasPrefix("determination:") {
                    let id = UUID(uuidString: String(key.dropFirst(14)))
                    contents.determinations?.removeAll { $0.determination.id == id }
                } else {
                    contents.pumpEvents[key]?.acknowledged = true
                }
            }
            // acknowledged records older than the retention window are only needed by the phone now
            let cutoff = now.addingTimeInterval(-WatchLoopPolicy.recordsRetention)
            contents.pumpEvents = contents.pumpEvents.filter { !$0.value.acknowledged || $0.value.record.date > cutoff }
            contents.glucose.removeAll { contents.acknowledgedGlucose.contains($0.id) && $0.dateString <= cutoff }
            contents.carbs.removeAll { contents.acknowledgedCarbs.contains($0.id ?? "") && $0.createdAt <= cutoff }
            contents.tddHistory.removeAll { ($0.date ?? .distantPast) <= cutoff }
            let keptTDD = Set(contents.tddHistory.map(Self.tddKey))
            contents.acknowledgedTDD = contents.acknowledgedTDD?.intersection(keptTDD)
        }
    }
}
