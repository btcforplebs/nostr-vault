import Foundation

/// What a DM reply's quote and the reply bar show: the parent's author and
/// first line (DMReply). Equatable, so `MessageBubbleView ==` sees it change.
struct DMReplyQuoteText: Equatable {
    let name: String
    let line: String

    /// The parent `message` answers, when it is in `messages`.
    static func parent(of message: DMMessage, in messages: [DMMessage]) -> DMMessage? {
        guard let id = message.replyTo else { return nil }
        return messages.first { $0.rumorId == id }
    }

    /// The quote on `message`; "Earlier message" when its parent isn't here
    /// (sent before this device had the chat, or not opened yet).
    @MainActor static func quote(for message: DMMessage, in messages: [DMMessage],
                      name: (DMMessage) -> String) -> DMReplyQuoteText? {
        guard message.replyTo != nil else { return nil }
        guard let p = parent(of: message, in: messages) else {
            return DMReplyQuoteText(name: "Earlier message", line: "Not loaded")
        }
        return DMReplyQuoteText(name: p.isFromMe ? "You" : name(p), line: DMReply.preview(p.content, replyTo: p.replyTo))
    }
}
