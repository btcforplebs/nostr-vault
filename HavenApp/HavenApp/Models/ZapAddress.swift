import Foundation

/// The lightning address a zap pays, and when a fresher one replaces it.
enum ZapAddress {
    /// A profile's address as the zap flow takes it: lud16 first, else
    /// lud06 with the "lnurl:" sentinel, else none. A profile carrying both
    /// is paid at its lud16 (Logen 2026-12-16). NIP-05 is never a
    /// lightning address. Every profile read goes through here.
    static func of(lud16: String?, lud06: String?) -> String? {
        if let lud16, !lud16.isEmpty { return lud16 }
        if let lud06, !lud06.isEmpty { return "lnurl:" + lud06 }
        return nil
    }

    /// The address to pay. A zap is handed the cached profile's address;
    /// when that is what was passed and the recipient's newest profile
    /// (looked up just now) names another, the newest wins: someone who
    /// changed their lud16 was still paid at the old one (Logen 2026-12-16).
    /// An address that didn't come from the cached profile (a split, a
    /// podcast value) is left alone.
    static func pick(passed: String, cachedBefore: String?, fresh: String?) -> String {
        guard passed == cachedBefore, let fresh, !fresh.isEmpty else { return passed }
        return fresh
    }
}
