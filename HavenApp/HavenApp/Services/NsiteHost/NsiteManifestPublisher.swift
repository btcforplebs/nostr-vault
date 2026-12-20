#if os(macOS)
import Foundation

/// Signs and sends the nsite manifest (kind 15128) for the active account,
/// through its remote signer only (Logen 2026-12-20: hosting a site is for
/// accounts that sign with a NIP-46 bunker; an nsec stored in the app never
/// signs one, with no setting, override or debug flag). The UI turns Host
/// off for such accounts; this is the check at sign time, and it goes to
/// the bunker directly, never through `signEventAsync`, whose other branch
/// signs with the stored key.
@MainActor
enum NsiteManifestPublisher {
    enum Failure: LocalizedError {
        case notRemoteSigner
        case accountChanged
        case signerRefused

        var errorDescription: String? {
            switch self {
            case .notRemoteSigner: return NsiteHostLogic.needsRemoteSignerLine
            case .accountChanged: return "The account changed while hosting, so nothing was published."
            case .signerRefused: return "Your remote signer didn't sign the site."
            }
        }
    }

    static func publish(tags: [[String]], lock: PostingAccount.Lock,
                        nostrService: NostrService = .shared) async throws -> NostrEvent {
        let config = { ConfigService.shared.config }
        guard NsiteHostLogic.mayHost(signingMode: config().activeSigningMode()) else { throw Failure.notRemoteSigner }
        guard PostingAccount.resolve(active: config().activeAccountNpub, owner: config().ownerNpub) == lock.npub,
              !lock.hex.isEmpty else { throw Failure.accountChanged }
        let unsigned = EventPublisher.buildUnsignedEvent(pubkey: lock.hex, kind: NsiteHostLogic.rootSiteKind,
                                                         content: "", tags: tags)
        guard let json = try? JSONSerialization.data(withJSONObject: unsigned),
              let jsonStr = String(data: json, encoding: .utf8) else { throw Failure.signerRefused }
        let event: NostrEvent
        do {
            let signed = try await NIP46Service.shared.signEvent(eventJSON: jsonStr)
            event = try JSONDecoder().decode(NostrEvent.self, from: Data(signed.utf8))
        } catch { throw Failure.signerRefused }
        // The bunker signed as this account, the account is still active and
        // still remote, and the event is the manifest asked for.
        guard SignerReplyCheck.accepts(signedPubkey: event.pubkey, askedFor: lock.hex),
              event.kind == NsiteHostLogic.rootSiteKind, event.tags == tags else { throw Failure.signerRefused }
        guard NsiteHostLogic.mayHost(signingMode: config().activeSigningMode()),
              PostingAccount.resolve(active: config().activeAccountNpub, owner: config().ownerNpub) == lock.npub
        else { throw Failure.accountChanged }
        nostrService.postEvent(event, directBroadcast: false)
        nostrService.broadcastRawEvent([
            "id": event.id, "pubkey": event.pubkey, "created_at": event.created_at,
            "kind": event.kind, "tags": event.tags, "content": event.content, "sig": event.sig,
        ])
        return event
    }
}
#endif
