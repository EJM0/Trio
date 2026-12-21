import Foundation
import UIKit
import WatchConnectivity

extension BaseWatchManager: WatchLoanTransport {
    func forwardLoanPayload(_ payload: [String: Any]) {
        guard let coordinator = watchLoanCoordinator else { return }
        Task { await coordinator.receive(payload) }
    }

    /// In background time: after a loop with an SMB the copy waits for it to end.
    func sendStandingCopy(afterBolus: Bool) {
        guard let coordinator = watchLoanCoordinator else { return }
        Task { @MainActor in
            var id = UIBackgroundTaskIdentifier.invalid
            func end() {
                guard id != .invalid else { return }
                UIApplication.shared.endBackgroundTask(id)
                id = .invalid
            }
            id = UIApplication.shared.beginBackgroundTask(withName: "Copy for Apple Watch") { end() }
            await coordinator.sendStandingCopy(afterBolus: afterBolus)
            end()
        }
    }

    /// The watch asks after a relaunch whether the loan it holds still stands.
    func answerLoanStatusQuery(_ replyHandler: @escaping ([String: Any]) -> Void) {
        guard let coordinator = watchLoanCoordinator else {
            warning(.watch, "Watch loan status query answered empty: no coordinator")
            return replyHandler([:])
        }
        let asked = Date()
        Task {
            let answer = await coordinator.statusAnswer()
            replyHandler(answer)
            let epoch = (answer[WatchLoanWireKey.phoneEpoch] as? NSNumber).map { "\($0.int64Value)" } ?? "none"
            info(.watch, "Watch loan status query answered in \(Int(Date().timeIntervalSince(asked) * 1000)) ms, epoch \(epoch)")
        }
    }

    /// The watch's Start screen asks for the pod, sensor and override facts before the user confirms.
    func answerStartFactsQuery(_ replyHandler: @escaping ([String: Any]) -> Void) {
        guard let coordinator = watchLoanCoordinator else { return replyHandler([:]) }
        Task {
            let facts = await coordinator.host.startFacts()
            guard let data = try? JSONEncoder().encode(facts) else { return replyHandler([:]) }
            replyHandler([WatchLoanStartFacts.replyKey: data])
        }
    }

    var isReachable: Bool { session?.isReachable ?? false }

    func sendLive(_ payload: [String: Any], failed: ((Error) -> Void)?) -> Bool {
        guard let session, session.activationState == .activated, session.isReachable else { return false }
        session.sendMessage(payload, replyHandler: nil) { error in
            warning(.watch, "Sending a watch loan message failed", error: error)
            failed?(error)
        }
        return true
    }

    func send(_ payload: [String: Any]) {
        guard let session, session.activationState == .activated else {
            warning(.watch, "Watch loan message not sent: no active watch session")
            return
        }
        guard session.isReachable else {
            session.transferUserInfo(payload)
            return
        }
        // the receiver drops duplicates, so a retry after a failed live send is safe
        session.sendMessage(payload, replyHandler: nil) { error in
            warning(.watch, "Sending a watch loan message failed; queued instead", error: error)
            session.transferUserInfo(payload)
        }
    }

    func sendNewest(_ payloads: [[String: Any]], key: String) {
        guard let session, session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        session.outstandingUserInfoTransfers.filter { $0.userInfo[key] != nil }.forEach { $0.cancel() }
        payloads.forEach { session.transferUserInfo($0) }
    }

    func sendUrgent(_ payload: [String: Any]) {
        guard let session, session.activationState == .activated else {
            warning(.watch, "Watch loan message not sent: no active watch session")
            return
        }
        // a complication transfer wakes the watch app; a plain one waits for its next wake
        let queue = {
            if session.isComplicationEnabled, session.remainingComplicationUserInfoTransfers > 0 {
                _ = session.transferCurrentComplicationUserInfo(payload)
            } else {
                _ = session.transferUserInfo(payload)
            }
        }
        guard session.isReachable else { return queue() }
        // the receiver drops duplicates, so a retry after a failed live send is safe
        session.sendMessage(payload, replyHandler: nil) { error in
            warning(.watch, "Sending a watch loan message failed; queued instead", error: error)
            queue()
        }
    }

    func cancelOutstandingLoanTransfers() {
        guard let session else { return }
        let loanTransfers = session.outstandingUserInfoTransfers.filter { transfer in
            WatchLoanWireKey.isLoanPayload(transfer.userInfo)
        }
        loanTransfers.forEach { $0.cancel() }
        if !loanTransfers.isEmpty { info(.watch, "Cancelled \(loanTransfers.count) queued watch loan messages") }
    }
}
