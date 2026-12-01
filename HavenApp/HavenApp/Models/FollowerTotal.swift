import Foundation

/// Every follower of a profile, inside your web or not: the "M total" half of
/// the header's "N in your web · M total" (Logen 2026-12-01). The header's
/// own number stays in-web only; this one says how many there are in all, so
/// a profile does not look smaller than other apps show it.
///
/// Pure Foundation so MediaLogicTests can test it.
struct FollowerTotal: Equatable {
    let count: Int
    /// A lower bound: no Vertex answer, only one relay's COUNT or the lists
    /// streamed so far. Shown with "+".
    let partial: Bool

    /// Vertex counts follow lists from across Nostr once per follower, so its
    /// answer is whole. Without it, the largest relay COUNT or the lists
    /// streamed so far stand in, as a lower bound. Never less than the
    /// in-web number shown beside it (`inside`): everyone in your web is also
    /// in the total. Nil when nothing is known, so the header leaves M out.
    static func pick(vertex: Int?, relayCount: Int?, streamed: Int?, inside: Int) -> FollowerTotal? {
        if let vertex { return FollowerTotal(count: max(vertex, inside), partial: false) }
        guard let known = [relayCount, streamed].compactMap({ $0 }).max(), known > 0 else { return nil }
        return FollowerTotal(count: max(known, inside), partial: true)
    }
}
