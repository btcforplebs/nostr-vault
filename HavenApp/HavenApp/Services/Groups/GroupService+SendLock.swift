import Foundation

/// A group send belongs to the account that tapped Send (`ChatSendLock`).
extension GroupService {
    func sendLock() -> ChatSendLock {
        ChatSendLock(account: account, generation: UInt64(max(0, generation)))
    }

    func mayGo(_ lock: ChatSendLock) -> Bool {
        lock.holds(active: ConfigService.shared.activeAccountHexPubkey, loaded: account,
                   generation: UInt64(max(0, generation)))
    }

    func check(_ lock: ChatSendLock) throws {
        if !mayGo(lock) { throw ChatAccountChanged() }
    }
}
