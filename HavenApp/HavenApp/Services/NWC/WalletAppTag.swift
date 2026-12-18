import Foundation

/// Remembers which button a link was pasted with ("Paste link from Zeus" =
/// Zeus), because a Zeus link looks like any other. Saved per wallet key,
/// never the link's secret, as `NWCBalanceStore` does.
@MainActor
enum WalletAppTag {
    private static let key = "nv.nwcWalletApp"

    static func set(_ app: WalletApp, uri: String, defaults: UserDefaults = .standard) {
        guard let wallet = walletKey(uri) else { return }
        defaults.set(["wallet": wallet, "app": app.rawValue], forKey: key)
    }

    /// The app behind `uri` (the saved link when nil).
    static func app(for uri: String? = nil, defaults: UserDefaults = .standard) -> WalletApp {
        let uri = uri ?? ConfigService.shared.config.nwcURI
        // Only Zeus speaks FIPSWC.
        if FipswcLink.names(uri) { return .zeus }
        var tag: WalletApp?
        if let saved = defaults.dictionary(forKey: key), let wallet = walletKey(uri),
           saved["wallet"] as? String == wallet, let raw = saved["app"] as? String {
            tag = WalletApp(rawValue: raw)
        }
        return WalletAppRules.app(uri: uri, tag: tag)
    }

    private static func walletKey(_ uri: String) -> String? {
        (try? NWCService.parseURI(uri))?.pubkey.lowercased()
    }
}
