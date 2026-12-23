import Foundation

/// A list signed here that the vault holds and no relay took yet
/// (RESEARCH/NV_REFUSED_FOLLOW_LISTS_APPLE_WEB_2026_12_23.md). It is sent
/// again only while no other device has changed the list since the one it was
/// built on, so it never replaces their change.
struct UnsentList: Codable {
    let event: NostrEvent
    /// The date of the list on the relays it was built on; 0: there was none.
    /// Not `event`'s own date: with this device's clock ahead, a list made
    /// later on another device can still be dated before `event`.
    let builtOn: Int64
    /// The unsent lists signed here before it, by id: a relay that takes one
    /// of those late has no other device's change.
    let includes: [String]
    /// That relay list's tags, when every change since is a follow or
    /// unfollow tap: those go on top of a newer list instead of being given
    /// up (Logen 2026-12-03, FollowSendRetry). Nil once a restore, merge or
    /// nuclear unfollow is in it: that is dropped or sent whole.
    let tappedFrom: [[String]]?

    /// `was`: the list unsent so far. Built on that one, this keeps its base,
    /// as the relays never had that list either. `tap`: a follow or unfollow.
    init(_ event: NostrEvent, on base: NostrEvent?, was: UnsentList? = nil, tap: Bool = false) {
        self.event = event
        includes = was.map { $0.includes + [$0.event.id] } ?? []
        if let was, was.event.id == base?.id {
            builtOn = was.builtOn
            tappedFrom = tap ? was.tappedFrom : nil
        } else {
            builtOn = base?.created_at ?? 0
            tappedFrom = tap ? base?.tags ?? [] : nil
        }
    }

    /// Whether `newest`, the newest copy the relays sent, is a change made
    /// elsewhere since.
    func isReplaced(by newest: NostrEvent?) -> Bool {
        guard let newest, newest.id != event.id, !includes.contains(newest.id) else { return false }
        return newest.created_at > builtOn
    }

    /// `tags`, a list made on `newest`, with the unsent taps on top when
    /// `newest` replaced this list; else `tags` as they are.
    func puttingTaps(on newest: NostrEvent?, tags: [[String]]) -> [[String]] {
        guard let tappedFrom, isReplaced(by: newest) else { return tags }
        return ListMerge.contactEdit(base: tags, before: tappedFrom, after: event.tags)
    }

    enum Check: Equatable {
        case send
        /// Not enough relays answered to know.
        case wait
        case replaced
    }

    /// Whether it may be sent again. `base`: what an edit made now would
    /// build on (ListMerge), so "enough answered" is the same rule. One relay
    /// with a newer list is enough to stop.
    func check(newest: NostrEvent?, base: ListMerge.EditBase<NostrEvent>) -> Check {
        if isReplaced(by: newest) { return .replaced }
        switch base {
        case .list, .none: return .send
        case .unknown, .noRelayList: return .wait
        }
    }

    /// How Send again went.
    enum SendAgain: Equatable {
        case sent, notSent, replaced, unknown, otherAccount
    }

    static let notSentMessage = "Your vault has it, but no relay took it yet"

    static func message(_ result: SendAgain, kind: Int) -> String {
        let name = ListShrinkRule.name(kind)
        switch result {
        case .sent: return "Sent."
        case .notSent: return notSentMessage
        case .replaced: return "Your \(name) changed on another device since, so this version wasn't sent. It's still in List backups."
        case .unknown: return "Not enough of your relays answered, so your newest \(name) can't be checked. Nothing was sent. Try again in a moment."
        case .otherAccount: return "This list belongs to another account. Switch to it first."
        }
    }
}
