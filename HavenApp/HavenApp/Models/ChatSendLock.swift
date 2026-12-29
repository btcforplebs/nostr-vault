import Foundation

/// The account a chat message was sent from, taken when Send is tapped.
///
/// Photos and videos upload for seconds or minutes before they are signed,
/// and the signer follows whichever account is active then. The rest of a run
/// used to go out from an account switched to meanwhile, which ties the two
/// together for the other person. `generation` counts that service's account
/// switches, so switching away and back also ends the run: an upload in
/// between may have been signed by the other account.
struct ChatSendLock: Equatable {
    let account: String
    let generation: UInt64

    /// Whether the send may go on. `active` is the signed-in account and
    /// `loaded` the one the chat service has loaded; either one moves first
    /// in a switch.
    func holds(active: String, loaded: String, generation now: UInt64) -> Bool {
        !account.isEmpty && now == generation
            && active.lowercased() == account.lowercased() && loaded.lowercased() == account.lowercased()
    }
}

/// Thrown when a send stops because its account is no longer the active one.
struct ChatAccountChanged: LocalizedError {
    static let message = "Not sent: you switched account."
    var errorDescription: String? { Self.message }

    /// The pill, once what didn't go is kept for the chat.
    static func notice(words: Bool, items: Int) -> String {
        let what: String
        switch (words, items) {
        case (true, 0): what = "your message wasn't sent. It's"
        case (true, _): what = "your message and its photos or videos weren't sent. They're"
        case (false, 1): what = "a photo or video wasn't sent. It's"
        default: what = "\(items) photos or videos weren't sent. They're"
        }
        return "You switched account, so \(what) kept in the chat for the account you sent from."
    }
}

/// Runs a message's photos and videos one after another, in order.
enum ChatSendRun {
    struct Result {
        /// Items whose step failed; the ones after them still ran.
        var failed: [(index: Int, error: Error)] = []
        /// The first item that didn't go because the account changed. Neither
        /// it nor any after it was sent.
        var stoppedAt: Int?
    }

    /// `mayGo` is asked before each item, and again when one fails.
    @MainActor
    static func each<Item>(_ items: [Item], mayGo: () -> Bool,
                           _ step: (Int, Item) async throws -> Void) async -> Result {
        var result = Result()
        for (index, item) in items.enumerated() {
            guard mayGo() else { result.stoppedAt = index; return result }
            do {
                try await step(index, item)
            } catch {
                guard mayGo() else { result.stoppedAt = index; return result }
                result.failed.append((index, error))
            }
        }
        return result
    }
}
