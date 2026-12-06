import Foundation

/// Waits for one show event's broadcast to land: `.accepted` once any relay
/// says OK (or "duplicate:"), `.refused` once every relay has answered
/// without taking it, or after `cap` seconds with no answer (a relay that
/// never connects never reports). "Your show is out" waits for this on each
/// show event (Tao, F4 follow-up 3). Feed `record` to the broadcast's
/// `onRelayResult`; results arrive on the main thread.
@MainActor
final class ShowKeyRelayOK {
    private var tally: BroadcastTally
    private var waiter: CheckedContinuation<BroadcastTally.Outcome, Never>?

    /// `relays`: the ones the broadcast goes to. Repeats and unparseable
    /// URLs are left out of the count: they never answer on their own.
    init(relays: [String]) {
        tally = BroadcastTally(relayCount: Set(relays.filter { URL(string: $0) != nil }).count)
    }

    nonisolated func record(relay: String, success: Bool, message: String) {
        MainActor.assumeIsolated {
            if tally.record(relay: relay, success: success, message: message) != nil { finish() }
        }
    }

    func outcome(cap: TimeInterval = 30) async -> BroadcastTally.Outcome {
        if let decided = tally.outcome { return decided }
        return await withCheckedContinuation { c in
            waiter = c
            DispatchQueue.main.asyncAfter(deadline: .now() + cap) { [weak self] in
                MainActor.assumeIsolated { self?.finish() }
            }
        }
    }

    private func finish() {
        guard let c = waiter else { return }
        waiter = nil
        c.resume(returning: tally.outcome ?? .refused)
    }
}
