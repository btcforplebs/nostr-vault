import Foundation

/// A profile's one Followers number (Logen 2026-12-02: "Just use Vertex for
/// following numbers"). The header shows it and the list it opens repeats
/// it, so there is never a second, competing count.
///
/// Pure Foundation so MediaLogicTests can test it.
struct FollowerTotal: Equatable {
    let count: Int
    /// A lower bound: no Vertex answer, only one relay's COUNT, your own
    /// ledger or the lists streamed so far. Shown with "+".
    let partial: Bool

    /// "1.3k" or "900+".
    var text: String { FollowerTotal.short(count) + (partial ? "+" : "") }

    /// Vertex counts follow lists from across Nostr once per follower, so its
    /// answer is whole. Without it, the largest of the relay COUNT, your own
    /// ledger and the lists streamed so far stands in, as a lower bound.
    /// Never less than the rows the follower list holds (`listed`), so the
    /// list never shows more people than the number it was opened from.
    /// Nil when nothing is known, so the header shows "—".
    static func pick(vertex: Int?, relayCount: Int?, ledger: Int?, streamed: Int?, listed: Int) -> FollowerTotal? {
        if let vertex { return FollowerTotal(count: max(vertex, listed), partial: false) }
        guard let known = [relayCount, ledger, streamed, listed].compactMap({ $0 }).max(), known > 0 else { return nil }
        return FollowerTotal(count: known, partial: true)
    }

    /// The one Following number: Vertex's `follows` when it answers, else
    /// the contact list's length (`listed`, nil until it is read). Both are
    /// whole, so neither gets "+". Never less than the list's rows.
    static func following(vertex: Int?, listed: Int?) -> FollowerTotal? {
        guard let known = [vertex, listed].compactMap({ $0 }).max() else { return nil }
        return FollowerTotal(count: known, partial: false)
    }

    /// The same short form the rest of the profile uses.
    static func short(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fk", Double(n) / 1_000) }
        return "\(n)"
    }

    /// The line under either list tab when it holds fewer people than the
    /// number: "Showing 100 of 1.3k". Nil when they match.
    static func showingLine(listed: Int, total: FollowerTotal?) -> String? {
        guard let total, listed < total.count else { return nil }
        return "Showing \(short(listed)) of \(total.text)"
    }
}
