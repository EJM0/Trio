import Foundation
import SwiftUI

/// The slice of time the home chart shows, and where a date sits in it. The charts get it as their x domain; the gestures
/// and the hour labels, which are not part of a chart, use it directly.
struct ChartViewport: Equatable {
    /// Leading edge of the visible window, and how much time it spans.
    var visibleStart: Date
    let visibleSeconds: TimeInterval
    let viewportWidth: CGFloat

    func x(for date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(visibleStart) / visibleSeconds) * viewportWidth
    }

    func date(atViewportX x: CGFloat) -> Date {
        visibleStart.addingTimeInterval(TimeInterval(x / max(viewportWidth, 1)) * visibleSeconds)
    }

    var secondsPerPoint: TimeInterval { visibleSeconds / Double(max(viewportWidth, 1)) }

    /// The same time under the same points, seen through a viewport reaching `points` further on both sides.
    func widened(by points: CGFloat) -> ChartViewport {
        let width = viewportWidth + 2 * points
        return ChartViewport(
            visibleStart: date(atViewportX: -points),
            visibleSeconds: secondsPerPoint * Double(width),
            viewportWidth: width
        )
    }

    /// What is on screen, plus `margin` points on both sides.
    func domain(margin: CGFloat = 0) -> ClosedRange<Date> {
        let start = date(atViewportX: -margin)
        return start ... max(start, date(atViewportX: viewportWidth + margin))
    }
}

/// Hands its content the viewport of each frame of an animated scroll. A `Date` cannot animate by itself, so without
/// this the chart would jump to "now" instead of gliding there.
///
/// Only an update marked `glidesChart` animates. Any other animation that happens to be in the same update as a zoom
/// would hold back the scroll position and the labels while the marks and the zoom jump ahead.
struct AnimatedViewport<Content: View>: View, Animatable {
    var viewport: ChartViewport
    @ViewBuilder let content: (ChartViewport) -> Content

    var animatableData: Double {
        get { viewport.visibleStart.timeIntervalSinceReferenceDate }
        set { viewport.visibleStart = Date(timeIntervalSinceReferenceDate: newValue) }
    }

    var body: some View {
        // the content gets every frame of the glide, and must not animate towards it on top
        content(viewport).transaction { $0.animation = nil }
    }
}

extension AnimatedViewport {
    func animatesOnlyGlides() -> some View {
        transaction { if !$0.glidesChart { $0.animation = nil } }
    }
}

private struct GlidesChartKey: TransactionKey {
    static let defaultValue = false
}

extension Transaction {
    /// Set on the update that scrolls the chart back to "now".
    var glidesChart: Bool {
        get { self[GlidesChartKey.self] }
        set { self[GlidesChartKey.self] = newValue }
    }
}
