import Foundation

/// NIP-AC's ephemeral gift wrap (kind 21059): the account-signed call event,
/// NIP-44 encrypted to the recipient with a fresh random key, no seal layer.
/// The wrap's `created_at` is now (not randomised like NIP-17): the inner
/// event's stale check is what counts, and relays may drop old ephemerals.
/// Android twin: CallGiftWrap.kt. Web twin: src/net/calls/nipac.js.
enum CallGiftWrap {
    enum WrapError: Error {
        case notAWrap, keyFailed, encryptFailed, signFailed, badInner, badSignature
    }

    /// Wraps a signed inner event for `recipient`. The ephemeral key is
    /// always local, whatever signs the account's events.
    static func wrap(_ inner: NostrEvent, to recipient: String) throws -> NostrEvent {
        guard let innerData = try? JSONEncoder().encode(inner) else { throw WrapError.badInner }
        let innerJSON = String(decoding: innerData, as: UTF8.self)

        guard let pairC = GenerateKeyPairC() else { throw WrapError.keyFailed }
        let pair = String(cString: pairC)
        free(pairC)
        let parts = pair.split(separator: ":")
        guard parts.count == 2 else { throw WrapError.keyFailed }
        let ephemeralSk = String(parts[0])
        let ephemeralPk = String(parts[1])

        guard let ciphertext = try? NIP44Service.encrypt(plaintext: innerJSON, recipientPubkey: recipient,
                                                         senderPrivkey: ephemeralSk) else {
            throw WrapError.encryptFailed
        }
        let unsigned: [String: Any] = [
            "pubkey": ephemeralPk,
            "created_at": Int64(Date().timeIntervalSince1970),
            "kind": NIPACWrap.kind,
            "tags": [["p", recipient]],
            "content": ciphertext,
            "sig": "",
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: unsigned) else { throw WrapError.signFailed }
        let unsignedJSON = String(decoding: data, as: UTF8.self)
        guard let signedC = withCStrings([unsignedJSON, ephemeralSk], { p in SignEventC(p[0], p[1]) }) else {
            throw WrapError.signFailed
        }
        let signed = String(cString: signedC)
        free(signedC)
        guard let wrap = try? JSONDecoder().decode(NostrEvent.self, from: Data(signed.utf8)) else {
            throw WrapError.signFailed
        }
        return wrap
    }

    /// Opens a wrap addressed to you and checks the inner signature. With a
    /// bunker, the decrypt goes to the signer (NIP44Service picks).
    static func unwrap(_ wrap: NostrEvent, recipientPrivkey: String?) async throws -> NostrEvent {
        guard wrap.kind == NIPACWrap.kind else { throw WrapError.notAWrap }
        let plaintext = try await NIP44Service.decryptAsync(ciphertext: wrap.content, senderPubkey: wrap.pubkey,
                                                            recipientPrivkey: recipientPrivkey)
        guard let inner = try? JSONDecoder().decode(NostrEvent.self, from: Data(plaintext.utf8)) else {
            throw WrapError.badInner
        }
        // The inner event must be what its author signed (W15).
        guard isValid(inner) else { throw WrapError.badSignature }
        return inner
    }

    private static func isValid(_ event: NostrEvent) -> Bool {
        guard let data = try? JSONEncoder().encode(event) else { return false }
        return NostrEventVerifier.isValid(json: String(decoding: data, as: UTF8.self))
    }
}
