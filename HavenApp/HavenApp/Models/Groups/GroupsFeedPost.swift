import Foundation

/// Where Post goes in the Groups feed: to the relay on screen alone, or
/// nowhere. Never to your usual relays, whichever way it was asked for (the
/// button, the dock, a shortcut, the Mac's side bar). Pure, so
/// `MediaLogicTests` compiles it. Android twin: `GroupsFeedPost.kt`.
enum GroupsFeedPost: Equatable {
    case only(String)
    /// The relay on screen is on Never Connect.
    case neverConnect
    /// You have no group relay.
    case noRelay
    /// Your groups aren't in yet.
    case loading

    /// `relay` and `isKnown` as on `GroupsFeedStore.page`.
    static func from(relay: String?, isKnown: Bool, isBlocked: (String) -> Bool) -> GroupsFeedPost {
        guard let relay else { return isKnown ? .noRelay : .loading }
        return isBlocked(relay) ? .neverConnect : .only(relay)
    }

    /// With nowhere to go there is no Post button.
    var hasButton: Bool {
        if case .only = self { return true }
        return false
    }

    /// Asked for all the same (⌘N, the folded dock, the side bar): why there is no composer.
    var refusal: PostRefusal? {
        switch self {
        case .only: return nil
        case .neverConnect:
            return PostRefusal(title: "This relay is on Never Connect",
                               message: "A post from Groups goes only to the relay you have open. Take it off the list in Settings, under Relays, or open another relay.")
        case .noRelay:
            return PostRefusal(title: "No group relay yet",
                               message: "A post from Groups goes only to the relay you have open. Join a group first, or post from another feed.")
        case .loading:
            return PostRefusal(title: "Your groups are still loading",
                               message: "A post from Groups goes only to the relay you have open. Try again in a moment.")
        }
    }
}
