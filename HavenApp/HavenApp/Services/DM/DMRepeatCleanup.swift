import Foundation

/// Takes out the copies older builds saved when one message came in several
/// gift wraps (`DMRepeat`). Done on the chats as they are read from disk; the
/// file keeps its copies until the cleaned chats have replaced it in one
/// write, so a crash or a full disk in between loses nothing.
enum DMRepeatCleanup {
    /// Removes the later copies in each chat and returns their wrap ids, which
    /// must not be opened again. The first copy stays, with its place.
    /// It takes over the reply link and custom emoji if only a later one has
    /// them: builds before those were saved left them out.
    /// Reactions, replies and opened media are kept by the message, not the
    /// copy, so they stay too.
    static func run(_ conversations: inout [DMConversation]) -> Set<String> {
        var removed = Set<String>()
        for c in conversations.indices {
            var messages = conversations[c].messages
            var first: [String: Int] = [:]
            var extra = Set<Int>()
            for (i, message) in messages.enumerated() {
                guard let id = certainId(message) else { continue }
                if let kept = first[id] {
                    guard isSame(messages[kept], message) else { continue }
                    if messages[kept].replyTo?.isEmpty ?? true { messages[kept].replyTo = message.replyTo }
                    if messages[kept].emoji?.isEmpty ?? true { messages[kept].emoji = message.emoji }
                    extra.insert(i)
                } else {
                    first[id] = i
                }
            }
            guard !extra.isEmpty else { continue }
            conversations[c].unreadCount = unread(conversations[c].unreadCount, in: messages, without: extra)
            conversations[c].messages = messages.enumerated().filter { !extra.contains($0.offset) }.map(\.element)
            // Never an id that a kept message or reaction still goes by.
            let kept = Set(conversations[c].messages.map(\.id)).union(conversations[c].reactionWrapIds)
            removed.formUnion(Set(extra.map { messages[$0].id }).subtracting(kept))
        }
        return removed
    }

    /// The id this app worked out from the message itself. Nil, so left alone:
    /// kind 4, messages saved before the id was, and your own still sending or
    /// not sent.
    private static func certainId(_ m: DMMessage) -> String? {
        guard !m.isNIP04, m.sendState == nil, let id = m.rumorId?.lowercased(),
              id.count == 64, id.allSatisfy(\.isHexDigit) else { return nil }
        return id
    }

    /// The id already covers these; a saved file that disagrees is not trusted.
    private static func isSame(_ a: DMMessage, _ b: DMMessage) -> Bool {
        a.senderPubkey == b.senderPubkey && a.timestamp == b.timestamp && a.content == b.content && a.isFromMe == b.isFromMe
    }

    /// The unread messages are the newest `count` received; copies among them don't count.
    private static func unread(_ count: Int, in messages: [DMMessage], without extra: Set<Int>) -> Int {
        let newest = messages.indices.reversed().lazy.filter { !messages[$0].isFromMe }.prefix(max(count, 0))
        return newest.filter { !extra.contains($0) }.count
    }
}
