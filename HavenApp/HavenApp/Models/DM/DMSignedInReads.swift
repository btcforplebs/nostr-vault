import Foundation

/// DM-read connections a relay has let in after a remote signer signed, kept
/// open between fetches.
///
/// A sign-in counts for one connection. Each fetch used to dial again and
/// close after 8 s, so a relay like auth.nostr1.com asked for another "Sign
/// in now" on every fetch (#1744). The next fetch now reads on the
/// connection already signed in. Nothing here signs or asks for a signature.
///
/// Free of app types so `MediaLogicTests` compiles it.
struct DMSignedInReads<Connection> {
    private var open: [String: Connection] = [:]

    var isEmpty: Bool { open.isEmpty }

    private static func key(_ account: String, _ url: String) -> String {
        "\(account)|\(DMReadAuth.relayKey(url))"
    }

    /// Keeps `connection` for the next fetch. Returns the one it replaces,
    /// for the caller to close.
    mutating func keep(_ connection: Connection, account: String, url: String) -> Connection? {
        open.updateValue(connection, forKey: Self.key(account, url))
    }

    /// The signed-in connection for this account and relay, handed over: the
    /// caller keeps it again when its read ends.
    mutating func take(account: String, url: String) -> Connection? {
        open.removeValue(forKey: Self.key(account, url))
    }

    /// Forgets the connections that match (their socket died).
    mutating func forget(where matches: (Connection) -> Bool) {
        open = open.filter { !matches($0.value) }
    }

    /// Hands every connection back to be closed.
    mutating func removeAll() -> [Connection] {
        defer { open = [:] }
        return Array(open.values)
    }
}
