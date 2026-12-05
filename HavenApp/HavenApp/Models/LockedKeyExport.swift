import Foundation

/// Which password-locked key (NIP-49 ncryptsec) Reveal Private Key offers to
/// copy: the one this device keeps, when it keeps one; otherwise (an older
/// plaintext key, which reveals without checking any password) the user picks
/// a new password, typed twice, as on Android (Tron, PR 1658).
enum LockedKeyExport {
    static let caption = "Your key locked with this password. Apps that take an ncryptsec (NIP-49) open it with the same password. Safer to move than the nsec."

    static let newPasswordCaption = "Choose the password that will open this copy. Apps that take an ncryptsec (NIP-49) open it with it."

    /// "" when `password` may lock a key (8 or more characters, typed the same twice), else why not.
    static func passwordProblem(_ password: String, _ confirm: String) -> String {
        if password.count < 8 { return "Password must be at least 8 characters" }
        if password != confirm { return "Passwords do not match" }
        return ""
    }

    /// The kept ncryptsec, or nil when there is none to hand over as it is.
    static func kept(_ stored: String?) -> String? {
        guard let clean = stored?.trimmingCharacters(in: .whitespacesAndNewlines), clean.hasPrefix("ncryptsec1") else { return nil }
        return clean
    }

    /// Whether `ncryptsec` is the standard NIP-49 layout other apps open:
    /// version 2, 91 bytes, key_security byte as associated data. Older app
    /// builds kept a 90-byte form (no key_security byte) or a version-1
    /// AES-GCM one; go-nostr and nostr-tools refuse both (Tron, PR 3112).
    static func isStandard(_ ncryptsec: String) -> Bool {
        guard let decoded = Bech32.decode(ncryptsec.lowercased()), decoded.hrp == "ncryptsec" else { return false }
        return decoded.data.count == 91 && decoded.data[decoded.data.startIndex] == 0x02
    }

    /// What Reveal Private Key copies: the kept ncryptsec when it is already
    /// standard; an older one re-sealed by `reseal` (the revealed key locked
    /// again with the password just checked against it). nil when nothing is
    /// kept or the re-seal failed, and the sheet asks for a new password.
    static func forCopy(_ stored: String?, reseal: () throws -> String) -> String? {
        guard let kept = kept(stored) else { return nil }
        if isStandard(kept) { return kept }
        guard let fresh = try? reseal(), isStandard(fresh) else { return nil }
        return fresh
    }
}
