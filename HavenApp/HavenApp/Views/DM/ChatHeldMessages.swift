import Foundation

/// The app's one `ChatHeldSends`, for private chats and groups. `revision`
/// goes up when something is held, so a chat that is already open again
/// takes it back at once.
@MainActor
final class ChatHeldMessages: ObservableObject {
    static let shared = ChatHeldMessages()

    @Published private(set) var revision = 0
    private var store = ChatHeldSends<DMPickedMedia>()

    func hold(words: ChatFailedWords?, items: [DMPickedMedia] = [], account: String, chat: String) {
        if store.hold(words: words, items: items, account: account, chat: chat) { revision += 1 }
    }

    func take(account: String, chat: String) -> ChatHeldSends<DMPickedMedia>.Held? {
        store.take(account: account, chat: chat)
    }
}
