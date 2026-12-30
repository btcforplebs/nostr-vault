import Foundation

/// A post started from the Relays feed: sent to exactly the relays that
/// feed was reading when Post was tapped (plan §2e). Not `postEvent`, which
/// also writes the local relay / Vault, home vault, browser relay and tagged
/// people's inboxes, and not the Blastr list: "only those relays" (Logen,
/// Q3: no Vault copy). When one of them is the owner's own vault, it stores the
/// post without blasting it (`OwnVaultAddress`).
/// Android twin: publishFireAndForget(event, relays) from ComposeNoteViewModel.
@MainActor
enum StrictRelayPost {
    /// What the picked relays said.
    struct Result {
        let accepted: Bool
        /// Each relay that refused or never answered, and why.
        let refusals: [(relay: String, reason: String)]

        /// "None of the picked relays took it" with each relay's reason.
        var failureMessage: String {
            let why = refusals.map { "\(RelaysFeedSelection.host($0.relay)): \($0.reason.isEmpty ? "refused" : $0.reason)" }
            return (["None of the picked relays took it. Your draft is kept."] + why).joined(separator: "\n")
        }
    }

    /// Sends `event` to `relays` and reports once: accepted as soon as one
    /// relay says OK (or already has it), refused when every one has said no
    /// or timed out. No relays at all is refused, never the normal fan-out.
    static func send(_ event: NostrEvent, to relays: [String], nostrService: NostrService,
                     completion: @escaping (Result) -> Void) {
        // Never out without its mark: a Vault would send it on.
        guard PickedOnlyMark.isOn(event.tags) else {
            completion(Result(accepted: false, refusals: relays.map { ($0, "not sent, post it again") }))
            return
        }
        var tally = BroadcastTally(relayCount: relays.count)
        guard tally.outcome == nil else {
            completion(Result(accepted: false, refusals: []))
            return
        }
        var refusals: [(relay: String, reason: String)] = []
        let raw = rawDict(event)
        let config = ConfigService.shared.config
        for relay in relays {
            // Your own vault stores the post without blasting it. Answers are
            // counted and shown under the relay as it was picked.
            let address = OwnVaultAddress.sending(to: relay, config: config)
            nostrService.broadcastRawEvent(raw, to: [address]) { _, success, message in
                if !success && !message.lowercased().hasPrefix("duplicate:") { refusals.append((relay, message)) }
                switch tally.record(relay: relay, success: success, message: message) {
                case .accepted?: completion(Result(accepted: true, refusals: refusals))
                case .refused?: completion(Result(accepted: false, refusals: refusals))
                case nil: break
                }
            }
        }
    }

    /// Whether any of `relays` took it. A relay that neither answers nor fails
    /// (a dial that hangs) counts as no after `deadline`.
    static func accepted(_ event: NostrEvent, by relays: [String], nostrService: NostrService,
                         deadline: TimeInterval = 45) async -> Bool {
        await withCheckedContinuation { continuation in
            var waiting = true
            func finish(_ accepted: Bool) {
                guard waiting else { return }
                waiting = false
                continuation.resume(returning: accepted)
            }
            send(event, to: relays, nostrService: nostrService) { finish($0.accepted) }
            DispatchQueue.main.asyncAfter(deadline: .now() + deadline) { finish(false) }
        }
    }

    static func rawDict(_ event: NostrEvent) -> [String: Any] {
        ["id": event.id, "pubkey": event.pubkey, "created_at": event.created_at, "kind": event.kind,
         "tags": event.tags, "content": event.content, "sig": event.sig]
    }
}
