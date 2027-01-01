import Combine
import Foundation
import LoopKit

/// Persists a flat list of `[DeviceAlertSeverityConfig]` to `UserDefaults`.
/// Multiple configs per severity tier are allowed — each with its own
/// `activeOption` so users can vary behavior between day and night.
///
/// Seeds three default configs (one per tier, all `activeOption: .always`)
/// on first launch so every severity has a baseline that always matches.
/// The baseline is only required while a tier lacks a day or a night variant:
/// with both present it can be deleted and is not seeded again.
final class DeviceAlertsStore: ObservableObject {
    static let shared = DeviceAlertsStore()

    @Published var configs: [DeviceAlertSeverityConfig]
    /// Per-tier snooze expirations keyed by `DeviceAlertSeverity.rawValue`.
    @Published var tierSnoozes: [String: Date]
    /// Alarm concepts the user has silenced individually, keyed by
    /// `Alert.CatalogConcept.persistenceKey`. A silenced concept still raises its
    /// notification — only the tone and the critical-audio fallback are dropped.
    @Published var silencedConcepts: Set<String>

    private let defaults: UserDefaults
    private let configsKey: String
    private let snoozesKey: String
    private let silencedConceptsKey: String

    private var subscriptions = Set<AnyCancellable>()

    init(
        defaults: UserDefaults = .standard,
        configsKey: String = "trio.deviceAlertSeverityConfigs.v1",
        snoozesKey: String = "trio.deviceAlertTierSnoozes.v1",
        silencedConceptsKey: String = "trio.deviceAlertSilencedConcepts.v1"
    ) {
        self.defaults = defaults
        self.configsKey = configsKey
        self.snoozesKey = snoozesKey
        self.silencedConceptsKey = silencedConceptsKey
        let loaded = Self.decode([DeviceAlertSeverityConfig].self, from: defaults, key: configsKey) ?? []
        configs = Self.normalized(loaded)
        let snoozes = Self.decode([String: Date].self, from: defaults, key: snoozesKey) ?? [:]
        tierSnoozes = snoozes.filter { $0.value > Date() }
        silencedConcepts = Self.decode(Set<String>.self, from: defaults, key: silencedConceptsKey) ?? []
        bind()
    }

    // MARK: - Per-tier snooze

    func snoozeTier(_ tier: DeviceAlertSeverity, until: Date) {
        if until > Date() {
            tierSnoozes[tier.rawValue] = until
        } else {
            tierSnoozes.removeValue(forKey: tier.rawValue)
        }
    }

    func isTierSnoozed(_ tier: DeviceAlertSeverity, at date: Date) -> Bool {
        guard let until = tierSnoozes[tier.rawValue] else { return false }
        return until > date
    }

    private func bind() {
        $configs
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] value in self?.encode(value, to: self?.configsKey ?? "") }
            .store(in: &subscriptions)
        $tierSnoozes
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] value in self?.encode(value, to: self?.snoozesKey ?? "") }
            .store(in: &subscriptions)
        $silencedConcepts
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] value in self?.encode(value, to: self?.silencedConceptsKey ?? "") }
            .store(in: &subscriptions)
    }

    // MARK: - Per-concept silencing

    func isSilenced(_ concept: LoopKit.Alert.CatalogConcept) -> Bool {
        silencedConcepts.contains(concept.persistenceKey)
    }

    func setSilenced(_ silenced: Bool, for concept: LoopKit.Alert.CatalogConcept) {
        if silenced {
            silencedConcepts.insert(concept.persistenceKey)
        } else {
            silencedConcepts.remove(concept.persistenceKey)
        }
    }

    // MARK: - Lookup

    /// Find the active config for a severity at the given moment. Considers
    /// only enabled variants; picks the one whose `activeOption` matches the
    /// current day/night window, falling back to the `.always` baseline.
    /// Returns nil if every variant in this severity is disabled, or if the
    /// current window's variant is disabled and the tier has no `.always`
    /// baseline — caller should drop the alarm in that case (user explicitly
    /// opted out).
    func config(
        for severity: DeviceAlertSeverity,
        at _: Date,
        isNight: Bool
    ) -> DeviceAlertSeverityConfig? {
        // Critical configs are always considered enabled — the editor hides
        // the Enabled toggle on this tier, but legacy stored data may still
        // carry `isEnabled = false` from a prior install. Honoring that
        // flag here would silence the alarm despite the UI no longer
        // exposing a way to re-enable it.
        let matching = configs.filter { config in
            guard config.severity == severity else { return false }
            return severity == .critical || config.isEnabled
        }
        let windowMatch = matching.first { config in
            switch config.activeOption {
            case .always: return false // .always is the fallback, prefer specific match
            case .day: return !isNight
            case .night: return isNight
            }
        }
        if let windowMatch { return windowMatch }
        if let baseline = matching.first(where: { $0.activeOption == .always }) { return baseline }
        // Day and night variants without a baseline: the current window's
        // variant is disabled, so don't borrow the other window's.
        let hasBaseline = configs.contains { $0.severity == severity && $0.activeOption == .always }
        if !hasBaseline, Self.coversDayAndNight(severity, in: configs) { return nil }
        return matching.first
    }

    /// All configs in a single severity tier, sorted by `activeOption`
    /// (Day & Night, Day only, Night only).
    func configs(in severity: DeviceAlertSeverity) -> [DeviceAlertSeverityConfig] {
        configs.filter { $0.severity == severity }
    }

    // MARK: - Mutators

    func add(_ config: DeviceAlertSeverityConfig) {
        configs = Self.normalized(configs + [config])
    }

    func update(_ config: DeviceAlertSeverityConfig) {
        guard let index = configs.firstIndex(where: { $0.id == config.id }) else { return }
        var updated = configs
        updated[index] = config
        configs = Self.normalized(updated)
    }

    func remove(_ config: DeviceAlertSeverityConfig) {
        guard canDelete(config) else { return }
        configs = Self.normalized(configs.filter { $0.id != config.id })
    }

    /// The last `.always` config of a severity can only go when day and night
    /// variants cover the whole day without it. Those can be freely removed —
    /// the baseline comes back as soon as one of them is missing.
    func canDelete(_ config: DeviceAlertSeverityConfig) -> Bool {
        guard config.activeOption == .always else { return true }
        let alwaysCount = configs.filter { $0.severity == config.severity && $0.activeOption == .always }.count
        return alwaysCount > 1 || Self.coversDayAndNight(config.severity, in: configs)
    }

    // MARK: - Baseline

    private static func coversDayAndNight(
        _ severity: DeviceAlertSeverity,
        in list: [DeviceAlertSeverityConfig]
    ) -> Bool {
        let options = list.filter { $0.severity == severity }.map(\.activeOption)
        return options.contains(.day) && options.contains(.night)
    }

    /// Sorts the list and adds a default `.always` config to every severity
    /// that would otherwise have no variant for part of the day.
    private static func normalized(_ list: [DeviceAlertSeverityConfig]) -> [DeviceAlertSeverityConfig] {
        var result = list
        for severity in DeviceAlertSeverity.allCases
            where !result.contains(where: { $0.severity == severity && $0.activeOption == .always })
            && !coversDayAndNight(severity, in: result)
        {
            result.append(DeviceAlertSeverityConfig(severity: severity, activeOption: .always))
        }
        return sorted(result)
    }

    // MARK: - Sorting + Codable helpers

    private static func sorted(_ list: [DeviceAlertSeverityConfig]) -> [DeviceAlertSeverityConfig] {
        list.sorted { lhs, rhs in
            if lhs.severity != rhs.severity {
                return severityRank(lhs.severity) < severityRank(rhs.severity)
            }
            return activeRank(lhs.activeOption) < activeRank(rhs.activeOption)
        }
    }

    private static func severityRank(_ severity: DeviceAlertSeverity) -> Int {
        switch severity {
        case .critical: return 0
        case .timeSensitive: return 1
        case .normal: return 2
        }
    }

    private static func activeRank(_ option: ActiveOption) -> Int {
        switch option {
        case .always: return 0
        case .day: return 1
        case .night: return 2
        }
    }

    private static func decode<T: Decodable>(
        _: T.Type,
        from defaults: UserDefaults,
        key: String
    ) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func encode<T: Encodable>(_ value: T, to key: String) {
        guard !key.isEmpty, let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}
