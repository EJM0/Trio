import SwiftUI

/// Boost's activity and sleep as the loop reads them, from the iPhone and the Apple Watch together. The reasoning
/// below shows the checks behind each state.
struct BoostActivityStatusView: View {
    let snapshot: BoostActivitySnapshot
    let units: GlucoseUnits
    /// Off where the surrounding list already titles it.
    var showsTitle = true
    /// On where the reasoning is the point of the screen (Last Boost Run): shown open, without the chevron.
    var expandsReasoning = false

    @State private var showReasoning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                if showsTitle { Text("Activity and Sleep").bold() }
                Spacer()
                Text(snapshot.updatedAt, style: .time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            TagCloudView(tags: tags, shouldParseToMmolL: false, tint: tint)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                row("Steps", steps)
                row("Heart rate", heartRate)
                row("Read from", readFrom)
            }
            .font(.subheadline)
            .monospacedDigit()

            if let reasoning = snapshot.reasoning {
                reasoningHeader
                if expandsReasoning || showReasoning {
                    ReasoningView(
                        reasoning: reasoning,
                        activityMap: snapshot.activityInputs.map {
                            ActivityMapView(
                                inputs: $0, motion: snapshot.motion, current: state, customName: snapshot.customName,
                                previous: snapshot.activityDebounce?.shown, units: units
                            )
                        },
                        detectorSeries: snapshot.detectorWatchSeries,
                        activityColor: activityColor,
                        sleepColor: sleepColor
                    )
                }
            }
        }
        .padding(.top, showsTitle ? 16 : 0)
    }

    @ViewBuilder private var reasoningHeader: some View {
        if expandsReasoning {
            Text("Reasoning").font(.subheadline.bold()).padding(.top, 6)
        } else {
            Button {
                // no animation: the sheet around it resizes to fit, which would animate too
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { showReasoning.toggle() }
            } label: {
                HStack {
                    Text("Reasoning").font(.subheadline.bold())
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.bold())
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showReasoning ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
            .accessibilityValue(Text(showReasoning ? "Expanded" : "Collapsed"))
        }
    }

    // MARK: - Pills

    private var tags: [String] {
        var tags = [
            String(localized: "Activity: \(activityLabel) · \(Int(snapshot.profilePercent)) %"),
            String(localized: "Sleep: \(sleepLabel)") + (snapshot.reasoning?.sleepEntry.map { " · " + entryLabel($0) } ?? "")
        ]
        if snapshot.inPostExerciseWindow { tags.append(String(localized: "After exercise")) }
        if let target = snapshot.targetBgMgdl { tags.append(String(localized: "Activity target: \(glucose(target))")) }
        if snapshot.reasoning?.device == "watch" { tags.append(String(localized: "Read on Apple Watch")) }
        return tags
    }

    private func tint(_ tag: String) -> Color? {
        switch tags.firstIndex(of: tag) {
        case 0: activityColor
        case 1: sleepColor
        case nil: nil
        default: tag == tags.last && snapshot.reasoning?.device == "watch" ? .gray : .green
        }
    }

    private var state: ExerciseState? { ExerciseState(rawValue: snapshot.exerciseState) }

    private var activityLabel: String { snapshot.customName ?? (state ?? .normal).label }

    /// Orange adds insulin, green takes it away, grey is a state that only says data is missing.
    private var activityColor: Color {
        if snapshot.profilePercent > 100 { return .orange }
        if snapshot.exerciseActive || snapshot.profilePercent < 100 { return .green }
        return state == .hrUnavailable || state == .stepsUnknown ? .gray : .insulin
    }

    private var sleepLabel: String {
        switch snapshot.sleepState?.state {
        case .sleeping: String(localized: "Asleep")
        case .preSleep: String(localized: "Winding down")
        case .awake,
             nil: String(localized: "Awake")
        }
    }

    private var sleepColor: Color {
        switch snapshot.sleepState?.state {
        case .sleeping: .indigo
        case .preSleep: .teal
        case .awake,
             nil: .insulin
        }
    }

    private func entryLabel(_ entry: String) -> String {
        switch entry {
        case "hr": String(localized: "by heart rate")
        case "drought": String(localized: "no heart rate")
        default: String(localized: "on the clock")
        }
    }

    // MARK: - Values

    private var steps: String {
        guard snapshot.stepsAvailable != false else { return String(localized: "not readable") }
        return String(localized: "\(Int(snapshot.steps30min)) in 30 min · \(Int(snapshot.steps60min ?? 0)) in 60 min")
    }

    private var heartRate: String {
        let latest = snapshot.latestHeartRate > 0 ? "\(Int(snapshot.latestHeartRate)) bpm" : "–"
        guard snapshot.restingHeartRate > 0 else { return latest }
        return String(localized: "\(latest) · resting \(Int(snapshot.restingHeartRate))")
    }

    private var readFrom: String {
        let steps = Self.sourceName(snapshot.stepSource)
        let heartRate = Self.sourceName(snapshot.hrSource)
        let names = steps == heartRate ? steps : String(localized: "steps \(steps) · heart rate \(heartRate)")
        // how fresh the watch's values are, when the watch is one of the sources
        guard names.contains("Apple Watch"),
              let updated = snapshot.reasoning?.sources.first(where: { $0.name == "Apple Watch" })?.updated
        else { return names }
        return names + " · " + DeviceAge.text(updated, now: Date())
    }

    static func sourceName(_ source: String?) -> String {
        switch source {
        case "appleWatch": "Apple Watch"
        case "iphone": "iPhone"
        case "garmin": "Garmin"
        case let other?: other.replacingOccurrences(of: "hk:", with: "")
        case nil: "–"
        }
    }

    private func glucose(_ mgdl: Double) -> String {
        units == .mmolL ? "\(Decimal(mgdl).asMmolL) mmol/L" : "\(Int(mgdl)) mg/dL"
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value)
        }
    }
}

private extension ExerciseState {
    var label: String {
        switch self {
        case .inactive: String(localized: "Inactive")
        case .active: String(localized: "Active")
        case .lightAerobic,
             .moderateAerobic,
             .vigorousAerobic: String(localized: "Exercise")
        case .resistance: String(localized: "Strength training")
        case .stress: String(localized: "Stress")
        case .resting: String(localized: "Resting")
        case .hrElevated: String(localized: "Heart rate up")
        case .hrUnavailable: String(localized: "No heart rate")
        case .stepsUnknown: String(localized: "Steps unknown")
        case .normal: String(localized: "Normal")
        case .custom: String(localized: "Own state")
        }
    }

    /// As the activity pill: orange adds insulin, green takes it away, purple raises the target, grey is missing data.
    var color: Color {
        switch self {
        case .inactive: .orange
        case .active,
             .lightAerobic,
             .moderateAerobic: .green
        case .custom,
             .vigorousAerobic: .mint
        case .resistance,
             .stress: .purple
        case .hrElevated: .cyan
        case .hrUnavailable,
             .stepsUnknown: .gray
        case .normal,
             .resting: .insulin
        }
    }
}

/// The sensor's checks, then what each device read. Activity is a map of the states its values could reach, since
/// several inputs decide it together; sleep is a timeline. The states they reach are the pills above.
private struct ReasoningView: View {
    let reasoning: BoostActivityReasoning
    /// nil for a snapshot from before the classifier's inputs were stored, which shows the activity checks instead.
    let activityMap: ActivityMapView?
    let detectorSeries: String?
    let activityColor: Color
    let sleepColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let activityMap {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Activity", systemImage: "figure.walk")
                        .font(.subheadline.bold())
                        .labelStyle(TintedIconLabel(tint: activityColor))
                    activityMap
                    ForEach(activityNotes, id: \.title) { check in
                        Text(
                            String(localized: String.LocalizationValue(check.title))
                                + (check.detail.isEmpty ? "" : " · " + check.detail)
                        )
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                chain("Sleep", icon: "moon.zzz.fill", reasoning.sleep, color: sleepColor)
            } else {
                HStack(alignment: .top, spacing: 16) {
                    chain("Activity", icon: "figure.walk", reasoning.activity, color: activityColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    chain("Sleep", icon: "moon.zzz.fill", reasoning.sleep, color: sleepColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Divider()
            devices
        }
    }

    /// The checks the map cannot show: what overrode it or held it, and why the inactivity raise is excluded.
    private var activityNotes: [BoostActivityReasoning.Check] {
        reasoning.activity.filter {
            switch $0.title {
            case "Data gap bridged",
                 "Motion",
                 "Steadied": true
            case "Boost gate open",
                 "Daytime and up",
                 "Steps readable": !$0.met
            default: false
            }
        }
    }

    private func chain(
        _ title: LocalizedStringKey,
        icon: String,
        _ checks: [BoostActivityReasoning.Check],
        color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.subheadline.bold())
                .labelStyle(TintedIconLabel(tint: color))
            VStack(alignment: .leading, spacing: 10) {
                ForEach(checks, id: \.title) { check in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: check.met ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(check.met ? Color.green : Color.secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(LocalizedStringKey(check.title))
                                .font(.subheadline)
                                .foregroundStyle(check.met ? Color.primary : Color.secondary)
                            if !check.detail.isEmpty {
                                Text(check.detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
            }
            // the timeline's spine, behind the icons
            .background(alignment: .leading) {
                Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 2).padding(.leading, 8).padding(.vertical, 8)
            }
        }
    }

    private var now: Date { Date() }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Devices", systemImage: "applewatch.side.right")
                .font(.subheadline.bold())
                .labelStyle(TintedIconLabel(tint: .secondary))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                ForEach(reasoning.sources, id: \.name) { source in
                    GridRow {
                        Image(systemName: source.name == "Apple Watch" ? "applewatch" : "iphone")
                            .foregroundStyle(.secondary)
                        Text(LocalizedStringKey(source.name))
                            .gridColumnAlignment(.leading)
                        Text(source.steps60.map { String(localized: "\(Int($0)) steps") } ?? String(localized: "locked"))
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text(source.heartRates.map { String(localized: "\($0) HR") } ?? "")
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text(source.updated.map { DeviceAge.text($0, now: now) } ?? "–")
                            .foregroundStyle(DeviceAge.color(source.updated, now: now))
                            .gridColumnAlignment(.trailing)
                        Text(source.doses ? "used" : "logged")
                            .font(.caption2).bold()
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .foregroundStyle(source.doses ? Color.green : Color.secondary)
                            .background(Capsule().fill((source.doses ? Color.green : Color.secondary).opacity(0.15)))
                    }
                }
            }
            .font(.caption)
            .monospacedDigit()
            Text("Steps over the last 60 min, heart rates over the last 15 min, then the age of the newest reading.")
                .font(.caption2).foregroundStyle(.secondary)
            if let detectorSeries {
                Text("The sleep detector counts steps from \(detectorSeries == "health" ? "Health" : detectorSeries).")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

/// The activity classifier over steps in the last 15 minutes (across, the rest of the hour as it was) and heart rate
/// (up), everything else as it is now: each area is the state those values would give, the dot is where the person
/// is. Solid lines are where the hour ends inactivity and where exercise starts, dotted lines the heart-rate zones; the
/// strip at the bottom is no heart rate. With heart rate off in
/// Boost only steps decide, and the map is that strip alone.
private struct ActivityMapView: View {
    let inputs: ActivityInputs
    let motion: BoostMotion?
    let current: ExerciseState?
    let customName: String?
    let previous: ActivityResult?
    let units: GlucoseUnits

    private let columns = 80
    private let rows = 40
    private let mapHeight: CGFloat = 170
    private let stripHeight: CGFloat = 18
    private let gap: CGFloat = 4
    private let axisHeight: CGFloat = 18

    private var t: ActivityThresholds { inputs.thresholds }
    private var hrOn: Bool { t.hrIntegrationEnabled }
    private var exerciseSteps: Double? { ActivityStateMap.exerciseSteps15(inputs) }
    private var inactivityEnds: Double? { ActivityStateMap.inactivityEnds15(inputs) }
    /// Past the exercise threshold where it is near, else past the heart-rate fusion's brisk-walk count (300).
    private var maxSteps: Double {
        max(Double(inputs.steps15) * 1.3, min(exerciseSteps ?? 0, 1500) * 1.2, (inactivityEnds ?? 0) * 1.5, 400)
    }

    private var rest: Double { Double(t.hrRestingBpm) }
    private var reserve: Double { Double(max(t.hrMaxBpm - t.hrRestingBpm, 1)) }
    /// From just below resting into zone 4, where the last state change (strength or vigorous exercise) lies, or
    /// above the current heart rate.
    private var hrRange: ClosedRange<Double> {
        max(rest - 10, 30) ... max(rest + 0.72 * reserve, inputs.avgHeartRate + 8)
    }

    private func result(steps: Double, hr: Double) -> ActivityResult {
        let read = ActivityStateMap.classify(inputs, steps15: steps, avgHr: hr)
        guard let motion else { return read }
        return ActivityClassifier.withCustom(
            BoostActivitySensor.withMotion(
                read, motion: motion, activityPct: t.activityPct, target: t.activeTarget, inBed: inputs.asleep
            ),
            inputs: ActivityStateMap.scenario(inputs, steps15: steps, avgHr: hr), motion: motion, previous: previous
        )
    }

    /// Rows from the highest heart rate down, then the no-heart-rate strip; with heart rate off, the strip alone.
    private func grid() -> [[ActivityResult]] {
        let span = hrRange.upperBound - hrRange.lowerBound
        let hrRows: [Double] = hrOn ? (0 ..< rows).map { hrRange.upperBound - (Double($0) + 0.5) / Double(rows) * span } : []
        return (hrRows + [0]).map { hr in
            (0 ..< columns).map { result(steps: (Double($0) + 0.5) / Double(columns) * maxSteps, hr: hr) }
        }
    }

    var body: some View {
        let cells = grid()
        VStack(alignment: .leading, spacing: 10) {
            Canvas { context, size in draw(cells, in: &context, size: size) }
                .frame(height: (hrOn ? mapHeight + gap : 0) + stripHeight + axisHeight)
                .accessibilityElement()
                .accessibilityLabel(Text("Activity map"))
                .accessibilityValue(Text(nowText))
            Text(nowText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            legend(cells)
        }
    }

    private var nowText: String {
        let hr = inputs.avgHeartRate > 0
            ? String(
                localized: "\(Int(inputs.avgHeartRate)) bpm, zone \(ActivityClassifier.karvonenZone(hr: inputs.avgHeartRate, rest: t.hrRestingBpm, max: t.hrMaxBpm))"
            )
            : String(localized: "no heart rate")
        return String(localized: "Now: \(inputs.steps15) steps in 15 min, \(inputs.steps60) in 60 min")
            + (hrOn ? " · " + hr : "")
    }

    private func draw(_ cells: [[ActivityResult]], in context: inout GraphicsContext, size: CGSize) {
        let width = size.width
        let map = CGRect(x: 0, y: 0, width: width, height: hrOn ? mapHeight : 0)
        let strip = CGRect(x: 0, y: hrOn ? mapHeight + gap : 0, width: width, height: stripHeight)
        let cellWidth = width / CGFloat(columns)
        let cellHeight = map.height / CGFloat(rows)
        let x = { (steps: Double) in CGFloat(steps / maxSteps) * width }
        let y = { (hr: Double) in
            CGFloat((hrRange.upperBound - hr) / (hrRange.upperBound - hrRange.lowerBound)) * map.height
        }
        let rowRect = { (row: Int) in row == cells.count - 1 ? strip
            : CGRect(x: 0, y: CGFloat(row) * cellHeight, width: width, height: cellHeight)
        }

        // the areas: one path per state, each run of equal cells one rectangle, filled once so no seams show
        var areas: [ExerciseState: Path] = [:]
        var centres: [ExerciseState: (x: CGFloat, y: CGFloat, n: Int)] = [:]
        for (row, line) in cells.enumerated() {
            let band = rowRect(row)
            var start = 0
            for column in 1 ... line.count where column == line.count || line[column].state != line[start].state {
                let state = line[start].state
                areas[state, default: Path()].addRect(CGRect(
                    x: CGFloat(start) * cellWidth, y: band.minY, width: CGFloat(column - start) * cellWidth, height: band.height
                ))
                if row < cells.count - 1 || !hrOn {
                    let n = column - start
                    let c = centres[state] ?? (0, 0, 0)
                    centres[state] = (
                        c.x + (CGFloat(start + column) / 2) * cellWidth * CGFloat(n),
                        c.y + band.midY * CGFloat(n),
                        c.n + n
                    )
                }
                start = column
            }
        }
        for panel in [map, strip] where panel.height > 0 {
            var clipped = context
            clipped.clip(to: Path(roundedRect: panel, cornerRadius: 8))
            for (state, path) in areas {
                clipped.fill(path, with: .color(state.color.opacity(0.28)))
            }
        }

        func text(_ string: String, _ font: Font = .caption2, color: Color = .secondary) -> GraphicsContext.ResolvedText {
            context.resolve(Text(string).font(font).foregroundStyle(color))
        }
        let hairline = Color.primary.opacity(0.18)

        // heart-rate zones: a dotted line each, labelled on the left where the label fits
        if hrOn {
            var lastLabelY = -CGFloat.infinity
            for (zone, share) in [(5, 0.8), (4, 0.6), (3, 0.4), (2, 0.3)] {
                let hr = rest + share * reserve
                guard hrRange.contains(hr) else { continue }
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y(hr)))
                line.addLine(to: CGPoint(x: width, y: y(hr)))
                context.stroke(line, with: .color(hairline), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                guard y(hr) > 14, y(hr) - lastLabelY > 14 else { continue }
                context.draw(text("Z\(zone) · \(Int(hr))"), at: CGPoint(x: 6, y: y(hr) - 2), anchor: .bottomLeading)
                lastLabelY = y(hr)
            }
            context.draw(text(String(localized: "no HR")), at: CGPoint(x: 6, y: strip.midY), anchor: .leading)
        }

        // step thresholds: a line through both panels, the count on the axis where it fits
        var ticks: [(Double, String)] = [(0, "0")]
        if let inactivityEnds { ticks.append((inactivityEnds, "\(Int(inactivityEnds))")) }
        if let exerciseSteps, exerciseSteps < maxSteps { ticks.append((exerciseSteps, "\(Int(exerciseSteps.rounded()))")) }
        var lastTickX = -CGFloat.infinity
        for (steps, label) in ticks.sorted(by: { $0.0 < $1.0 }) {
            let tx = x(steps)
            if steps > 0 {
                var line = Path()
                line.move(to: CGPoint(x: tx, y: 0))
                line.addLine(to: CGPoint(x: tx, y: strip.maxY))
                context.stroke(line, with: .color(Color.primary.opacity(0.35)), lineWidth: 1)
            }
            guard tx - lastTickX > 34 else { continue }
            let anchor: UnitPoint = steps == 0 ? .topLeading : tx > width - 20 ? .topTrailing : .top
            context.draw(text(label), at: CGPoint(x: tx, y: strip.maxY + 3), anchor: anchor)
            lastTickX = tx
        }

        if width - lastTickX > 110 {
            context.draw(
                text(String(localized: "steps / 15 min")),
                at: CGPoint(x: width, y: strip.maxY + 3),
                anchor: .topTrailing
            )
        }

        // the states' names inside their areas, where an area is large enough and its centre lies inside it
        let hr = inputs.avgHeartRate
        let dot = CGPoint(
            x: min(max(x(Double(inputs.steps15)), 8), width - 8),
            y: hrOn && hr > 0 ? y(min(max(hr, hrRange.lowerBound), hrRange.upperBound)) : strip.midY
        )
        let total = cells.dropLast(hrOn ? 1 : 0).joined().count
        for (state, c) in centres where c.n * 14 >= total && state != current {
            let centre = CGPoint(x: c.x / CGFloat(c.n), y: c.y / CGFloat(c.n))
            let row = hrOn ? min(Int(centre.y / cellHeight), rows - 1) : 0
            let column = min(Int(centre.x / cellWidth), columns - 1)
            guard cells[row][column].state == state, hypot(centre.x - dot.x, centre.y - dot.y) > 40 else { continue }
            let name = cells[row][column].customName ?? state.label
            context.draw(text(name, .caption2.weight(.semibold), color: state.color), at: centre)
        }

        // where the person is: a ringed dot with its state beside it
        let colour = current?.color ?? .primary
        context.fill(
            Path(ellipseIn: CGRect(x: dot.x - 11, y: dot.y - 11, width: 22, height: 22)),
            with: .color(colour.opacity(0.3))
        )
        let marker = Path(ellipseIn: CGRect(x: dot.x - 6, y: dot.y - 6, width: 12, height: 12))
        context.fill(marker, with: .color(.white))
        context.stroke(marker, with: .color(colour), lineWidth: 3)
        if let current {
            let name = text(customName ?? current.label, .caption2.weight(.bold), color: .white)
            let measured = name.measure(in: CGSize(width: 200, height: 40))
            let pill = CGSize(width: measured.width + 12, height: measured.height + 4)
            let left = dot.x + 14 + pill.width > width
            let origin = CGPoint(
                x: left ? dot.x - 14 - pill.width : dot.x + 14,
                y: min(max(dot.y - pill.height / 2, 0), strip.maxY - pill.height)
            )
            context.fill(
                Path(roundedRect: CGRect(origin: origin, size: pill), cornerRadius: pill.height / 2),
                with: .color(colour)
            )
            context.draw(name, at: CGPoint(x: origin.x + pill.width / 2, y: origin.y + pill.height / 2))
        }
    }

    /// Each state the map holds, once, with what it does; the current one bold.
    private func legend(_ cells: [[ActivityResult]]) -> some View {
        var seen: [ActivityResult] = []
        for cell in cells.joined() where !seen.contains(where: { $0.state == cell.state }) {
            seen.append(cell)
        }
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(seen, id: \.state) { cell in
                HStack(spacing: 6) {
                    Circle().fill(cell.state.color.opacity(0.6)).frame(width: 9, height: 9)
                    Text(cell.customName ?? cell.state.label).fontWeight(cell.state == current ? .bold : .regular)
                    Text(effect(cell)).foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
    }

    private func effect(_ result: ActivityResult) -> String {
        var parts: [String] = []
        if result.profilePercent != 100 { parts.append("\(Int(result.profilePercent)) %") }
        if let target = result.targetBgMgdl {
            parts.append(units == .mmolL ? "\(Decimal(target).asMmolL)" : "\(Int(target))")
        }
        return parts.isEmpty ? String(localized: "no change") : parts.joined(separator: " · ")
    }
}

/// A label whose icon takes a colour of its own, the title keeping the text colour.
private struct TintedIconLabel: LabelStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}

/// How old a device's newest reading is: grey while it is current, orange once a loop or two is missing, red when the
/// device has gone quiet.
enum DeviceAge {
    static func text(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return String(localized: "now") }
        if minutes < 60 { return String(localized: "\(minutes) min ago") }
        return String(localized: "\(minutes / 60) h ago")
    }

    static func color(_ date: Date?, now: Date) -> Color {
        guard let date else { return .secondary }
        let minutes = now.timeIntervalSince(date) / 60
        return minutes <= 10 ? .secondary : minutes <= 30 ? .orange : .red
    }
}
