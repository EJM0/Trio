import MetalCharts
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
enum BoostBandMode: BoostBandStyle {
    case asleep
    case night
    case lieIn
    case paused
    case active
    case exercise
    case strength
    case custom(String)
    case preWorkout
    case windingDown
    case inactive
    case normal

    var label: String {
        switch self {
        case .asleep: String(localized: "Asleep")
        case .night: String(localized: "Night")
        case .lieIn: String(localized: "Lie-in")
        case .paused: String(localized: "Paused")
        case .active: String(localized: "Active")
        case .exercise: String(localized: "Exercise")
        case .strength: String(localized: "Strength training")
        case let .custom(name): name
        case .preWorkout: String(localized: "Before workout")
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
        case .active: "figure.walk"
        case .exercise: "figure.walk.motion"
        case .strength: "dumbbell.fill"
        case .custom: "figure.walk"
        case .preWorkout: "timer"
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
        case .active,
             .exercise: .green
        case .strength: .purple
        case .custom: .mint
        case .preWorkout: .pink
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
        } else if entry.exercise == "active" {
            self = .active
        } else if ["lightAerobic", "moderateAerobic", "vigorousAerobic"].contains(entry.exercise) {
            self = .exercise
        } else if ["resistance", "stress"].contains(entry.exercise) {
            self = .strength
        } else if entry.exercise == "custom" {
            self = .custom(entry.exerciseName ?? String(localized: "Own state"))
        } else if entry.preWorkout == true {
            self = .preWorkout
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
    /// Two spans of the same state this close are one: a few missed loops do not split them. A longer gap, the loop
    /// or Boost off for a while, stays a gap.
    static let joinGap: TimeInterval = 30 * 60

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
            if let last = spans.last, last.mode == mode, entry.t.timeIntervalSince(last.end) <= joinGap {
                spans[spans.count - 1].end = end
            } else {
                spans.append(Span(start: entry.t, end: end, mode: mode))
            }
        }
        return spans
    }

    /// The last `hours` of the cycle log, the chart's whole 72 h, read from its tail (about 160 kB a day): the activity
    /// row and the meal row.
    static func load(
        hours: Double = 72,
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

/// The band under the glucose pane. Two rows, the mode and the meal state; each span is its colour, with its icon and
/// name at its start where they fit, the icon alone where only it fits, else the colour alone.
struct BoostModeBandChart: View {
    let modes: [BoostModeBand.Span<BoostBandMode>]
    let meals: [BoostModeBand.Span<BoostBandMeal>]
    /// Both rows and the gap between them. The y domain is in points, so a row's values are its place.
    let height: CGFloat

    private static let rowGap: CGFloat = 2
    private static let padding: CGFloat = 3
    private static let iconGap: CGFloat = 3
    private static let font = Font.caption2.weight(.semibold)
    private static let unbounded = CGSize(width: 10000, height: 100)

    private var rowHeight: CGFloat { (height - Self.rowGap) / 2 }

    var body: some View {
        Chart {
            row(modes, bottom: rowHeight + Self.rowGap)
            row(meals, bottom: 0)
        }
        .metalChartYScale(domain: 0 ... Double(height))
        .metalChartXAxis(.hidden)
        .metalChartYAxis(.hidden)
        .metalChartLegend(.hidden)
        // the names need the spans' widths on screen, which only the proxy knows
        .metalChartOverlay { proxy in
            Canvas { context, size in
                drawNames(modes, in: &context, proxy: proxy, width: size.width, midY: rowHeight / 2)
                drawNames(meals, in: &context, proxy: proxy, width: size.width, midY: height - rowHeight / 2)
            }
        }
    }

    private func row<Mode: BoostBandStyle>(_ spans: [BoostModeBand.Span<Mode>], bottom: CGFloat) -> some ChartContent {
        ForEach(spans, id: \.start) { span in
            RectangleMark(
                xStart: .value("Start", span.start),
                xEnd: .value("End", span.end),
                yStart: .value("Bottom", Double(bottom)),
                yEnd: .value("Top", Double(bottom + rowHeight))
            )
            .foregroundStyle(span.mode.color.opacity(span.mode.isQuiet ? 0.18 : 0.35))
        }
    }

    private func drawNames<Mode: BoostBandStyle>(
        _ spans: [BoostModeBand.Span<Mode>],
        in context: inout GraphicsContext,
        proxy: ChartProxy,
        width: CGFloat,
        midY: CGFloat
    ) {
        for span in spans {
            // the span's own edges, off screen or not: the icon sits at its start and scrolls away with it
            guard let left = proxy.position(forX: span.start), let right = proxy.position(forX: span.end),
                  right > 0, left < width else { continue }
            let mode = span.mode
            let room = right - left - 2 * Self.padding
            let icon = context.resolve(Text(Image(systemName: mode.icon)).font(Self.font).foregroundStyle(mode.color))
            let iconWidth = icon.measure(in: Self.unbounded).width
            guard iconWidth <= room else { continue }
            let start = CGPoint(x: left + Self.padding, y: midY)
            context.draw(icon, at: start, anchor: .leading)
            let name = context.resolve(Text(mode.label).font(Self.font).foregroundStyle(mode.color))
            if iconWidth + Self.iconGap + name.measure(in: Self.unbounded).width <= room {
                context.draw(name, at: CGPoint(x: start.x + iconWidth + Self.iconGap, y: start.y), anchor: .leading)
            }
        }
    }
}
