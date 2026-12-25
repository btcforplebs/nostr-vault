import Foundation

/// A chat message that failed to send after you left the chat (B5): its
/// words wait for the chat to open again, ahead of anything typed there
/// since, and an error pill says what happened.
@MainActor
enum DMSendFailedAway {
    static func report(words: ChatFailedWords?, hadMedia: Bool, account: String,
                       counterparty: String, name: String?) {
        ChatHeldMessages.shared.hold(words: words, account: account, chat: counterparty)
        let who = name ?? "them"
        let back = words == nil ? "" : " Your text is back in the chat."
        let media = hadMedia ? " Attach the photo or video again." : ""
        ErrorNotificationManager.shared.show("Your message to \(who) didn't send.\(back)\(media)")
    }
}
