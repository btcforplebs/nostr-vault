import Foundation
import Combine

struct DMConversation: Identifiable, Codable {
    let id: String  // counterparty hex pubkey
    var messages: [DMMessage]
    var unreadCount: Int
    /// Kind 7 reactions to its messages, by rumor id (nil before the first).
    var reactions: MessageReactionSet?

    var lastMessage: DMMessage? {
        messages.last
    }

    /// The gift wraps its reactions (and their deletes) came in: seen on launch, like message ids.
    var reactionWrapIds: [String] {
        reactions?.wrapIds ?? []
    }

    var hasNIP04Messages: Bool {
        messages.contains(where: { $0.isNIP04 })
    }

    enum CodingKeys: String, CodingKey {
        case id, messages, unreadCount, reactions
    }
}

/// One received message into the inbox list, done on a local copy so the
/// service assigns its published `conversations` once per message (each write
/// redraws every observer and resets the trust memo). Gives the same order as
/// the old append + sort + `sortConversations()`, without re-sorting.
enum DMConversationInsert {
    /// Adds `message` (not already in it) to conversation `id`, or starts that
    /// conversation, and moves it to its place in the newest-first list.
    /// Returns true when the conversation is new.
    @discardableResult
    static func add(_ message: DMMessage, unread: Bool, to id: String,
                    in list: inout [DMConversation]) -> Bool {
        let index: Int
        let isNew: Bool
        if let idx = list.firstIndex(where: { $0.id == id }) {
            let at = messageIndex(for: message, in: list[idx].messages)
            list[idx].messages.insert(message, at: at)
            if unread { list[idx].unreadCount += 1 }
            index = idx
            isNew = false
        } else {
            list.append(DMConversation(id: id, messages: [message], unreadCount: unread ? 1 : 0))
            index = list.count - 1
            isNew = true
        }
        reposition(&list, at: index)
        return isNew
    }

    /// Where `message` goes in oldest-first `messages`: after every message
    /// at or before its time, as a stable sort after appending would put it.
    static func messageIndex(for message: DMMessage, in messages: [DMMessage]) -> Int {
        var i = messages.count
        while i > 0, messages[i - 1].timestamp > message.timestamp { i -= 1 }
        return i
    }

    private static func time(_ c: DMConversation) -> Date { c.lastMessage?.timestamp ?? .distantPast }

    /// Moves the changed conversation at `index` to where a stable
    /// newest-first sort would put it. If the rest is out of order (it
    /// should not be), sorts the whole list as `sortConversations()` did.
    static func reposition(_ list: inout [DMConversation], at index: Int) {
        let moved = list.remove(at: index)
        let key = time(moved)
        var place = 0
        var previous = Date.distantFuture
        for (i, other) in list.enumerated() {
            let t = time(other)
            guard t <= previous else {
                list.insert(moved, at: index)
                list.sort { time($0) > time($1) }
                return
            }
            previous = t
            // Stable: equal times keep their old relative order.
            if t > key || (t == key && i < index) { place = i + 1 }
        }
        list.insert(moved, at: place)
    }
}
