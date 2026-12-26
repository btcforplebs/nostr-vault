#if os(macOS)
import Foundation

/// Signs and sends an nsite manifest (kind 15128, or 35128 for a named
/// site), or the delete of one (kind 5, `NsiteDeletes`), for the active account,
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

    /// `notBefore`: one second after the version this replaces, so relays keep
    /// the new one also when that version is dated ahead of this Mac's clock.
    @discardableResult
    static func publish(kind: Int, tags: [[String]], notBefore: Int64?, lock: PostingAccount.Lock,
                        nostrService: NostrService = .shared) async throws -> NostrEvent {
        let config = { ConfigService.shared.config }
        guard NsiteHostLogic.mayHost(signingMode: config().activeSigningMode()) else { throw Failure.notRemoteSigner }
        guard PostingAccount.resolve(active: config().activeAccountNpub, owner: config().ownerNpub) == lock.npub,
              !lock.hex.isEmpty else { throw Failure.accountChanged }
        let unsigned = EventPublisher.buildUnsignedEvent(pubkey: lock.hex, kind: kind,
                                                         content: "", tags: tags, notBefore: notBefore)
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
              event.kind == kind, event.tags == tags else { throw Failure.signerRefused }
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

    /// Asks the Vaults and relays to delete `site`, on the owner's tap.
    static func delete(_ site: NsiteSite, lock: PostingAccount.Lock) async throws {
        guard lock.hex.lowercased() == site.account else { throw Failure.accountChanged }
        // The Vault may hold a newer version than the one served here.
        let held = await NsiteVault.manifests(account: site.account, kinds: [NsiteHostLogic.kind(forSite: site.d)],
                                              from: [ConfigService.shared.config.nostrURL]).first { $0.d == site.d }?.version
        try await publish(kind: NsiteDeletes.kind,
                          tags: NsiteDeletes.tags(account: site.account, d: site.d, ids: [site.version.id] + (held.map { [$0.id] } ?? [])),
                          notBefore: max(site.version.createdAt, held?.createdAt ?? 0), lock: lock)
    }
}
#endif
