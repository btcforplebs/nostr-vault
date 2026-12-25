import Foundation

/// What a chat couldn't send while it wasn't there to take it back, per
/// account and chat, until that chat is open again as that account. In memory
/// only, like `DMDrafts`: an unsent private message is never written to disk.
struct ChatHeldSends<Item> {
    struct Held {
        /// Oldest first.
        var words: [ChatFailedWords] = []
        var items: [Item] = []

        /// The box and its `@Name`s with every held message back in it.
        func back(into box: String, mentions: ChatMentionTokens) -> (text: String, mentions: ChatMentionTokens) {
            words.reversed().reduce((text: box, mentions: mentions)) { $1.back(into: $0.text, mentions: $0.mentions) }
        }
    }

    private var held: [String: Held] = [:]

    private static func key(_ account: String, _ chat: String) -> String { "\(account.lowercased())|\(chat)" }

    /// `ahead`: these words were sent before the ones already held were typed.
    /// False when there was nothing to keep.
    @discardableResult
    mutating func hold(words: ChatFailedWords?, items: [Item] = [], account: String, chat: String, ahead: Bool = false) -> Bool {
        let words = words.flatMap { $0.isBlank ? nil : $0 }
        guard !account.isEmpty, words != nil || !items.isEmpty else { return false }
        var entry = held[Self.key(account, chat)] ?? Held()
        if let words { entry.words.insert(words, at: ahead ? 0 : entry.words.count) }
        entry.items += items
        held[Self.key(account, chat)] = entry
        return true
    }

    /// Hands over what is held for this chat, once.
    mutating func take(account: String, chat: String) -> Held? {
        held.removeValue(forKey: Self.key(account, chat))
    }
}
