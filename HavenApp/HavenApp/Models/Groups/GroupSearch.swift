import Foundation

/// Messages search over one joined group: its name, then the messages of it
/// already on this device. Pure and local, as `DMSearch`: nothing is asked of
/// a relay and the typed words stay here. Tested in MediaLogicTests.
enum GroupSearch {
    enum Match: Equatable {
        /// The group's own name has the words.
        case name
        /// The newest message with the words, as it reads in the chat.
        case message(GroupMessage, text: String)
    }

    /// The words of a message: @names and "Post" instead of codes, and no photo
    /// or video link, whose random letters would match ordinary words.
    static func words(_ m: GroupMessage, name: (String) -> String?) -> String {
        let text = DMAttachment.split(m.content, withVideos: true, types: m.mediaTypes).text
        return MessageLinks.readable(text, names: MessageMentions.names(in: text, lookup: name))
    }

    /// How the group matches `query`, or nil. `messages` are oldest first.
    /// `isShown` is false for a message folded in its chat (GroupWebFold):
    /// one of those never matches, so its words don't show past Reveal.
    static func match(_ query: String, name: String, messages: [GroupMessage],
                      profileName: (String) -> String?, isShown: (GroupMessage) -> Bool) -> Match? {
        let q = DMSearch.normalizedQuery(query)
        guard !q.isEmpty else { return nil }
        if DMSearch.nameMatches(query, names: [name]) { return .name }
        for m in messages.reversed() {
            let text = words(m, name: profileName)
            if DMSearch.fold(text).contains(q), isShown(m) { return .message(m, text: text) }
        }
        return nil
    }
}
