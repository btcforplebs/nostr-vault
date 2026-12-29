import Foundation

/// A send belongs to the account that tapped Send (`ChatSendLock`).
extension DMService {
    func sendLock(as account: String) -> ChatSendLock {
        ChatSendLock(account: account, generation: switchGeneration)
    }

    func mayGo(_ lock: ChatSendLock) -> Bool {
        // Nothing loaded yet is not a switch: the send says so itself.
        lock.holds(active: ConfigService.shared.activeAccountHexPubkey,
                   loaded: loadedAccountPubkey.isEmpty ? lock.account : loadedAccountPubkey,
                   generation: switchGeneration)
    }

    /// Asked before an upload and on both sides of signing. nil: a send with
    /// no lock (Try again on a bubble), signed as the loaded account as before.
    func check(_ lock: ChatSendLock?) throws {
        if let lock, !mayGo(lock) { throw ChatAccountChanged() }
    }
}
