import SwiftUI

/// What a band row needs to draw a state: its name, icon and colour, and whether it is the quiet everyday state.
protocol BoostBandStyle: Equatable {
    var label: String { get }
    var icon: String { get }
    var color: Color { get }
    var isQuiet: Bool { get }
}

/// The mode Boost was in, one at a time, for the band under the glucose chart. Read from the Boost cycle log, in the
/// order that matters most for dosing: asleep, then the Boost gate closed, then exercise, then the evening and
/// inactivity, else normal.
enum BoostBandMode: String, CaseIterable, BoostBandStyle {
    case asleep
    case night
    case lieIn
    case paused
    case exercise
    case strength
    case windingDown
    case inactive
    case normal

    var label: String {
        switch self {
        case .asleep: String(localized: "Asleep")
        case .night: String(localized: "Night")
        case .lieIn: String(localized: "Lie-in")
        case .paused: String(localized: "Paused")
        case .exercise: String(localized: "Exercise")
        case .strength: String(localized: "Strength training")
        case .windingDown: String(localized: "Winding down")
        case .inactive: String(localized: "Inactive")
        case .normal: String(localized: "Normal")
        }
    }

    var icon: String {
        switch self {
        case .asleep: "moon.zzz.fill"
        case .night: "moon.stars.fill"
        case .lieIn: "bed.double.fill"
        case .paused: "pause.circle.fill"
        case .exercise: "figure.run"
        case .strength: "dumbbell.fill"
        case .windingDown: "moon.haze.fill"
        case .inactive: "sofa.fill"
        case .normal: "figure.stand"
        }
    }

    /// As the loop status sheet: orange adds insulin, green takes it away, purple raises the target, the night in
    /// blues; normal stays quiet.
    var color: Color {
        switch self {
        case .asleep: .indigo
        case .night: .blue
        case .lieIn: .cyan
        case .paused: .yellow
        case .exercise: .green
        case .strength: .purple
        case .windingDown: .teal
        case .inactive: .orange
        case .normal: .gray
        }
    }

    var isQuiet: Bool { self == .normal }

    init(_ entry: BoostCycleLog.Entry) {
        let gate = entry.gate ?? Self.gateFromReason(entry.boost)
        if entry.sleepState == "sleeping" {
            self = .asleep
        } else if gate == "night_window" || gate == "sleep" {
            self = .night
        } else if gate == "lie_in" {
            self = .lieIn
        } else if let gate, gate != "open" {
            self = .paused
        } else if ["active", "lightAerobic", "moderateAerobic", "vigorousAerobic"].contains(entry.exercise) {
            self = .exercise
        } else if ["resistance", "stress"].contains(entry.exercise) {
            self = .strength
        } else if entry.sleepState == "preSleep" {
            self = .windingDown
        } else if (entry.activityProfilePercent ?? 100) > 100 {
            self = .inactive
        } else {
            self = .normal
        }
    }

    /// Lines from before the log kept the gate: what the reason says closed it, or nil.
    private static func gateFromReason(_ reason: String) -> String? {
        if reason.contains("Boost inactive: morning lie-in") { return "lie_in" }
        if reason.contains("Boost inactive: night/sleep period") { return "night_window" }
        return nil
    }
}

/// V5's meal phase, worded and coloured as on the Live Activity (the AAPS Boost meal widget).
enum BoostBandMeal: String, BoostBandStyle {
    case idle = "IDLE"
    case observing = "OBSERVING"
    case confirmed = "CONFIRMED"
    case committed = "COMMITTED"
    case recovering = "RECOVERING"

    var label: String {
        switch self {
        case .idle: String(localized: "No meal seen")
        case .observing: String(localized: "Watching a rise")
        case .confirmed: String(localized: "Meal confirmed")
        case .committed: String(localized: "Meal under way")
        case .recovering: String(localized: "After the meal")
        }
    }

    var icon: String {
        switch self {
        case .idle: "fork.knife"
        case .observing: "eye.fill"
        case .confirmed: "checkmark.circle.fill"
        case .committed: "fork.knife.circle.fill"
        case .recovering: "arrow.down.right.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .idle: Color(red: 0.471, green: 0.565, blue: 0.612) // #78909C
        case .observing: Color(red: 1.0, green: 0.757, blue: 0.027) // #FFC107
        case .confirmed: Color(red: 1.0, green: 0.431, blue: 0.251) // #FF6E40
        case .committed: Color(red: 1.0, green: 0.596, blue: 0.0) // #FF9800
        case .recovering: Color(red: 0.149, green: 0.776, blue: 0.855) // #26C6DA
        }
    }

    var isQuiet: Bool { self == .idle }

    init(_ entry: BoostCycleLog.Entry) {
        self = BoostBandMeal(rawValue: entry.v5State) ?? .idle
    }
}

enum BoostModeBand {
    struct Span<Mode: BoostBandStyle>: Equatable {
        var start: Date
        var end: Date
        var mode: Mode
    }

    /// A cycle stands for at most this long, so a gap in the loop shows as a gap in the band.
    static let cycleLength: TimeInterval = 10 * 60

    /// Spans of equal state from Boost's active-mode cycles, oldest first.
    static func spans<Mode: BoostBandStyle>(
        _ entries: [BoostCycleLog.Entry],
        now: Date,
        by state: (BoostCycleLog.Entry) -> Mode
    ) -> [Span<Mode>] {
        let cycles = entries.filter { $0.mode == "active" && $0.t <= now }.sorted { $0.t < $1.t }
        var spans: [Span<Mode>] = []
        for (index, entry) in cycles.enumerated() {
            let next = index + 1 < cycles.count ? cycles[index + 1].t : now
            let end = min(next, entry.t.addingTimeInterval(cycleLength))
            let mode = state(entry)
            if let last = spans.last, last.mode == mode, last.end >= entry.t {
                spans[spans.count - 1].end = end
            } else {
                spans.append(Span(start: entry.t, end: end, mode: mode))
            }
        }
        return spans
    }

    /// The last `hours` of the cycle log, read from its tail (about 160 kB a day): the activity row and the meal row.
    static func load(
        hours: Double = 48,
        now: Date = Date()
    ) -> (modes: [Span<BoostBandMode>], meals: [Span<BoostBandMeal>]) {
        let entries = recentEntries(hours: hours, now: now)
        return (spans(entries, now: now, by: BoostBandMode.init), spans(entries, now: now, by: BoostBandMeal.init))
    }

    private static func recentEntries(hours: Double, now: Date) -> [BoostCycleLog.Entry] {
        guard let url = BoostCycleLog.url, let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let tail = UInt64(hours / 24 * 250_000)
        try? handle.seek(toOffset: size > tail ? size - tail : 0)
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let since = now.addingTimeInterval(-hours * 3600)
        // the first line may be cut by the seek and then fails to decode, which drops it
        return text.split(separator: "\n").compactMap {
            try? decoder.decode(BoostCycleLog.Entry.self, from: Data($0.utf8))
        }.filter { $0.t >= since }
    }
}

/// The band: a colour per mode, its icon and name at the start of each span where they fit, the icon alone where
/// only it fits, else the colour alone. Laid out on the chart's own time scale, so it scrolls with it.
struct BoostModeBandView<Mode: BoostBandStyle>: View {
    let spans: [BoostModeBand.Span<Mode>]
    let windowStart: Date
    let windowEnd: Date
    let canvasWidth: CGFloat
    let height: CGFloat

    private func x(_ date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(windowStart) / max(windowEnd.timeIntervalSince(windowStart), 1)) * canvasWidth
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(spans.filter { $0.end > windowStart && $0.start < windowEnd }, id: \.start) { span in
                let left = max(x(span.start), 0)
                let width = max(min(x(span.end), canvasWidth) - left, 1)
                ZStack(alignment: .leading) {
                    Rectangle().fill(span.mode.color.opacity(span.mode.isQuiet ? 0.18 : 0.35))
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 3) {
                            Image(systemName: span.mode.icon)
                            Text(span.mode.label).lineLimit(1).fixedSize()
                        }
                        Image(systemName: span.mode.icon)
                        Color.clear
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(span.mode.color)
                    .padding(.horizontal, 3)
                }
                .frame(width: width, height: height)
                .clipped()
                .offset(x: left)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(span.mode.label))
            }
        }
        .frame(width: canvasWidth, height: height, alignment: .topLeading)
        .clipped()
    }
}
