import Foundation

/// The NWC wallet's balance, shared by the Wallet card and the Lightning page.
/// A failed read keeps the last balance on screen with its age: a sleeping
/// Minibits takes up to 30 s to wake, and a blank "Failed to connect" made a
/// good wallet look broken (RESEARCH/NV_MINIBITS_NWC_FIT_2026_12_11.md M2).
/// The last balance is saved per wallet key, so it shows from launch too.
@MainActor
final class NWCBalanceStore: ObservableObject {
    static let shared = NWCBalanceStore()

    @Published private(set) var sats: Int?
    @Published private(set) var fetchedAt: Date?
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    /// The link `sats` was read from.
    private(set) var uri = ""

    private let defaults: UserDefaults
    private static let key = "nv.nwcLastBalance"

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Shows the saved balance for `uri` (nothing for another wallet), and
    /// clears any error from the last link.
    func show(uri: String) {
        guard uri != self.uri else { return }
        self.uri = uri
        error = nil
        if let saved = defaults.dictionary(forKey: Self.key),
           saved["wallet"] as? String == Self.walletKey(uri),
           let s = saved["sats"] as? Int, let at = saved["at"] as? Double {
            sats = s
            fetchedAt = Date(timeIntervalSince1970: at)
        } else {
            sats = nil
            fetchedAt = nil
        }
    }

    /// Connect just read this balance: keep it so the card doesn't ask twice.
    func set(sats: Int, uri: String) {
        self.uri = uri
        record(sats)
    }

    /// Reads the saved link's balance. On a failure the last balance stays.
    func refresh() async {
        let uri = ConfigService.shared.config.nwcURI
        show(uri: uri)
        guard !uri.isEmpty, !loading else { return }
        loading = true
        error = nil
        do {
            let msat = try await NWCService.getBalance()
            if uri == ConfigService.shared.config.nwcURI { record(msat / 1000) }
        } catch NWCService.NWCError.timedOut {
            error = WalletAppRules.readTimedOut(WalletAppTag.app(for: uri))
        } catch let err as NSError where err.domain == "NWC" {
            // A Zeus connection past its expiry answers RESTRICTED (Z1).
            self.error = WalletAppRules.expiredConnection(code: err.userInfo["code"] as? String,
                                                          app: WalletAppTag.app(for: uri)) ?? err.localizedDescription
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func record(_ sats: Int) {
        self.sats = sats
        fetchedAt = Date()
        error = nil
        guard let wallet = Self.walletKey(uri) else { return }
        defaults.set(["wallet": wallet, "sats": sats, "at": fetchedAt!.timeIntervalSince1970], forKey: Self.key)
    }

    /// The wallet's pubkey: never the link's secret.
    private static func walletKey(_ uri: String) -> String? {
        (try? NWCService.parseURI(uri))?.pubkey.lowercased()
    }
}
