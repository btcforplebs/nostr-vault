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

/// The order of a chat's messages: by time, and within one second by the
/// message's own id, as in groups. Relays hand messages out in any order and
/// a DM's time has no fractions, so without it a quick burst read 1, 3, 2,
/// and differently on each device.
enum DMMessageOrder {
    static func isBefore(_ a: DMMessage, _ b: DMMessage) -> Bool {
        if a.timestamp != b.timestamp { return a.timestamp < b.timestamp }
        return key(a) < key(b)
    }

    /// The id every device sees: a gift wrap's differs per copy.
    private static func key(_ m: DMMessage) -> String { m.rumorId ?? m.id }

    /// Only messages of the same second change places: a saved chat keeps
    /// what its clock differences did to it.
    static func settleTies(_ messages: inout [DMMessage]) {
        var start = 0
        while start < messages.count {
            var end = start + 1
            while end < messages.count, messages[end].timestamp == messages[start].timestamp { end += 1 }
            if end - start > 1 { messages[start..<end].sort(by: isBefore) }
            start = end
        }
    }
}

/// One received message into the inbox list, done on a local copy so the
/// service assigns its published `conversations` once per message (each write
/// redraws every observer and resets the trust memo). Gives the same order as
/// an append + sort (`DMMessageOrder`) + `sortConversations()`, without re-sorting.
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

    /// Where `message` goes in oldest-first `messages`.
    static func messageIndex(for message: DMMessage, in messages: [DMMessage]) -> Int {
        var i = messages.count
        while i > 0, DMMessageOrder.isBefore(message, messages[i - 1]) { i -= 1 }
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
