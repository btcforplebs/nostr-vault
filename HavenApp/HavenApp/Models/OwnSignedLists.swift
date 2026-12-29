import Foundation

/// The newest list of each kind this device signed since it started. A relay
/// may not send a list back for a while after taking it, and an edit built on
/// the copy it still sends would drop the change made just before.
struct OwnSignedLists {
    private var newest: [String: NostrEvent] = [:]

    private static func key(_ kind: Int, _ author: String) -> String { "\(kind):\(author.lowercased())" }

    mutating func note(_ event: NostrEvent) {
        let key = Self.key(event.kind, event.pubkey)
        if let held = newest[key], held.created_at > event.created_at { return }
        newest[key] = event
    }

    func held(kind: Int, author: String) -> NostrEvent? { newest[Self.key(kind, author)] }

    /// The newer of what the relays sent and the one signed here.
    func newer(than found: NostrEvent?, kind: Int, author: String) -> NostrEvent? {
        guard let held = held(kind: kind, author: author) else { return found }
        guard let found, found.created_at >= held.created_at else { return held }
        return found
    }
}
