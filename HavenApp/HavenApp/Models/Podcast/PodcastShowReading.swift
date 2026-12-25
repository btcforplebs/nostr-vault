import Foundation

/// What reading one of your shows found, and what may be done with it. A
/// show that couldn't be read is never an empty one: saving it as new would
/// replace it and give it another ID (NV_HIDDEN_BUG_HUNT_APPLE_PAGES 14).
enum PodcastShowReading: Equatable {
    /// Out on a relay: edit this copy.
    case found(PodcastShowOriginal)
    /// Never published: a show whose setup wasn't finished.
    case notOut
    /// It may exist, but it couldn't be read. Not editable now.
    case unread

    /// No 10154 came back. `answered`: relays that answered; `confirmedNone`:
    /// every relay asked did. One is enough only for a show whose unfinished
    /// setup is on this device (`hasDraft`): with nothing here, a relay that
    /// is down may be the one holding the show. `listed`:
    /// whether your list of shows names it, nil when that couldn't be read
    /// (it is listed only once it is out). `known`: this device has seen it out.
    static func missing(answered: Int, confirmedNone: Bool, hasDraft: Bool, listed: Bool?, known: Bool) -> PodcastShowReading {
        (confirmedNone || (hasDraft && answered > 0)) && listed == false && !known ? .notOut : .unread
    }

    /// The show key's kind 0 didn't come back. It has none only when every
    /// relay that holds the show said so; else a save would replace it unseen.
    static func hasNoProfile(showFrom: Set<String>, profileAnsweredBy: Set<String>, ahead: Bool) -> Bool {
        !ahead && !showFrom.isEmpty && showFrom.isSubset(of: profileAnsweredBy)
    }
}
