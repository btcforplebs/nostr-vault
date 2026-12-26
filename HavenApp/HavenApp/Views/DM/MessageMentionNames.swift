import Foundation

extension MessageMentions {
    /// The names held in the profile cache for the people `text` mentions
    /// (a bare npub too) and the authors its links name.
    /// Nothing is fetched: a stranger stays a stub (see MessageMentions).
    static func known(in text: String, profiles: [String: FeedProfile]) -> [String: String] {
        MessageLinks.names(in: text) { profiles[$0]?.bestName }
    }
}

extension MessagePreview {
    /// A message's one line, with the names already in the profile cache.
    static func text(_ content: String, replyTo: String? = nil, types: [String: String] = [:],
                     profiles: [String: FeedProfile]) -> String {
        text(content, replyTo: replyTo, types: types, names: MessageMentions.known(in: content, profiles: profiles))
    }
}

// The reply bars and quotes call these: the same line, with the names already known.
extension GroupReply {
    @MainActor static func preview(_ content: String, replyTo: String?) -> String {
        preview(content, replyTo: replyTo, names: MessageMentions.known(in: content, profiles: NostrService.shared.profiles))
    }

    @MainActor static func preview(_ content: String) -> String { preview(content, replyTo: nil) }
}

extension DMReply {
    @MainActor static func preview(_ content: String, replyTo: String?) -> String { GroupReply.preview(content, replyTo: replyTo) }

    @MainActor static func preview(_ content: String) -> String { GroupReply.preview(content, replyTo: nil) }
}
