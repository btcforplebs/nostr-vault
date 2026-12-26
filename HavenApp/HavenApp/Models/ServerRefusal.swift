import Foundation

/// A media server that answered an upload with a no, or said it stored the
/// file and then didn't have it (`lost`). Android `ServerRefusal`.
struct ServerRefusal: Codable, Equatable {
    /// The address as the media server list spells it.
    let server: String
    /// The HTTP code; 404 for a lost file.
    let status: Int
    /// The server's own words (`X-Reason`), when it gave any.
    var reason: String?
    var lost = false
    var at = Date()

    var host: String { URL(string: server)?.host ?? server }

    /// The server is up and has decided: sending it the file again straight
    /// away gets the same answer.
    var isFinal: Bool { lost || MediaPostRetry.isPermanentRefusal(status: status) }

    /// How long after its last answer a try still counts as this one.
    static let justNow: TimeInterval = 2 * 60

    /// "a", "a and b", "a, b and c".
    static func names(_ hosts: [String]) -> String {
        guard hosts.count > 1, let last = hosts.last else { return hosts.first ?? "" }
        return hosts.dropLast().joined(separator: ", ") + " and " + last
    }

    /// Every server and what it did with the file: the ones that lost it in
    /// one sentence, then each refusal in its own words.
    static func answers(_ refusals: [ServerRefusal]) -> String {
        var sentences: [String] = []
        let lost = refusals.filter(\.lost).map(\.host)
        if !lost.isEmpty {
            sentences.append("\(names(lost)) said \(lost.count == 1 ? "it" : "they") stored the file, but it isn't there.")
        }
        for refusal in refusals where !refusal.lost {
            sentences.append("\(refusal.host) refused the file (HTTP \(refusal.status)\(refusal.reason.map { ": \($0)" } ?? "")).")
        }
        return sentences.joined(separator: " ")
    }
}
