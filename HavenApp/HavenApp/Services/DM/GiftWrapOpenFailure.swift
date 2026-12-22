import Foundation

/// Why a gift wrap did not open, and whether that is for good.
///
/// Unreadable wraps are remembered per account and never tried again, so a
/// wrap is only unreadable when trying again cannot help. Everything else
/// keeps the message waiting. A wrap this account's own key could not
/// decrypt used to wait too, so the inbox said "waiting for your signer"
/// with no signer in use (#1744).
///
/// Free of app types so `MediaLogicTests` compiles it.
enum GiftWrapOpenFailure: Equatable {
    /// It opened to something that is not a chat message.
    case notAMessage
    /// The key in the app could not decrypt it. `keyPubkey` is the public key
    /// of the key that tried, nil when there was no usable key.
    case localDecryptFailed(keyPubkey: String?)
    /// No key, a locked key, or a remote signer that was offline, timed out
    /// or refused.
    case notTried

    /// `account`: the pubkey whose messages are being opened. In the moment
    /// of an account switch the key can already be the next account's; its
    /// failure says nothing about this account's messages.
    func isUnreadable(account: String) -> Bool {
        switch self {
        case .notAMessage: return true
        case .localDecryptFailed(let keyPubkey):
            guard let keyPubkey, !account.isEmpty else { return false }
            return keyPubkey.lowercased() == account.lowercased()
        case .notTried: return false
        }
    }
}
