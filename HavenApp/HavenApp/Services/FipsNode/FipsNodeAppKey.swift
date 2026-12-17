import Foundation
import Security

/// Nostr Vault's app key for FIPS Node (fips-apple docs/PAIRING.md "Keys"):
/// its own secp256k1 key, made once per install, kept in this device's
/// Keychain (`ThisDeviceOnly`, never synced or restored onto another device).
/// It is never the account nsec, never a signer key and never the NIP-46
/// client key, and none of those is derived from it: the mesh never uses the
/// account key (Logen's rule). Its curve operations are libhaven's
/// kind-tagged exports (haven-go fips_bridge_keys.go).
enum FipsNodeAppKey {
    static let service = "com.havenapp.fipsnode-app-key"
    static let account = "v1"
    private static let lock = NSLock()

    /// The bridge client's key operations, making the key on first use.
    /// nil when the Keychain or libhaven can't give one.
    static func clientKeys() -> FipsBridgeV2Client.AppKeys? {
        guard let sk = loadOrCreate(), let x = publicKey(sk), let npub = FipsBridgeV2.npub(key: x) else { return nil }
        return FipsBridgeV2Client.AppKeys(
            npub: npub, x: x,
            signAuth: { msg in signAuth(sk: sk, message: msg) },
            ecdh: { peer in ecdh(sk: sk, peerX: peer) },
            verify: verify)
    }

    /// libhaven kind 1: signs SHA256("fipsnode-bridge/1/app" ‖ ns ‖ nc ‖ node), nothing else.
    static func signAuth(sk: String, message: Data) -> Data? {
        guard message.count == 64 else { return nil }
        let out = withCStrings([sk, FipsBridgeV2.hex(message)]) { p in FipsBridgeSignC(p[0], 1, p[1]) }
        return take(out).flatMap { FipsBridgeV2.unhex($0, bytes: 64) }
    }

    static func ecdh(sk: String, peerX: Data) -> Data? {
        guard peerX.count == 32 else { return nil }
        let out = withCStrings([sk, FipsBridgeV2.hex(peerX)]) { p in FipsBridgeECDHC(p[0], p[1]) }
        return take(out).flatMap { FipsBridgeV2.unhex($0, bytes: 32) }
    }

    /// BIP-340 verify of a node signature (hello, pair return).
    static func verify(_ x: Data, _ digest: Data, _ sig: Data) -> Bool {
        guard x.count == 32, digest.count == 32, sig.count == 64 else { return false }
        return withCStrings([FipsBridgeV2.hex(x), FipsBridgeV2.hex(digest), FipsBridgeV2.hex(sig)]) { p in
            FipsBridgeVerifyC(p[0], p[1], p[2])
        } == 1
    }

    // MARK: - Keychain

    private static func loadOrCreate() -> String? {
        lock.lock(); defer { lock.unlock() }
        if let sk = read() { return sk }
        // A fresh random key from libhaven ("sk:pk" hex); only the sk is kept.
        guard let c = GenerateKeyPairC() else { return nil }
        let pair = String(cString: c)
        free(c)
        guard let sk = pair.split(separator: ":").first.map(String.init),
              FipsBridgeV2.unhex(sk, bytes: 32) != nil, write(sk) else { return nil }
        return sk
    }

    private static func publicKey(_ sk: String) -> Data? {
        let out = withCStrings([sk]) { p in GetPublicKeyC(p[0]) }
        return take(out).flatMap { FipsBridgeV2.unhex($0, bytes: 32) }
    }

    private static func take(_ c: UnsafeMutablePointer<CChar>?) -> String? {
        guard let c else { return nil }
        defer { free(c) }
        return String(cString: c)
    }

    private static var query: [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        if let group = CredentialStore.privateGroup { q[kSecAttrAccessGroup as String] = group }
        return q
    }

    private static func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        let sk = String(decoding: d, as: UTF8.self)
        return FipsBridgeV2.unhex(sk, bytes: 32) == nil ? nil : sk
    }

    private static func write(_ sk: String) -> Bool {
        var q = query
        q[kSecValueData as String] = Data(sk.utf8)
        q[kSecAttrAccessible as String] = CredentialStore.accessible
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}
