import Foundation

/// How each media server last said no to a blob's upload, so a waiting post
/// can tell "every server refused or lost this file" from "no server answered",
/// and a server that just decided isn't sent the same file again in the same
/// try. `uploadToServer` and the BUD-06 preflight record; `clear` starts afresh.
final class BlossomRefusals: @unchecked Sendable {
    static let shared = BlossomRefusals()

    private let lock = NSLock()
    private var bySha: [String: [String: ServerRefusal]] = [:]

    /// `reason`: the server's words with its no (BUD-01 `X-Reason`).
    /// `lost`: it said "stored" but doesn't have the file.
    func record(sha256: String, server: String, status: Int, reason: String? = nil, lost: Bool = false) {
        let words = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        let refusal = ServerRefusal(server: server, status: status, reason: words?.isEmpty == false ? words : nil, lost: lost)
        lock.withLock { bySha[sha256, default: [:]][server] = refusal }
    }

    func clear(sha256: String) {
        lock.withLock { bySha[sha256] = nil }
    }

    /// The servers that refused or lost the file in a try that ended moments
    /// ago. Counted from the last answer: a big video can take one server
    /// minutes longer than the next. An older try is forgotten here, so its
    /// answers never mix with a new one's.
    func justNow(sha256: String, now: Date = Date()) -> [ServerRefusal] {
        lock.withLock {
            let decided = (bySha[sha256] ?? [:]).values.filter(\.isFinal)
            if decided.contains(where: { now.timeIntervalSince($0.at) <= ServerRefusal.justNow }) { return Array(decided) }
            bySha[sha256] = nil
            return []
        }
    }

    /// `servers` without those: the ones worth sending the file to now.
    func worthAsking(_ servers: [String], sha256: String) -> [String] {
        let decided = Set(justNow(sha256: sha256).map(\.server))
        return servers.filter { !decided.contains($0) }
    }
}
