import Foundation

/// The words of a chat message that didn't send, as they were typed, with
/// whose each `@Name` in them is.
///
/// They used to go back into the message box over whatever had been typed
/// since (private chats), or be dropped when something had (groups). Now both
/// are kept: the failed words first, then what came after, on its own line.
struct ChatFailedWords: Equatable {
    /// As they were in the box.
    let typed: String
    let mentions: ChatMentionTokens
    /// As they were to go out, each `@Name` as `nostr:nprofile1…`.
    let resolved: String

    var isBlank: Bool { Self.isBlank(typed) }

    /// `failed`, then `since`. Either one alone when the other is blank.
    static func joined(_ failed: String, _ since: String) -> String {
        if isBlank(since) { return failed }
        if isBlank(failed) { return since }
        return failed + "\n" + since
    }

    /// The box and its `@Name`s once these words are back in it. When the same
    /// `@Name` now stands for someone else, the failed words come back as they
    /// were to go out, so nobody is swapped for another person.
    func back(into box: String, mentions now: ChatMentionTokens) -> (text: String, mentions: ChatMentionTokens) {
        if let all = now.adding(mentions) { return (Self.joined(typed, box), all) }
        return (Self.joined(resolved, box), now)
    }

    private static func isBlank(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
