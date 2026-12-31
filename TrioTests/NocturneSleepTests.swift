import Foundation
import NocturneSDK
import Testing
@testable import Trio

@Suite("NocturneSleepTests") struct NocturneSleepTests {
    private let night = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15, about 08:00 UTC
    private let calendar = { var c = Calendar(identifier: .gregorian)
        c.timeZone = .gmt
        return c }()

    private func piece(_ hours: Double, _ length: Double, _ stage: SleepStageType, _ source: String = "watch")
        -> BaseNocturneManager.SleepPiece
    {
        let start = night.addingTimeInterval(hours * 3600)
        return .init(start: start, end: start.addingTimeInterval(length * 3600), stage: stage, source: source)
    }

    @Test("The source with the most sleep wins; gaps under an hour join; totals add up") func oneNight() {
        let sessions = BaseNocturneManager.sleepSessions(
            [
                piece(-8, 3, .light), piece(-5, 0.5, .awake), piece(-4.25, 2, .deep), piece(-2, 1, .rem),
                piece(-7, 1, .asleep, "other app")
            ],
            since: night.addingTimeInterval(-36 * 3600),
            calendar: calendar
        )
        #expect(sessions.count == 1)
        let s = sessions[0]
        #expect(s.startTime == night.addingTimeInterval(-8 * 3600))
        #expect(s.endTime == night.addingTimeInterval(-1 * 3600))
        #expect(s.stages?.count == 4)
        #expect(s.totalSleepMs == 6 * 3_600_000)
        #expect(s.totalAwakeMs == 1_800_000)
        #expect(s.type == .overnight)
        #expect(s.isMainSleep == true)
        #expect(s.originalId == "trio-night-2027-01-15")
    }

    @Test("The main sleep keeps its id when an earlier piece or another source arrives later") func stableID() {
        let first = BaseNocturneManager.sleepSessions([piece(-7, 6, .light)], since: .distantPast, calendar: calendar)
        let later = BaseNocturneManager.sleepSessions(
            [piece(-8, 1, .awake), piece(-7, 6, .light), piece(-9, 8, .asleep, "other app")],
            since: .distantPast,
            calendar: calendar
        )
        #expect(first.map(\.originalId) == ["trio-night-2027-01-15"])
        #expect(later.map(\.originalId) == ["trio-night-2027-01-15"])
    }

    @Test("A source with stages wins over a longer unstaged one") func stagedWins() {
        let sessions = BaseNocturneManager.sleepSessions(
            [piece(-8, 3, .light), piece(-5, 2, .deep), piece(-10, 9, .asleep, "other app")],
            since: .distantPast,
            calendar: calendar
        )
        #expect(sessions.map(\.sourceDevice) == ["watch"])
        #expect(sessions.first?.deepSleepMs == 2 * 3_600_000)
    }

    @Test("A gap of an hour or more starts a nap") func nap() {
        let sessions = BaseNocturneManager.sleepSessions(
            [piece(-10, 4, .light), piece(-5, 1, .light)], since: .distantPast, calendar: calendar
        ).sorted { $0.startTime! < $1.startTime! }
        #expect(sessions.map(\.type) == [.overnight, .nap])
        #expect(sessions.map(\.isMainSleep) == [true, false])
    }
}
