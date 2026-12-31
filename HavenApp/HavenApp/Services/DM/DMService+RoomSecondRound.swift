import Foundation

/// A group-chat message's relay answers, and its second round (DMRelayRefresh
/// rules 2 and 7, issue 4529): when a member's relays all fail, their list
/// is looked up fresh once and their same signed wrap goes to the relays not
/// tried yet. Members who already have the message are not sent to again.
extension DMService {
    /// Sends each member's wrap to their relays and starts the wait
    /// (`roomDeliveries[messageId]` is already filed).
    func beginRoomDelivery(_ messageId: String, to relays: [(member: String, relays: [String])]) {
        guard let pending = roomDeliveries[messageId] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + DMDelivery.deadline) { [weak self] in
            Task { @MainActor in self?.recordRoomDelivery(messageId, member: nil, accepted: false) }
        }
        sendRoom(messageId, to: relays, round: 1, publish: pending.publish)
        if let outcome = pending.tally.outcome { roomDecided(messageId, outcome) }
    }

    private func sendRoom(_ messageId: String, to relays: [(member: String, relays: [String])], round: Int,
                          publish: (String, String, @escaping (Bool) -> Void) -> Void) {
        for (member, urls) in relays {
            for relayURL in urls {
                publish(member, relayURL) { [weak self] accepted in
                    Task { @MainActor in self?.recordRoomDelivery(messageId, member: member, accepted: accepted, round: round) }
                }
            }
        }
    }

    /// One of `member`'s relays answered (for the round it was sent in), or
    /// the deadline passed (`member` nil), which also ends any second round.
    private func recordRoomDelivery(_ messageId: String, member: String?, accepted: Bool, round: Int = 0) {
        guard var pending = roomDeliveries[messageId] else { return }
        let outcome: DMRoomDelivery.Outcome?
        if let member {
            guard round == pending.round, pending.lookingUp == nil else { return }
            outcome = pending.tally.record(member, accepted: accepted)
        } else {
            outcome = pending.tally.expire() ?? pending.lookingUp
            pending.round = 2
            pending.lookingUp = nil
        }
        roomDeliveries[messageId] = pending
        if let outcome { roomDecided(messageId, outcome) }
    }

    /// A round ended. The first one missing someone starts the second, for
    /// them alone; anything else is final.
    private func roomDecided(_ messageId: String, _ outcome: DMRoomDelivery.Outcome) {
        guard var pending = roomDeliveries[messageId] else { return }
        guard case .failed(let missed, _) = outcome, pending.round == 1 else { return settleRoom(messageId, outcome) }
        pending.round = 2
        pending.lookingUp = outcome
        roomDeliveries[messageId] = pending
        let first = pending
        Task { @MainActor [weak self] in
            let more = await withTaskGroup(of: (String, [String]).self) { group in
                for member in missed {
                    group.addTask {
                        (member, await DMRelayListDates.shared.untriedRelays(for: member, tried: first.tried[member] ?? []))
                    }
                }
                var out: [(member: String, relays: [String])] = []
                for await found in group { out.append(found) }
                return out
            }
            // Gone or no longer looking up: the deadline already ended it.
            guard let self, var now = self.roomDeliveries[messageId], now.lookingUp != nil else { return }
            now.lookingUp = nil
            let any = more.contains { !$0.relays.isEmpty }
            if any {
                let counts = Dictionary(uniqueKeysWithValues: more.map { ($0.member, $0.relays.count) })
                let earlier = Dictionary(uniqueKeysWithValues: missed.map {
                    ($0, (relays: first.theirs[$0] ?? 0, why: first.tally.reason(for: $0) ?? DMDelivery.timedOut))
                })
                now.tally = DMRoomDelivery(relayCounts: missed.map { ($0, counts[$0] ?? 0) }, earlier: earlier)
                for (member, relays) in more { now.tried[member, default: []] += relays }
            }
            self.roomDeliveries[messageId] = now
            guard any else { return self.settleRoom(messageId, outcome) }
            self.sendRoom(messageId, to: more, round: 2, publish: now.publish)
        }
    }
}
