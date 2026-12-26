import Foundation

/// Whether an article, recipe or poll really went out. The composer closes
/// and drops its draft only once a relay has taken the post
/// (NV_HIDDEN_BUG_HUNT_APPLE_MEDIA 14).
@MainActor
enum PostLanding {
    /// Where the post goes; `counts` says whose OK means "posted". The
    /// owner's own vault is one: it stores the post, sends it on and keeps trying for days
    /// (haven-go blast_pending.go), so the owner can post offline. For any
    /// other account it only stores the post and never sends it, so an
    /// outside relay has to take it. `ownVault`: this device's relay, nil
    /// while it isn't running.
    static func relays(outside: [String], ownVault: String?, vaultSendsForAuthor: Bool,
                       isLoopback: (String) -> Bool) -> [String] {
        var seen = Set<String>()
        var out = outside.filter { !isLoopback($0) && seen.insert($0).inserted }
        if vaultSendsForAuthor, let ownVault, seen.insert(ownVault).inserted { out.append(ownVault) }
        return out
    }

    /// Whether `relay`'s OK means "posted". A Vault written to with
    /// `?pulled=1` (the owner's, in another account's list) keeps a copy and
    /// never sends it on, so nobody would get the post.
    static func counts(_ relay: String) -> Bool { !PulledInjection.marks(relay) }

    /// Sends to `relays` and waits for the first that `counts` to take it.
    /// Only then does `keep` run (the local copy, the tagged people's inboxes), so a post
    /// nobody got never looks posted here.
    static func deliver(to relays: [String], cap: TimeInterval = 30,
                        broadcast: ([String], @escaping (String, Bool, String) -> Void) -> Void,
                        keep: () -> Void) async -> Bool {
        let landed = ShowKeyRelayOK(relays: relays.filter(counts))
        broadcast(relays) { relay, success, message in
            guard counts(relay) else { return }
            landed.record(relay: relay, success: success, message: message)
        }
        guard await landed.outcome(cap: cap) == .accepted else { return false }
        keep()
        return true
    }
}

/// A post no relay took, held by its open composer. Trying again with
/// nothing changed sends the same signed event, so a relay that took it late
/// doesn't end up with the post twice.
struct UntakenPost<Form: Equatable, Event> {
    /// After this a new copy is signed: the old one's date is stale.
    static var keepFor: TimeInterval { 600 }

    let form: Form
    let event: Event
    let at: Date

    func event(for form: Form, now: Date = Date()) -> Event? {
        form == self.form && now.timeIntervalSince(at) < Self.keepFor ? event : nil
    }
}
