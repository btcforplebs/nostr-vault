import Foundation

/// Why a feed that posts only to its own relays opens no composer.
struct PostRefusal: Equatable {
    let title: String
    let message: String
}

/// Where Post goes in the Relays feed: to the picked relays alone, never to
/// your usual ones, whichever way it was asked for. The Groups feed's rule is
/// `GroupsFeedPost`; `NewPost` asks the right one. Pure, so `MediaLogicTests`
/// compiles it. Android twin: `postAction` in `FeedScreen.kt`.
enum RelaysFeedPost: Equatable {
    /// Every picked relay, one on Never Connect too: the composer names it (`summary`).
    case only([String])
    /// Nothing picked yet: the picker opens instead.
    case pickFirst
    /// Every picked relay is on Never Connect.
    case neverConnect(count: Int)

    static func from(picked: [String], isBlocked: (String) -> Bool) -> RelaysFeedPost {
        if picked.isEmpty { return .pickFirst }
        return picked.allSatisfy(isBlocked) ? .neverConnect(count: picked.count) : .only(picked)
    }

    var refusal: PostRefusal? {
        guard case .neverConnect(let count) = self else { return nil }
        return PostRefusal(
            title: count == 1 ? "This relay is on Never Connect" : "These relays are on Never Connect",
            message: "A post from Relays goes only to the relays you picked. Take one off the list in Settings, under Relays, or pick another relay."
        )
    }

    /// The composer's line: where the post goes, and which of its relays can't take it.
    static func summary(_ relays: [String], expanded: Bool, isBlocked: (String) -> Bool) -> String {
        if relays.isEmpty { return "No relays picked: this post can't be sent" }
        let hosts = relays.filter { !isBlocked($0) }.map(RelaysFeedSelection.host)
        let blocked = relays.filter(isBlocked).map(RelaysFeedSelection.host)
        let never = blocked.joined(separator: ", ") + (blocked.count == 1 ? " is" : " are") + " on Never Connect"
        if hosts.isEmpty { return never + ": this post can't be sent" }
        let to = hosts.count <= 2 || expanded
            ? "Posting only to " + hosts.joined(separator: ", ")
            : "Posting only to \(hosts[0]), \(hosts[1]) and \(hosts.count - 2) more"
        return blocked.isEmpty ? to : to + ". " + never + " and won't get it."
    }
}
