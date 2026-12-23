import Foundation

extension MessageLinkLoader {
    static let shared = MessageLinkLoader(pool: .shared, reach: Reach(
        account: { NostrService.shared.activeHexPubkey },
        onDevice: { id in
            (FeedService.shared.findNote(id: id) ?? NostrService.shared.storedEvent(matching: id)?.asFeedNote)
                .map { MessageLinkPost(note: $0) }
        },
        isDeleted: { FeedService.shared.isDeleted($0) },
        deviceVault: { vault(onThisDevice: true) },
        remoteVault: { vault(onThisDevice: false) },
        ownRelays: { FeedService.shared.externalRelayURLs },
        authorRelays: { NostrService.shared.outboxRelays[$0] },
        relayListIndexes: { NostrService.profileIndexRelays.compactMap { URL(string: $0) } },
        isValid: { NostrEventVerifier.isValid($0) }
    ))

    private static func vault(onThisDevice: Bool) -> [URL] {
        let feed = FeedService.shared
        return [feed.localRelayURL, feed.localFeedURL, feed.localInboxURL].compactMap { $0 }
            .filter { PublicRelayPolicy.isLoopback($0.host ?? "") == onThisDevice }
    }
}
