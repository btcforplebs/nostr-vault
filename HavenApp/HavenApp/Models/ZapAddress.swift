import Foundation

/// The lightning address a zap pays, and when a fresher one replaces it.
enum ZapAddress {
    /// A profile's address as the zap flow takes it: lud06 with the
    /// "lnurl:" sentinel first, else lud16, else none. NIP-05 is never a
    /// lightning address.
    static func of(lud16: String?, lud06: String?) -> String? {
        if let lud06, !lud06.isEmpty { return "lnurl:" + lud06 }
        if let lud16, !lud16.isEmpty { return lud16 }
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
