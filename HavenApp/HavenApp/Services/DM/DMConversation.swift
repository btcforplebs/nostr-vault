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

    /// The gift wraps its reactions came in (seen on launch, like message ids).
    var reactionWrapIds: [String] {
        reactions?.byTarget.values.flatMap { $0.compactMap(\.wrapId) } ?? []
    }

    var hasNIP04Messages: Bool {
        messages.contains(where: { $0.isNIP04 })
    }

    enum CodingKeys: String, CodingKey {
        case id, messages, unreadCount, reactions
    }
}
