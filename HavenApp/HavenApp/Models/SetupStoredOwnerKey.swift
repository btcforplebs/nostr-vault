import Foundation

/// The keychain, NIP-49 and key maths, as setup's key saving uses them.
/// `SetupKeyTools.app` is the real one. Nothing here logs a key.
struct SetupKeyTools {
    /// The owner password; `errSecItemNotFound` is the only status that means
    /// there is none.
    var password: () -> (password: String?, status: OSStatus)
    var storePassword: @MainActor (String) -> Void
    var deletePassword: () -> Void
    /// The saved encrypted key as hex, nil when the password doesn't open it.
    var open: (_ config: HavenConfig, _ password: String) -> String?
    var encrypt: (_ nsec: String, _ password: String) throws -> String
    /// A secret key's public key, both hex.
    var publicKey: (String) -> String?
    var addCopy: @MainActor (_ npub: String, _ ncryptsec: String) throws -> Void
    /// Keeps a copy's password under this keychain name; false unless it
    /// reads back the same.
    var keepCopyPassword: (_ password: String, _ account: String) -> Bool
    var newPassword: @MainActor () -> String
}

/// Reads the owner key saved in config and says whether it belongs to `npub`
/// (SetupOwnerKey.Stored). Never logs the key.
enum SetupStoredOwnerKey {
    /// `password`: the owner password as the caller read it.
    static func stored(in config: HavenConfig, for npub: String, password: String?,
                       tools: SetupKeyTools) -> SetupOwnerKey.Stored {
        let plain = config.ownerNsec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !config.ownerNcryptsec.isEmpty || !plain.isEmpty else { return .none }
        let hexKey = config.ownerNcryptsec.isEmpty ? self.hexKey(plain: plain)
            : password.flatMap { tools.open(config, $0) }
        // Only a proven mismatch clears. If the key or the npub can't be read
        // (e.g. an npub typo that the lenient form check let through), keep it.
        guard let hexKey, let derived = tools.publicKey(hexKey),
              let expected = NpubValidation.hexPubkey(fromNpub: npub.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return .unreadable
        }
        return derived.lowercased() == expected.lowercased() ? .matches : .other
    }

    /// An older build's plain key, an nsec or hex, as hex.
    static func hexKey(plain: String) -> String? {
        NpubValidation.hexSecretKey(fromNsec: plain)
            ?? (plain.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil ? plain : nil)
    }
}
