import Foundation

/// What you were typing in each chat, kept when you leave it (B9,
/// 2026-11-19): per account and person, in memory only, so a message you
/// never sent is not written to disk. An account switch drops the old
/// account's (A5). A send that fails after you left puts its words back
/// here (B5), for when you open the chat again.
final class DMDrafts {
    static let shared = DMDrafts()

    private var texts: [String: String] = [:]
    /// Whose each `@Name` in a kept text is (group chats).
    private var mentions: [String: ChatMentionTokens] = [:]

    static func key(account: String, counterparty: String) -> String {
        "\(account.lowercased())|\(counterparty.lowercased())"
    }

    func text(account: String, counterparty: String) -> String? {
        texts[Self.key(account: account, counterparty: counterparty)]
    }

    /// Blank or whitespace only removes the draft.
    func set(_ text: String, account: String, counterparty: String) {
        let key = Self.key(account: account, counterparty: counterparty)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            texts[key] = nil
        } else {
            texts[key] = text
        }
    }

    /// The same with its `@Name`s, for a group's chat.
    func draft(account: String, counterparty: String) -> (text: String, mentions: ChatMentionTokens)? {
        text(account: account, counterparty: counterparty).map {
            ($0, mentions[Self.key(account: account, counterparty: counterparty)] ?? ChatMentionTokens())
        }
    }

    func set(_ text: String, mentions picked: ChatMentionTokens, account: String, counterparty: String) {
        set(text, account: account, counterparty: counterparty)
        let key = Self.key(account: account, counterparty: counterparty)
        mentions[key] = texts[key] == nil || picked.isEmpty ? nil : picked
    }

    /// Every draft but `account`'s.
    func keepOnly(account: String) {
        let prefix = account.lowercased() + "|"
        texts = texts.filter { $0.key.hasPrefix(prefix) }
        mentions = mentions.filter { $0.key.hasPrefix(prefix) }
    }
}
