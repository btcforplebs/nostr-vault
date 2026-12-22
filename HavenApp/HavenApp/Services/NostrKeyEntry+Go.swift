import Foundation

extension NostrKeyEntry {
    /// The field's rules with the app's own key maths behind them.
    init(action: Action = .signIn) {
        self.init(action: action, publicKey: { secretHex in
            guard let pk = withCStrings([secretHex], { p in GetPublicKeyC(p[0]) }) else { return nil }
            defer { free(pk) }
            return String(cString: pk)
        })
    }

    func resolve() throws -> Resolved? {
        try resolve(decrypt: { try NIP49Service.decrypt(ncryptsec: $0, password: $1) })
    }
}
