import Foundation

/// `CallFipsLink` over the mesh engine (F1 + F2, `FipsCallBridge`): this
/// device's mesh key signs and checks the `fips` tag's proof, and the door
/// is opened only after Accept, revoked on every end. The engine keeps the
/// rules it owns: the grant is for that one device key and call, it offers
/// only its public (reflexive) address, and it never routes the call through
/// a seed. Android twin: CallFipsEngine.kt (D3).
@MainActor
final class CallFipsEngine: CallFipsLink {
    static let shared = CallFipsEngine()

    var isReady: Bool {
        #if os(iOS)
        return FipsMeshService.shared.status?.running == true && MeshKeySigner.secretHex() != nil
        #else
        return MacFipsMeshService.shared.running && MeshKeySigner.secretHex() != nil
        #endif
    }

    func ownTag(callId: String, accountPubkey: String) -> NIPACFipsTag? {
        guard let sk = MeshKeySigner.secretHex(), let pk = MeshKeySigner.publicHex(secretHex: sk),
              let npub = MeshKeySigner.npub(),
              let id = NIPACFipsTag.proofId(deviceHex: pk, callId: callId, accountPubkey: accountPubkey) else { return nil }
        let unsigned: [String: Any] = [
            "pubkey": pk, "created_at": 0, "kind": NIPACFipsTag.proofKind,
            "tags": NIPACFipsTag.proofTags(callId: callId, accountPubkey: accountPubkey), "content": "", "sig": "",
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: unsigned),
              let json = String(data: data, encoding: .utf8),
              let signed = EventPublisher.signWithGoBackend(eventJSON: json, secretKey: sk),
              signed.id == id, signed.pubkey == pk, signed.sig.count == 128 else { return nil }
        let tag = NIPACFipsTag(deviceNpub: npub, signature: signed.sig.lowercased())
        // Sign and check the same way: what we send must pass our own check.
        return verify(tag, callId: callId, accountPubkey: accountPubkey) ? tag : nil
    }

    func verify(_ tag: NIPACFipsTag, callId: String, accountPubkey: String) -> Bool {
        guard CallPath.isPlainCallId(callId),
              let decoded = Bech32.decode(tag.deviceNpub), decoded.hrp == "npub", decoded.data.count == 32,
              // A device key is never the account key (the mesh never signs as you).
              decoded.hexString.lowercased() != accountPubkey.lowercased(),
              let json = tag.proofEventJSON(deviceHex: decoded.hexString, callId: callId, accountPubkey: accountPubkey)
        else { return false }
        return NostrEventVerifier.isValid(json: json)
    }

    func open(deviceNpub: String, callId: String, dial: Bool) async -> Result<UInt16, CallFipsFailure> {
        do {
            try await FipsCallBridge.callAllow(deviceNpub: deviceNpub, callId: callId, dial: dial)
            return .success(try await FipsCallBridge.callOpen(callId: callId))
        } catch FipsCallBridge.Failure.busy {
            return .failure(CallFipsFailure(reason: "Another call is using the direct link."))
        } catch {
            #if DEBUG
            print("📞 FIPS door for \(callId.prefix(8)) failed: \(error)")
            #endif
            return .failure(.noDirectPath)
        }
    }

    func failure(callId: String) async -> String? {
        let calls = await FipsCallBridge.calls()
        guard let call = calls.first(where: { $0.call_id == callId }) else {
            // The engine dropped it (revoked after a failure, or stopped).
            return CallMedia.lostReason
        }
        guard call.state == .failed else { return nil }
        return Self.sentence(call.reason)
    }

    func revoke(callId: String) {
        Task { await FipsCallBridge.callRevoke(callId: callId) }
    }

    /// The engine's "no direct path" / "connection lost" as the screen says it.
    static func sentence(_ reason: String?) -> String {
        guard let reason, !reason.isEmpty else { return CallFipsFailure.noDirectPath.reason }
        let first = reason.prefix(1).uppercased() + reason.dropFirst()
        return first.hasSuffix(".") ? first : first + "."
    }
}
