import Combine
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

/// The one answer to "is there a wallet, which one pays, and do zap buttons
/// show" (plan §2d; API fixed in PLANS/NV_APPLE_WALLETSTATE_API_CONTRACT.md).
/// Every bolt and every "has a wallet" check reads this instead of looking at
/// `nwcURI` itself. The rules are in `WalletRules`; this keeps them current.
@MainActor
final class WalletState: ObservableObject {
    static let shared = WalletState()

    @Published private(set) var hasNWC: Bool = false
    @Published private(set) var hasCashu: Bool = false
    /// Which wallet pays zaps and invoices; nil when there is no wallet.
    @Published private(set) var payer: ZapWallet?
    /// A wallet exists AND the zap-buttons switch is on AND the active sign-in can sign.
    @Published private(set) var canZap: Bool = false
    /// The zap-buttons switch itself (the Wallet screen's Zaps card).
    @Published private(set) var zapButtonsOn: Bool = false
    var hasWallet: Bool { hasNWC || hasCashu }

    /// The pure rule behind `canZap`.
    nonisolated static func canZap(hasNWC: Bool, hasCashu: Bool,
                                   zapButtonsOn: Bool, canSign: Bool) -> Bool {
        WalletRules.canZap(hasNWC: hasNWC, hasCashu: hasCashu, zapButtonsOn: zapButtonsOn, canSign: canSign)
    }

    /// Set once the first wallet has turned the zap buttons on, so the
    /// auto-on never overrides a later "off".
    static let autoOnDoneKey = "nv.zapButtonsAutoOnDone"

    private let defaults: UserDefaults
    private var bag = Set<AnyCancellable>()

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        refresh()
        // Config saves (link, account switch), the zap switch (UserDefaults),
        // a Cashu restore (the syncer publishes its outcome) and coming back
        // to the app (a wallet file may have appeared meanwhile).
        ConfigService.shared.$config
            .map { [$0.nwcURI, $0.activeAccountNpub, $0.ownerNpub, $0.activeSigningMode(), $0.ownerNcryptsec.isEmpty ? "" : "key"] }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &bag)
        CashuVaultSyncer.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &bag)
        #if canImport(UIKit)
        let active = UIApplication.didBecomeActiveNotification
        #else
        let active = NSApplication.didBecomeActiveNotification
        #endif
        NotificationCenter.default.publisher(for: active)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &bag)
    }

    private var accountHex: String { ZapPayer.activeAccountHex() }

    /// Reads everything again. Cheap: one config read and one file check.
    func refresh() {
        let config = ConfigService.shared.config
        let account = accountHex
        let nwc = !config.nwcURI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let cashu = CashuWalletService.exists(accountHex: account)
        let stored = PayZapsWith.stored(accountHex: account, defaults: defaults)
        // One wallet but a saved choice naming the other (a silent Cashu
        // restore, a removed link): ZapPayer would fail every zap.
        if let fix = WalletRules.choiceToSave(hasNWC: nwc, hasCashu: cashu, stored: stored), !account.isEmpty {
            PayZapsWith.set(fix, accountHex: account, defaults: defaults)
        }
        // Someone who already had a wallet before the auto-on existed (and
        // may have left zap buttons off on purpose): their first wallet is
        // behind them, so a reconnect must never flip the switch on.
        if WalletRules.marksAutoOnDone(hasWallet: nwc || cashu, autoOnDone: defaults.bool(forKey: Self.autoOnDoneKey)) {
            defaults.set(true, forKey: Self.autoOnDoneKey)
        }
        let switchOn = WalletRules.zapButtonsOn(storedText: defaults.string(forKey: PostButtons.storageKey) ?? "")
        let zap = Self.canZap(hasNWC: nwc, hasCashu: cashu, zapButtonsOn: switchOn,
                              canSign: ConfigService.shared.activeAccountCanSign)
        let pays = WalletRules.payer(hasNWC: nwc, hasCashu: cashu,
                                     stored: PayZapsWith.stored(accountHex: account, defaults: defaults))
        if hasNWC != nwc { hasNWC = nwc }
        if hasCashu != cashu { hasCashu = cashu }
        if payer != pays { payer = pays }
        if zapButtonsOn != switchOn { zapButtonsOn = switchOn }
        if canZap != zap { canZap = zap }
    }

    // MARK: - Changes the Wallet screen makes

    /// The zap-buttons switch.
    func setZapButtons(_ on: Bool) {
        defaults.set(WalletRules.storedText(zapButtonsOn: on), forKey: PostButtons.storageKey)
        refresh()
    }

    /// Connects an NWC link that already answered `get_balance`: saved at
    /// once (the Profile path has no Settings debounce to save it), paying
    /// from it as the wallet added last, zap buttons on if it's the first.
    func connectNWC(_ uri: String) {
        let hadWallet = hasWallet
        let config = ConfigService.shared
        let old = config.config.nwcURI
        config.config.nwcURI = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        NWCService.walletLinkSaved(old: old, new: uri)
        config.save()
        walletAdded(.nwc, hadWallet: hadWallet)
    }

    /// Takes the NWC link off this device. With a built-in wallet left, it pays.
    /// A payment not sent yet stops here; one already sent may still pay.
    func disconnectNWC() {
        let config = ConfigService.shared
        let old = config.config.nwcURI
        config.config.nwcURI = ""
        NWCService.walletLinkSaved(old: old, new: "")
        config.save()
        refresh()
    }

    /// A wallet was added (NWC now; the Cashu set-up screens, A3, call this
    /// with `.cashu`).
    func walletAdded(_ wallet: ZapWallet, hadWallet: Bool) {
        let account = accountHex
        if !account.isEmpty { PayZapsWith.set(wallet, accountHex: account, defaults: defaults) }
        if WalletRules.turnsZapButtonsOn(hadWallet: hadWallet, autoOnDone: defaults.bool(forKey: Self.autoOnDoneKey)) {
            defaults.set(true, forKey: Self.autoOnDoneKey)
            defaults.set(WalletRules.storedText(zapButtonsOn: true), forKey: PostButtons.storageKey)
        }
        refresh()
    }

    /// "Pay zaps from", when both wallets exist.
    func choosePayer(_ wallet: ZapWallet) {
        let account = accountHex
        guard !account.isEmpty else { return }
        PayZapsWith.set(wallet, accountHex: account, defaults: defaults)
        refresh()
    }
}
