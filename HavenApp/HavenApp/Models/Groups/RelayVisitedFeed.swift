import Foundation

/// A relay's special feed shown in the Relays feed, and the relays picked
/// there before it (`RelayFeedVisit`). Pure, so `MediaLogicTests` compiles it.
struct RelayVisitedFeed: Codable, Equatable {
    let account: String
    let url: String
    /// "Popular · Trailhead".
    let title: String
    /// The relays you had picked.
    let before: [String]

    /// The visit after opening `url`, given the one before it: going from
    /// feed to feed still leads back to your own relays.
    static func opening(_ url: String, title: String, account: String, picked: [String], last: RelayVisitedFeed?) -> RelayVisitedFeed {
        let before = last.map { $0.isOn(account: account, picked: picked) ? $0.before : picked } ?? picked
        return RelayVisitedFeed(account: account, url: url, title: title, before: before)
    }

    func isOn(account: String, picked: [String]) -> Bool { self.account == account && picked == [url] }
}
