import CoreData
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
