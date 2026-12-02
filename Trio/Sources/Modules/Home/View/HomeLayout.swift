import CoreGraphics

/// Fixed zone heights for the non-scrolling Home dashboard; the chart takes the remainder.
enum HomeLayout {
    /// header slot: pump panel / glucose bobble / loop status; includes room
    /// for the sensor arc/tag overhanging the bobble
    static let headerHeight: CGFloat = 172
    /// meal panel slot (IOB / COB / delivery rate)
    static let mealSlotHeight: CGFloat = 44
    /// shared slot for adjustment panel and bolus progress (was 8% of screen height)
    static let bottomPanelHeight: CGFloat = 60
    /// stats banner slot below the adjustment panel (multi-use panel later)
    static let statsBannerHeight: CGFloat = 60
    /// clear air above, between, and below the bottom-zone panels
    static let bottomZonePadding: CGFloat = 10
    static var bottomZoneHeight: CGFloat { bottomPanelHeight + statsBannerHeight + 3 * bottomZonePadding }
    /// pull distance that triggers the forced loop
    static let refreshTriggerDistance: CGFloat = 70
    /// indicator row height while the loop runs
    static let refreshIndicatorHeight: CGFloat = 40
    /// last-resort chart floor; must stay below the tightest natural allocation
    /// (SE under the iOS 26 tab bar + accessory leaves ~140) or the bottom zone overflows
    static let chartMinHeight: CGFloat = 130
    /// Trio on Watch banner over the header, with the gap below it; only while the chart keeps `chartMinHeight`
    static let trioOnWatchBannerHeight: CGFloat = 60
    static let trioOnWatchBannerSlot: CGFloat = trioOnWatchBannerHeight + 8

    /// The chart's share of a dashboard this tall, before any banner.
    static func naturalChartHeight(dashboardHeight: CGFloat) -> CGFloat {
        dashboardHeight - headerHeight - mealSlotHeight - bottomZoneHeight
    }

    /// The banner fits while the chart keeps its floor with it.
    static func fitsTrioOnWatchBanner(dashboardHeight: CGFloat) -> Bool {
        naturalChartHeight(dashboardHeight: dashboardHeight) - trioOnWatchBannerSlot >= chartMinHeight
    }
}
