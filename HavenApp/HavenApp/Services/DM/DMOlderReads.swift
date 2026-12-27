import Foundation

/// What there may be above the oldest message of a private chat. Every relay
/// is read back to its first message (DMService+OlderPages), for all chats at
/// once: a gift wrap doesn't say whose chat it is. So this is the same for
/// every chat. Its own object, so a read that starts or ends redraws only an
/// open chat.
@MainActor
final class DMOlderReads: ObservableObject {
    static let shared = DMOlderReads()
    @Published fileprivate(set) var state = ChatOlder.nothing
}

extension DMService {
    /// Call it when a read starts or ends, or a relay's mark is saved.
    func updateOlderReads() {
        let me = loadedAccountPubkey
        guard !me.isEmpty else { return setOlderReads(.nothing) }
        let allRead = DMReadAuth.fetchRelays(ownReadRelayGroups(me), cap: 15).allSatisfy { relay in
            DMRelayMark.Kind.allCases.allSatisfy { DMRelayMark.mark($0, account: me, relay: relay) > 0 }
        }
        setOlderReads(allRead ? .nothing : externalClients.isEmpty ? .retry : .loading)
    }

    private func setOlderReads(_ state: ChatOlder) {
        if DMOlderReads.shared.state != state { DMOlderReads.shared.state = state }
    }

    /// "Ask again" at the top of a chat: reads every relay that hasn't
    /// answered to the end, also one whose sign-in failed before.
    func askForOlderAgain() {
        let mine = "\(loadedAccountPubkey)|"
        Self.readAuthGivenUp = Self.readAuthGivenUp.filter { !$0.hasPrefix(mine) }
        fetchFromExternalRelays()
        updateOlderReads()
    }
}
