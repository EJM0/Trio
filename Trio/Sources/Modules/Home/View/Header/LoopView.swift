import CoreData
import LoopKit
import SwiftDate
import SwiftUI
import UIKit

struct LoopView: View {
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    fileprivate enum Config {
        static let lag: TimeInterval = 30
    }

    let dosingMode: DosingMode
    let timerDate: Date
    let isLooping: Bool
    let lastLoopDate: Date
    let manualTempBasal: Bool
    let lastGlucoseDate: Date?
    let lastPumpCommsDate: Date?
    let hasDeviceIssue: Bool

    let determination: [OrefDetermination]
    /// Apple Watch's last loop while it has the pump; this phone stores no determinations then.
    var watchLoopDate: Date? = nil

    /// `isLooping`, but never shown for less than 2 seconds: a loop can
    /// finish in well under a second, and a pill that flickers on and off reads as a glitch
    /// rather than as work. A loop that runs longer than that ends the spin when it ends.
    @State private var showLooping: Bool = false
    @State private var spinStart: Date? = nil

    /// Fraction of the ring removed at *each* of the two horizontal gaps (3 and 9 o'clock),
    /// leaving a top and a bottom arc. Anything short of full automation reads as an open ring;
    /// the centre symbol says why.
    static let openRingGap: CGFloat = 0.12

    static func ringGap(automation: AutomationLevel, manualTempBasal: Bool) -> CGFloat {
        guard !manualTempBasal else { return openRingGap }
        return automation == .full ? 0 : openRingGap
    }

    /// Symbol inside the ring for the modes that still dose, but only under a constraint.
    static func centerSymbol(automation: AutomationLevel) -> String? {
        switch automation {
        case .reductionsOnly:
            return "hand.raised.fill"
        case .hypoSuspendOnly:
            return "waveform"
        case .full,
             .off:
            return nil
        }
    }

    /// Ring colour. Closed-loop freshness is meaningless when nothing is enacted, so open loop
    /// reports device health instead: green while the devices talk to Trio, red when they do not.
    static func ringColor(
        automation: AutomationLevel,
        manualTempBasal: Bool,
        hasDeviceIssue: Bool,
        hasEnactedDetermination: Bool,
        secondsSinceLastLoop: TimeInterval
    ) -> Color {
        guard !manualTempBasal else { return .loopManualTemp }
        guard automation != .off else { return hasDeviceIssue ? .loopRed : .loopGreen }
        // .timestamp only updates when reportEnacted runs
        guard hasEnactedDetermination else { return .secondary }

        let delta = secondsSinceLastLoop - Config.lag
        if delta <= 5.minutes.timeInterval {
            return .loopGreen
        } else if delta <= 10.minutes.timeInterval {
            return .loopYellow
        } else {
            return .loopRed
        }
    }

    private var ringGap: CGFloat {
        Self.ringGap(automation: dosingMode.automation, manualTempBasal: manualTempBasal)
    }

    private var centerSymbol: String? {
        manualTempBasal ? nil : Self.centerSymbol(automation: dosingMode.automation)
    }

    /// Newest sign of life from either device, which is what freshness means when nothing is enacted.
    private var lastDeviceDate: Date? {
        [lastGlucoseDate, lastPumpCommsDate].compactMap { $0 }.max()
    }

    /// Only full automation carries a "last loop" caption. The constrained modes drop it and show
    /// the bare ring; their freshness still comes through in the ring colour.
    static func showsCaption(automation: AutomationLevel) -> Bool { automation == .full }

    private var showsCaption: Bool { Self.showsCaption(automation: dosingMode.automation) }

    private var hasEnactedLoop: Bool { watchLoopDate != nil || determination.first?.timestamp != nil }
    private var hasLoopTime: Bool { watchLoopDate != nil || determination.first?.deliverAt != nil }

    var body: some View {
        Group {
            if showsCaption {
                loopStatus
                    .padding(.vertical, 5)
                    .padding(.horizontal, 10)
                    // Draws the solid capsule itself when idle and sweeps it while looping, so
                    // there is no separate `.overlay(Capsule())` here — a second static ring
                    // would sit on top of the travelling one and hide the sweep.
                    .capsuleSpinner(isActive: showLooping, color: color)
            } else {
                // open loop, LGS and basal testing carry no caption; no capsule
                loopStatus
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(loopAccessibilityLabel))
        .task(id: isLooping) {
            if isLooping {
                spinStart = Date()
                showLooping = true
            } else {
                // nothing was spinning (first run, or a stop that already elapsed)
                guard let spinStart else {
                    showLooping = false
                    return
                }

                let remaining = 2 - Date().timeIntervalSince(spinStart)
                if remaining > 0 {
                    try? await Task.sleep(for: .seconds(remaining))
                    guard !Task.isCancelled else { return }
                }

                showLooping = false
                self.spinStart = nil
            }
        }
    }

    /// Spoken description of loop state — mirrors the color/text logic so the
    /// color-coded health (green/yellow/red) is conveyed in words, not just hue.
    private var loopAccessibilityLabel: String {
        let status: String
        if manualTempBasal {
            status = String(localized: "manual temporary basal running", comment: "Accessibility: loop status")
        } else if dosingMode.automation == .off {
            // checked before the determination, which never carries a timestamp in open loop
            status = String(localized: "not dosing", comment: "Accessibility: loop status")
        } else if !hasEnactedLoop {
            status = String(localized: "not looping", comment: "Accessibility: loop status")
        } else {
            let delta = timerDate.timeIntervalSince(lastLoopDate) - Config.lag
            if delta <= 5.minutes.timeInterval {
                status = String(localized: "looping normally", comment: "Accessibility: loop status")
            } else if delta <= 10.minutes.timeInterval {
                status = String(localized: "last loop delayed", comment: "Accessibility: loop status")
            } else {
                status = String(localized: "loop overdue", comment: "Accessibility: loop status")
            }
        }

        let age: String
        // `showLooping`, not `isLooping`: the label has to describe the indicator that is on
        // screen, which keeps the looping state up for a minimum of 2 seconds.
        if showLooping {
            age = String(localized: "in progress", comment: "Accessibility: loop currently running")
        } else if dosingMode.automation == .off {
            // loop age says nothing when nothing is enacted; report device contact instead
            age = lastDeviceDate.map {
                String(
                    format: String(localized: "last device communication %@", comment: "Accessibility: device age"),
                    $0.formattedSpokenTimeAgo()
                )
            } ?? ""
        } else if hasLoopTime, timeString != "--" {
            age = String(
                format: String(localized: "last loop %@", comment: "Accessibility: loop age"),
                lastLoopDate.formattedSpokenTimeAgo()
            )
        } else {
            age = ""
        }

        return [dosingMode.displayName, status, age]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    @ScaledMetric(relativeTo: .callout) private var compactRingDiameter: CGFloat = 18
    @ScaledMetric(relativeTo: .callout) private var expandedRingDiameter: CGFloat = 26

    private var ringDiameter: CGFloat { showsCaption ? compactRingDiameter : expandedRingDiameter }
    private var ringLineWidth: CGFloat { max(2, ringDiameter * 0.08) }

    private var loopStatus: some View {
        HStack(alignment: .center) {
            ZStack {
                if dosingMode == .closed, !manualTempBasal {
                    Image(systemName: "circle")
                        .symbolEffect(.pulse, options: .repeating, isActive: showLooping && !reduceMotion)
                } else {
                    Circle()
                        .trim(from: ringGap / 2, to: 0.5 - ringGap / 2)
                        .stroke(style: StrokeStyle(lineWidth: ringLineWidth, lineCap: .round))
                    Circle()
                        .trim(from: 0.5 + ringGap / 2, to: 1 - ringGap / 2)
                        .stroke(style: StrokeStyle(lineWidth: ringLineWidth, lineCap: .round))
                }
                // Where there is a capsule, the sweeping border is what says "looping" and a
                // spinner in the ring would say it twice. The captionless modes have no
                // capsule, so there the ring centre carries it.
                if showLooping, !showsCaption {
                    ProgressView()
                } else if let centerSymbol {
                    Image(systemName: centerSymbol)
                        .font(.system(size: ringDiameter * 0.6, weight: .bold))
                }
            }
            .frame(width: ringDiameter, height: ringDiameter)
            // A caption would imply an action that did not happen in open loop, LGS, or basal testing.
            // Show timestamp only in closed loop, when determination is enacted.
            if showsCaption {
                if showLooping, reduceMotion {
                    // neither the spinning border nor the pulse runs here, so say it in words
                    Text("Looping", comment: "Loop status label while a loop cycle is running")
                } else if manualTempBasal {
                    Text("Manual")
                } else if hasLoopTime {
                    Text(timeString)
                } else {
                    Text("--")
                }
            }
        }
        .font(.callout).fontWeight(.bold).fontDesign(.rounded)
        .foregroundColor(color)
    }

    private var timeString: String {
        lastLoopDate.timeIntervalSinceNow < -24 * 60 * 60 ? "--" : lastLoopDate.formattedTimeAgo()
    }

    private var color: Color {
        Self.ringColor(
            automation: dosingMode.automation,
            manualTempBasal: manualTempBasal,
            hasDeviceIssue: hasDeviceIssue,
            hasEnactedDetermination: hasEnactedLoop,
            secondsSinceLastLoop: timerDate.timeIntervalSince(lastLoopDate)
        )
    }
}

/// The Trio Bar's loop ring: Trio's thin ring (open, with gaps at 3 and 9 o'clock, short of full automation) with
/// Loop's rules from LoopKitUI's `LoopCircleView`: a closed loop ages fresh/aging/stale at 6 and 16 minutes and pulses
/// once it isn't fresh; any other mode is fresh unless a device has an issue. The loop's age sits inside the ring.
struct LoopRing: View {
    let dosingMode: DosingMode
    let manualTempBasal: Bool
    let isLooping: Bool
    /// nil before the first enacted loop
    let lastLoopDate: Date?
    let lastDeviceDate: Date?
    let hasDeviceIssue: Bool
    let timerDate: Date
    /// Apple Watch runs the loop: its symbol sits on the ring.
    var onWatch = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let ringSize: CGFloat = 42
    private static let lineWidth: CGFloat = 3.5

    /// `isLooping`, but never shown for less than 2 seconds: a loop often ends in under one, and a spin that blinks
    /// reads as a glitch.
    @State private var showLooping = false
    @State private var spinStart: Date?
    @State private var isPulsing = false

    private var closedLoop: Bool { dosingMode == .closed && !manualTempBasal }

    private var freshness: LoopCompletionFreshness {
        dosingMode.automation == .off ? .fresh : LoopCompletionFreshness(lastCompletion: lastLoopDate, at: timerDate)
    }

    /// As `LoopCircleView`: only a closed loop pulses, while it isn't fresh or a device has an issue.
    private var shouldPulse: Bool { closedLoop && !reduceMotion && (hasDeviceIssue || freshness != .fresh) }

    /// Trio's loop colours, for the ring and what's inside it alike.
    private var color: Color {
        if hasDeviceIssue { return .loopRed }
        switch freshness {
        case .fresh: return .loopGreen
        case .aging: return .loopYellow
        case .stale: return .loopRed
        }
    }

    private var caption: String {
        let date = dosingMode.automation == .off ? lastDeviceDate : lastLoopDate
        guard let date, timerDate.timeIntervalSince(date) < 24 * 60 * 60 else { return "--" }
        // past an hour only the hours: the minutes no longer matter there, and "1h 15min" would shrink to fit
        guard timerDate.timeIntervalSince(date) < 60 * 60 else {
            return Duration.seconds(timerDate.timeIntervalSince(date))
                .formatted(.units(allowed: [.hours], width: .narrow, fractionalPart: .hide(rounded: .down)))
        }
        return date.formattedTimeAgo()
    }

    private var gap: CGFloat { LoopView.ringGap(automation: dosingMode.automation, manualTempBasal: manualTempBasal) }

    /// What sits on the ring at its top right, cut out of it: the watch running the loop, the user's own temp basal, or
    /// a constrained mode. The loop's age stays inside, so the ring never takes more room than in a closed loop.
    private var symbol: String? {
        if onWatch { return "applewatch" }
        if manualTempBasal { return "slider.horizontal.3" }
        return LoopView.centerSymbol(automation: dosingMode.automation)
    }

    /// On the ring's line, at its top right, 45° round from the top.
    private static let symbolCentre: CGPoint = {
        let radius = ringSize / 2
        let offset = radius * CGFloat(0.5).squareRoot() // cos 45° = sin 45°
        return CGPoint(x: radius + offset, y: radius - offset)
    }()

    private static let symbolSize: CGFloat = 14
    /// The symbol and a margin round it.
    private static let cutOutSize: CGFloat = 22

    var body: some View {
        ZStack {
            ZStack {
                ring.mask { ringMask }
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: Self.symbolSize, weight: .bold))
                        .foregroundStyle(color)
                        .position(Self.symbolCentre)
                }
            }
            .scaleEffect(isPulsing ? 0.88 : 1)
            .animation(
                shouldPulse ? .easeInOut(duration: 1).repeatForever(autoreverses: true) : .easeInOut(duration: 1),
                value: isPulsing
            )
            // 34 of the ring's 38.5 pt inside: "<1min" fits at full size instead of shrinking to 9 pt
            captionText.padding(.horizontal, 4)
        }
        .frame(width: Self.ringSize, height: Self.ringSize)
        .onAppear { isPulsing = shouldPulse }
        .onChange(of: shouldPulse) { _, pulse in isPulsing = pulse }
        .task(id: isLooping) {
            if isLooping {
                spinStart = Date()
                showLooping = true
            } else if let spinStart {
                let remaining = 2 - Date().timeIntervalSince(spinStart)
                if remaining > 0 {
                    try? await Task.sleep(for: .seconds(remaining))
                    guard !Task.isCancelled else { return }
                }
                showLooping = false
                self.spinStart = nil
            } else {
                showLooping = false
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Loop"))
        .accessibilityValue(Text(
            showLooping ? String(localized: "in progress", comment: "Accessibility: loop currently running")
                : [
                    dosingMode.displayName,
                    manualTempBasal
                        ? String(localized: "manual temporary basal running", comment: "Accessibility: loop status") : nil,
                    caption
                ].compactMap { $0 }.joined(separator: ", ")
        ))
    }

    /// Trio's ring: whole in full automation, otherwise a top and a bottom arc. The whole ring is the capsule spinner,
    /// a circle on this square frame: solid at rest, its gap travelling round while a loop runs, in any mode. The open
    /// ring crossfades into the spinner and back with the spinner's own 0.3 s, as the capsule's borders do.
    private var ring: some View {
        let style = StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round)
        return ZStack {
            if gap > 0 {
                ZStack {
                    Circle().trim(from: gap / 2, to: 0.5 - gap / 2).stroke(color, style: style)
                    Circle().trim(from: 0.5 + gap / 2, to: 1 - gap / 2).stroke(color, style: style)
                }
                .opacity(showLooping ? 0 : 1)
            }
            Color.clear
                .capsuleSpinner(isActive: showLooping, color: color, lineWidth: Self.lineWidth, opacity: 1)
                .opacity(gap == 0 || showLooping ? 1 : 0)
        }
        // scoped to the swap alone, as in the spinner
        .animation(.easeInOut(duration: 0.3), value: showLooping)
    }

    /// All of the ring but the symbol's place, so the pill shows round the symbol.
    private var ringMask: some View {
        ZStack {
            // past the frame, which the stroke's outer half overhangs
            Rectangle().padding(-Self.lineWidth)
            if symbol != nil {
                Circle()
                    .frame(width: Self.cutOutSize, height: Self.cutOutSize)
                    .position(Self.symbolCentre)
                    .blendMode(.destinationOut)
            }
        }
        .compositingGroup()
    }

    private var captionText: some View {
        Text(caption)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}
