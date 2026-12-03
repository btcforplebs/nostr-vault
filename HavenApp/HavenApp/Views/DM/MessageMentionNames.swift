import Foundation

extension MessageMentions {
    /// The names held in the profile cache for the people `text` mentions.
    /// Nothing is fetched: a stranger stays a stub (see MessageMentions).
    static func known(in text: String, profiles: [String: FeedProfile]) -> [String: String] {
        names(in: text) { profiles[$0]?.bestName }
    }
}
