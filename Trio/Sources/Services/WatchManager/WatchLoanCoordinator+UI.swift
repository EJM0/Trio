import Foundation

/// Read-only values the phone's Trio on Watch screens show.
extension WatchLoanCoordinator {
    /// When the last record batch from Apple Watch arrived during this loan.
    var lastBatchAt: Date? { ledger.lastBatchAt }

    /// The watch's last confirmed loop in this loan.
    var watchLoopAt: Date? { ledger.watchLoop.flatMap { $0.epoch == state.epoch ? $0.at : nil } }

    var watchLoopSpans: [WatchLoanLedger.Span] { ledger.spans ?? [] }

    /// When a hold on SMBs ends at the latest; nil without one, and while it is too short to matter.
    func shownSMBHoldEnd(now: Date) -> Date? {
        guard let hold = ledger.smbHold(in: state, at: now),
              now.timeIntervalSince(hold.start) >= WatchLoanLedger.smbHoldShownAfter
        else { return nil }
        return hold.end
    }

    /// The watch's running manual bolus in this loan, until it reports the end or the bolus should be over.
    func runningWatchBolus(now: Date) -> WatchLoanBolusProgress? {
        guard case let .lent(epoch) = state, let report = watchBolus, report.epoch == epoch,
              let progress = report.progress, now < progress.shownUntil
        else { return nil }
        return progress
    }

    /// The watch's latest loop and pump readings in this loan.
    var watchLoopStatus: WatchLoanLoopStatus? {
        ledger.watchLoopStatus.flatMap { $0.epoch == state.epoch ? $0.status : nil }
    }
}
