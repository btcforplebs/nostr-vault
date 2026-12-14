import Foundation

/// M10 (Logen 2026-12-13): a Wallet Connect link may carry `lud16=`, the
/// wallet's lightning address (Zeus adds it by default). NV offers it as the
/// profile's lightning address; nothing is published until the person taps
/// Use it. "Not now" is remembered per account and address, so the offer
/// comes back only for a different address.
enum WalletLightningAddress {
    /// The `lud16` in `uri`, lowercased, when it looks like `name@domain.tld`.
    static func fromLink(_ uri: String) -> String? {
        var text = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = "nostr+walletconnect:"
        guard text.lowercased().hasPrefix(scheme) else { return nil }
        if !text.dropFirst(scheme.count).hasPrefix("//") {
            text = "nostr+walletconnect://" + text.dropFirst(scheme.count)
        }
        guard let raw = URLComponents(string: text)?.queryItems?
            .first(where: { $0.name.lowercased() == "lud16" })?.value else { return nil }
        let address = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return isAddress(address) ? address : nil
    }

    /// `name@domain.tld`: one `@`, no spaces, a dot in the domain.
    static func isAddress(_ s: String) -> Bool {
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
              !parts[1].hasPrefix("."), !parts[1].hasSuffix("."),
              s.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return false }
        return true
    }

    /// The Wallet screen's Lightning Address field: empty (removes it) or
    /// `name@domain.tld`; anything else gets this hint and no Save.
    static func typedProblem(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || isAddress(t) { return nil }
        return "A lightning address looks like name@domain.com."
    }

    /// The address to offer: the link has one, the profile shows a different
    /// one (or none), and the person hasn't said Not now to it.
    static func offer(uri: String, profileLud16: String?, dismissed: Set<String>, account: String) -> String? {
        guard let address = fromLink(uri) else { return nil }
        let current = (profileLud16 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard current != address, !dismissed.contains(dismissKey(account: account, address: address)) else { return nil }
        return address
    }

    static func dismissKey(account: String, address: String) -> String {
        account.lowercased() + "|" + address
    }

    // MARK: - Not now

    private static let defaultsKey = "nv.nwcLud16Dismissed"

    static func dismissed(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: defaultsKey) ?? [])
    }

    static func dismiss(account: String, address: String, defaults: UserDefaults = .standard) {
        var all = dismissed(defaults: defaults)
        all.insert(dismissKey(account: account, address: address))
        defaults.set(Array(all).sorted(), forKey: defaultsKey)
    }
}
