import Combine
import Foundation
import HealthKit
import NocturneSDK
import Swinject
import UIKit

/// Uploads heart rate, steps and sleep from Apple Health to Nocturne, with an API token (`noc_…`).
protocol NocturneManager: AnyObject {
    var isConnected: Bool { get }
    var url: String? { get }
    @MainActor func connect(url: String, token: String) async throws
    func disconnect()
    @MainActor func upload(force: Bool) async
}

enum NocturneError: LocalizedError {
    case missingScopes([String])
    case http(Int)

    var errorDescription: String? {
        switch self {
        case let .http(status):
            String(localized: "Nocturne answered with HTTP \(status). Check the URL and the token.")
        case let .missingScopes(scopes):
            String(localized: "The token is missing these permissions: \(scopes.joined(separator: ", "))")
        }
    }
}

final class BaseNocturneManager: NocturneManager, Injectable {
    @Injected() private var keychain: Keychain!
    @Injected() private var apsManager: APSManager!
    @Injected() private var healthStore: HKHealthStore!

    private enum Key {
        static let url = "NocturneManager.url"
        static let token = "NocturneManager.token"
        static let heartRateAnchor = "NocturneManager.heartRateAnchor"
        static let sleepSent = "NocturneManager.sleepSent"
        static let stepsSentUntil = "NocturneManager.stepsSentUntil"
        static let sleepSentUntil = "NocturneManager.sleepSentUntil"
    }

    /// With `syncIdentifier`, the server's dedup key; never change it.
    private static let dataSource = "trio"
    private static let uploadInterval: TimeInterval = 15 * 60
    /// How far back the first upload, and any catch-up after a pause, reaches.
    private static let backfill: TimeInterval = 90 * 86400
    private static let requiredScopes = ["heartrate.readwrite", "stepcount.readwrite", "sleep.readwrite"]
    static let readTypes: Set<HKObjectType> = [
        HKQuantityType(.heartRate), HKQuantityType(.stepCount), HKCategoryType(.sleepAnalysis)
    ]

    @MainActor private var uploading = false
    @MainActor private var lastUpload = Date.distantPast
    private var subscriptions = Set<AnyCancellable>()

    init(resolver: Resolver) {
        injectServices(resolver)
        apsManager.lastLoopDateSubject
            .sink { [weak self] _ in Task { await self?.upload(force: false) } }
            .store(in: &subscriptions)
    }

    var url: String? { keychain.getValue(String.self, forKey: Key.url) }
    var isConnected: Bool { configuration != nil }

    private var configuration: NocturneSDKAPIConfiguration? {
        guard let url, let token = keychain.getValue(String.self, forKey: Key.token) else { return nil }
        return Self.configuration(url: url, token: token)
    }

    private static func configuration(url: String, token: String) -> NocturneSDKAPIConfiguration {
        NocturneSDKAPIConfiguration(basePath: url, customHeaders: ["Authorization": "Bearer \(token)"])
    }

    @MainActor func connect(url: String, token: String) async throws {
        let url = url.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let granted: [String]
        do {
            granted = try await MyPermissionsAPI
                .myPermissionsGetMyPermissions(apiConfiguration: Self.configuration(url: url, token: token)).scopes ?? []
        } catch let ErrorResponse.error(status, _, _, underlying) {
            throw status > 0 ? NocturneError.http(status) : underlying
        }
        if !granted.contains("*"), !granted.contains("health.readwrite") {
            let missing = Self.requiredScopes.filter { !granted.contains($0) }
            guard missing.isEmpty else { throw NocturneError.missingScopes(missing) }
        }
        _ = try? await healthStore.requestAuthorization(toShare: [], read: Self.readTypes)
        disconnect()
        keychain.setValue(url, forKey: Key.url)
        keychain.setValue(token, forKey: Key.token)
        Task { await upload(force: true) }
    }

    func disconnect() {
        keychain.removeObject(forKey: Key.url)
        keychain.removeObject(forKey: Key.token)
        for key in [Key.heartRateAnchor, Key.sleepSent, Key.stepsSentUntil, Key.sleepSentUntil] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    @MainActor func upload(force: Bool) async {
        guard !uploading, force || Date().timeIntervalSince(lastUpload) >= Self.uploadInterval,
              UIApplication.shared.isProtectedDataAvailable, let configuration else { return }
        uploading = true
        defer { uploading = false }
        lastUpload = Date()
        do {
            try await uploadHeartRates(configuration)
            try await uploadSteps(configuration)
            try await uploadSleep(configuration)
        } catch {
            warning(.healthKit, "Nocturne upload failed", error: error)
        }
    }

    // MARK: - Heart rate

    /// New samples since the saved anchor, so readings the watch syncs late are still sent. The first run goes back 90 days,
    /// in batches that each move the anchor, so an interrupted backfill resumes.
    private func uploadHeartRates(_ configuration: NocturneSDKAPIConfiguration) async throws {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let predicate = HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-Self.backfill), end: nil)
        var anchor = UserDefaults.standard.data(forKey: Key.heartRateAnchor)
            .flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: $0) }
        while true {
            let result = try await HKAnchoredObjectQueryDescriptor(
                predicates: [.quantitySample(type: HKQuantityType(.heartRate), predicate: predicate)],
                anchor: anchor,
                limit: 1000
            ).result(for: healthStore)
            let records = result.addedSamples.map {
                UpsertHeartRateRequest(
                    timestamp: $0.startDate,
                    utcOffset: Self.utcOffset($0.startDate),
                    bpm: Int($0.quantity.doubleValue(for: bpm).rounded()),
                    accuracy: 0,
                    device: $0.device?.name ?? $0.sourceRevision.source.name,
                    app: "Trio",
                    dataSource: Self.dataSource,
                    syncIdentifier: $0.uuid.uuidString
                )
            }
            if !records.isEmpty {
                _ = try await HeartRateAPI.heartRateCreateHeartRates(
                    upsertHeartRateRequest: records,
                    apiConfiguration: configuration
                )
                debug(.healthKit, "Nocturne: \(records.count) heart rates uploaded")
            }
            anchor = result.newAnchor
            let data = try NSKeyedArchiver.archivedData(withRootObject: result.newAnchor, requiringSecureCoding: true)
            UserDefaults.standard.set(data, forKey: Key.heartRateAnchor)
            if result.addedSamples.count + result.deletedObjects.count < 1000 { return }
        }
    }

    // MARK: - Steps

    /// 5-minute sums from 24 hours before the last one sent (at most 90 days back), which Health takes from the watch or
    /// the phone without counting both. The server replaces a bucket it already has, so late steps update it.
    private func uploadSteps(_ configuration: NocturneSDKAPIConfiguration) async throws {
        let now = Date()
        let sentUntil = UserDefaults.standard.object(forKey: Key.stepsSentUntil) as? Date ?? .distantPast
        let from = max(now.addingTimeInterval(-Self.backfill), sentUntil.addingTimeInterval(-86400))
        let start = Date(timeIntervalSince1970: (from.timeIntervalSince1970 / 300).rounded(.down) * 300)
        let collection = try await HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(
                type: HKQuantityType(.stepCount),
                predicate: HKQuery.predicateForSamples(withStart: start, end: now)
            ),
            options: .cumulativeSum,
            anchorDate: start,
            intervalComponents: DateComponents(minute: 5)
        ).result(for: healthStore)
        var records: [UpsertStepCountRequest] = []
        collection.enumerateStatistics(from: start, to: now) { statistics, _ in
            guard let steps = statistics.sumQuantity()?.doubleValue(for: .count()), steps >= 1 else { return }
            records.append(UpsertStepCountRequest(
                timestamp: statistics.startDate,
                utcOffset: Self.utcOffset(statistics.startDate),
                metric: Int(steps.rounded()),
                source: 0,
                app: "Trio",
                dataSource: Self.dataSource,
                syncIdentifier: "steps-\(Int(statistics.startDate.timeIntervalSince1970))"
            ))
        }
        for chunk in records.chunks(ofCount: 1000) {
            _ = try await StepCountAPI.stepCountCreateStepCounts(upsertStepCountRequest: chunk, apiConfiguration: configuration)
            UserDefaults.standard.set(chunk.last?.timestamp, forKey: Key.stepsSentUntil)
        }
        UserDefaults.standard.set(now, forKey: Key.stepsSentUntil)
    }

    // MARK: - Sleep

    struct SleepPiece {
        let start: Date
        let end: Date
        let stage: SleepStageType
        let source: String
    }

    /// Sessions that began from 36 hours before the last upload (at most 90 days back), read from 12 hours earlier so
    /// each is whole. Sent again only when one changed.
    private func uploadSleep(_ configuration: NocturneSDKAPIConfiguration) async throws {
        let now = Date()
        let sentUntil = UserDefaults.standard.object(forKey: Key.sleepSentUntil) as? Date ?? .distantPast
        let since = max(now.addingTimeInterval(-Self.backfill), sentUntil.addingTimeInterval(-36 * 3600))
        let samples = try await HKSampleQueryDescriptor(
            predicates: [.categorySample(
                type: HKCategoryType(.sleepAnalysis),
                predicate: HKQuery.predicateForSamples(withStart: since.addingTimeInterval(-12 * 3600), end: now)
            )],
            sortDescriptors: []
        ).result(for: healthStore)
        let pieces = samples.compactMap { sample in
            Self.stage(sample.value).map {
                SleepPiece(
                    start: sample.startDate,
                    end: sample.endDate,
                    stage: $0,
                    source: sample.sourceRevision.source.bundleIdentifier
                )
            }
        }
        let sessions = Self.sleepSessions(pieces, since: since).sorted { ($0.startMills ?? 0) < ($1.startMills ?? 0) }
        let sent = sessions.map { "\($0.originalId ?? "")/\($0.endMills ?? 0)/\($0.stages?.count ?? 0)" }.joined(separator: ",")
        if !sessions.isEmpty, sent != UserDefaults.standard.string(forKey: Key.sleepSent) {
            for chunk in sessions.chunks(ofCount: 100) {
                _ = try await SleepAPI.sleepCreateSessionsBulk(sleepSession: chunk, apiConfiguration: configuration)
            }
            UserDefaults.standard.set(sent, forKey: Key.sleepSent)
            debug(.healthKit, "Nocturne: \(sessions.count) sleep sessions uploaded")
        }
        UserDefaults.standard.set(now, forKey: Key.sleepSentUntil)
    }

    /// In bed is left out: the iPhone's sleep schedule writes it beside the watch's stages.
    static func stage(_ value: Int) -> SleepStageType? {
        switch HKCategoryValueSleepAnalysis(rawValue: value) {
        case .asleepUnspecified: .asleep
        case .asleepCore: .light
        case .asleepDeep: .deep
        case .asleepREM: .rem
        case .awake: .awake
        default: nil
        }
    }

    /// Per night (noon to noon), only one source, so two apps aren't counted twice: one with stages, else the most
    /// sleep; its pieces joined across gaps under an hour. The main sleep is keyed by its night, so a late piece or another source
    /// replaces it; naps are keyed by their start.
    static func sleepSessions(_ pieces: [SleepPiece], since: Date, calendar: Calendar = .current) -> [SleepSession] {
        let nights = Dictionary(grouping: pieces) { calendar.startOfDay(for: $0.start.addingTimeInterval(12 * 3600)) }
        return nights.flatMap { day, night -> [SleepSession] in
            // A source with stages beats one that only writes "asleep", however long.
            let staged: Set<SleepStageType> = [.light, .deep, .rem]
            let rankBySource = Dictionary(grouping: night, by: \.source)
                .mapValues { pieces in (staged: pieces.contains { staged.contains($0.stage) } ? 1 : 0, asleep: asleep(pieces)) }
                .filter { $0.value.asleep > 0 }
            guard let source = rankBySource.max(by: { $0.value < $1.value })?.key else { return [] }
            var blocks: [[SleepPiece]] = []
            for piece in night.filter({ $0.source == source }).sorted(by: { $0.start < $1.start }) {
                if let end = blocks.last?.map(\.end).max(), piece.start.timeIntervalSince(end) < 3600 {
                    blocks[blocks.count - 1].append(piece)
                } else {
                    blocks.append([piece])
                }
            }
            let main = blocks.max { asleep($0) < asleep($1) }?.first?.start
            let date = calendar.dateComponents([.year, .month, .day], from: day)
            let nightID = String(format: "trio-night-%04d-%02d-%02d", date.year ?? 0, date.month ?? 0, date.day ?? 0)
            return blocks.filter { $0[0].start >= since }.map { block in
                let isMain = block[0].start == main
                let napID = "trio-\(Int(block[0].start.timeIntervalSince1970))"
                return session(block, isMainSleep: isMain, originalId: isMain ? nightID : napID)
            }
        }
    }

    private static func asleep(_ pieces: [SleepPiece]) -> TimeInterval {
        pieces.filter { $0.stage != .awake }.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
    }

    private static func session(_ pieces: [SleepPiece], isMainSleep: Bool, originalId: String) -> SleepSession {
        let start = pieces[0].start
        let end = pieces.map(\.end).max() ?? start
        func ms(_ stages: Set<SleepStageType>) -> Int64 {
            Int64(pieces.filter { stages.contains($0.stage) }.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) } * 1000)
        }
        return SleepSession(
            startTime: start,
            endTime: end,
            startMills: Int64(start.timeIntervalSince1970 * 1000),
            endMills: Int64(end.timeIntervalSince1970 * 1000),
            timezone: TimeZone.current.identifier,
            type: end.timeIntervalSince(start) >= 3 * 3600 ? .overnight : .nap,
            detectionMethod: .device,
            isMainSleep: isMainSleep,
            durationMs: Int64(end.timeIntervalSince(start) * 1000),
            totalSleepMs: ms([.asleep, .light, .deep, .rem]),
            totalAwakeMs: ms([.awake]),
            deepSleepMs: ms([.deep]),
            lightSleepMs: ms([.light]),
            remSleepMs: ms([.rem]),
            source: .apple,
            sourceDevice: pieces[0].source,
            sourceApp: "Trio",
            originalId: originalId,
            stages: pieces.enumerated().map {
                SleepStageInterval(startTime: $1.start, endTime: $1.end, stage: $1.stage, ordinal: $0)
            }
        )
    }

    private static func utcOffset(_ date: Date) -> Int { TimeZone.current.secondsFromGMT(for: date) / 60 }
}
