import Foundation

/// The background profile lookup asked only the reader's own relays and the
/// index relays, so someone who publishes their profile only to their own
/// relays (their kind 10002 write list) was never seen updated (Logen
/// 2026-12-16). This adds those write relays to the batch, for people whose
/// relay list is known, bounded so a long batch can't fan out to every relay
/// on the network.
enum ProfileOutboxBatch {
    /// Write relays tried per person, from the front of their list.
    static let perPerson = 2
    /// Extra relays one batch may add.
    static let maxRelays = 8

    /// Extra relay -> the people to ask it about. A person whose write
    /// relays include one already asked is covered and left out; loopback,
    /// private and non-wss relays are skipped. The relays that cover the most
    /// people go first; ties keep the order they were first named.
    static func plan(pubkeys: [String], outbox: [String: [String]], alreadyAsked: [String]) -> [(relay: String, pubkeys: [String])] {
        let asked = Set(alreadyAsked.map(key))
        var order: [String] = []
        var url: [String: String] = [:]
        var who: [String: [String]] = [:]
        for pubkey in pubkeys {
            let writes = (outbox[pubkey] ?? []).filter(isPublicWss)
            guard !writes.isEmpty, !writes.contains(where: { asked.contains(key($0)) }) else { continue }
            var seen = Set<String>()
            for relay in writes where seen.insert(key(relay)).inserted {
                if seen.count > perPerson { break }
                let k = key(relay)
                if who[k] == nil { order.append(k); url[k] = relay.trimmingCharacters(in: .whitespacesAndNewlines) }
                who[k, default: []].append(pubkey)
            }
        }
        let ranked = order.enumerated()
            .sorted { (who[$0.element]!.count, -$0.offset) > (who[$1.element]!.count, -$1.offset) }
            .prefix(maxRelays)
        return ranked.map { (relay: url[$0.element]!, pubkeys: who[$0.element]!) }
    }

    static func key(_ url: String) -> String {
        var k = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while k.hasSuffix("/") { k.removeLast() }
        return k
    }

    static func isPublicWss(_ relay: String) -> Bool {
        guard let parsed = URL(string: relay.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsed.scheme?.lowercased() == "wss",
              let host = parsed.host?.lowercased(), !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".local") || host == "::1" || host == "0.0.0.0" { return false }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 {
            switch (octets[0], octets[1]) {
            case (127, _), (10, _), (192, 168), (169, 254), (0, _), (172, 16...31), (100, 64...127): return false
            default: return true
            }
        }
        return true
    }
}
