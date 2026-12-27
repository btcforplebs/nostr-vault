import Foundation

/// The same message in more than one gift wrap. A sender may wrap it once per
/// relay, or wrap it again when a relay was slow or refused it: every wrap has
/// its own id, while the message inside (the rumor) keeps one id. By wrap id
/// alone each copy became another bubble, another unread and another alert.
enum DMRepeat {
    /// `message` is already in the chat `messages`. Never by its words: two
    /// "ok"s are two messages. False when the message has no rumor id (NIP-04).
    static func isRepeat(_ message: DMMessage, in messages: [DMMessage]) -> Bool {
        guard let rumorId = message.rumorId else { return false }
        return messages.contains { $0.rumorId == rumorId }
    }
}
