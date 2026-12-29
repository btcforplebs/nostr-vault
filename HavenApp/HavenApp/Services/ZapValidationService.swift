import Foundation

/// NIP-57 zap receipt spoofing guard.
///
/// A kind 9735 zap receipt is just a normal Nostr event — anyone can publish one
/// claiming any amount, pointing at any note/profile, on any relay. The only thing
/// that makes a receipt trustworthy is that it was published by the pubkey the
/// recipient's own LNURL endpoint designates (`nostrPubkey` in the LNURL pay
/// response) as the one authorized to publish receipts on their behalf. Without
/// checking that, every zap total/notification in the app is spoofable by anyone
/// who can reach a relay it queries.
@MainActor
enum ZapValidationService {
    /// Lightning address -> its service's zap-receipt publisher, or nil if the
    /// service doesn't advertise one. Cached for the app session since this
    /// rarely changes; by address, so a new wallet is asked anew.
    private static var authorizedPublisherCache: [String: String?] = [:]
    /// Services being asked now, so a list of zaps asks each one once.
    private static var asking: [String: Task<String?, Never>] = [:]
    /// Services that didn't answer, and when to ask again.
    private static var askAgainAt: [String: Date] = [:]

    /// Whether `receipt` (a kind 9735 event) should be trusted as a real zap on
    /// `recipientPubkey`'s behalf.
    ///
    /// Fails open when we can't determine the recipient's authorized publisher
    /// (missing lud16, network error, or a provider that simply doesn't advertise
    /// `nostrPubkey`) — that's the same trust level the app has always had, not a
    /// regression. It only fails a receipt when we positively know who *should*
    /// have published it and this one didn't come from them.
    static func isValidReceipt(pubkey receiptPubkey: String, recipientPubkey: String) async -> Bool {
        guard let authorized = await resolveAuthorizedPublisher(for: recipientPubkey) else {
            return true
        }
        return receiptPubkey.lowercased() == authorized.lowercased()
    }

    /// The pubkey `recipientPubkey`'s LNURL service names as its zap-receipt
    /// publisher, or nil when that can't be determined. For callers that
    /// must fail closed, unlike `isValidReceipt`.
    static func authorizedPublisher(for recipientPubkey: String) async -> String? {
        await resolveAuthorizedPublisher(for: recipientPubkey)
    }

    private static func resolveAuthorizedPublisher(for recipientPubkey: String) async -> String? {
        // No profile yet is not an answer: it isn't kept, so this recipient
        // resolves once it loads.
        guard let profile = NostrService.shared.profiles[recipientPubkey] else { return nil }
        let isRaw = profile.lud16?.isEmpty ?? true
        guard let address = isRaw ? profile.lud06 : profile.lud16, !address.isEmpty else { return nil }

        if let cached = authorizedPublisherCache[address] { return cached }
        if let asked = asking[address] { return await asked.value }
        if let again = askAgainAt[address], again > Date() { return nil }

        let ask = Task { () -> String? in
            defer { asking[address] = nil }
            do {
                let publisher = isRaw ? try await LNURLService.resolveRawLNURL(address).nostrPubkey
                                      : try await LNURLService.resolveAddress(address).nostrPubkey
                authorizedPublisherCache[address] = .some(publisher)
                return publisher
            } catch {
                // Offline or a slow service: no answer, so nothing to keep.
                askAgainAt[address] = Date().addingTimeInterval(60)
                return nil
            }
        }
        asking[address] = ask
        return await ask.value
    }
}
