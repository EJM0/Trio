import Foundation

/// Read-only values the phone's Trio on Watch screens show.
extension WatchLoanCoordinator {
    /// When the last record batch from Apple Watch arrived during this loan.
    var lastBatchAt: Date? { ledger.lastBatchAt }

    /// The loan the watch's values belong to. A take-back raises the phone's epoch, so its loan has the watch's.
    var watchEpoch: Int64? { state.loan?.epoch ?? state.epoch }

    /// The watch's last confirmed loop in this loan, also while the phone takes the pump back and after.
    var watchLoopAt: Date? { ledger.watchLoop.flatMap { $0.epoch == watchEpoch ? $0.at : nil } }

    /// The take-back has tried the pump and got no answer; it keeps trying.
    var takeBackHasFailed: Bool { takeBackFailures > 0 }

    var watchLoopSpans: [WatchLoanLedger.Span] { ledger.spans ?? [] }

    /// When a hold on SMBs ends at the latest; nil without one, and while it is too short to matter.
    func shownSMBHoldEnd(now: Date) -> Date? {
        guard let hold = ledger.smbHold(in: state, at: now),
              now.timeIntervalSince(hold.start) >= WatchLoanLedger.smbHoldShownAfter
        else { return nil }
        return hold.end
    }

    /// The watch's running manual bolus in this loan, counted on since its last report, until it reports the end or the
    /// bolus should be over.
    func runningWatchBolus(now: Date) -> WatchLoanBolusProgress? {
        guard case let .lent(epoch) = state, let report = watchBolus, report.epoch == epoch,
              let progress = report.progress, now < progress.shownUntil
        else { return nil }
        return progress.countedOn(from: report.sentAt, to: now)
    }

    /// The watch's latest loop and pump readings in this loan.
    var watchLoopStatus: WatchLoanLoopStatus? {
        ledger.watchLoopStatus.flatMap { $0.epoch == watchEpoch ? $0.status : nil }
    }
}
