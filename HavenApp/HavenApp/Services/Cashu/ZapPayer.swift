import Foundation

/// The one payer seam (design §2 "NWC stays", §6): every place that pays a
/// bolt11 calls this instead of `NWCService.payInvoice`, and it pays from the
/// wallet the account chose in "Pay zaps with" (`PayZapsWith`): NWC by
/// default, or the built-in Cashu wallet. Callers keep their shape: the
/// preimage back (empty when a mint gives none), or a throw. One invoice is
/// paid once (`InvoicePayments`): a repeat throws an `InvoicePayRefusal`.
enum ZapPayer {
    /// Pays `bolt11` for `accountHex` (the active account when nil). `using`
    /// pins one wallet regardless of the choice: the NWC wallet screen pays
    /// from the wallet whose balance it shows. `maxFeeShare` refuses a
    /// built-in wallet melt whose fee reserve is over that share (boosts).
    /// `zapRequestJSON` (a zap's 9734, as sent to the LNURL callback) goes
    /// to an NWC wallet with the payment, so it can show the note.
    /// `started` is the wallet the payment began with (at the tap): it pays, or nothing does.
    static func pay(bolt11: String, accountHex: String? = nil, using pinned: ZapWallet? = nil, started: PayingWallet? = nil,
                    maxFeeShare: Double? = nil, zapRequestJSON: String? = nil) async throws -> String {
        let account: String
        if let accountHex { account = accountHex } else { account = await activeAccountHex() }
        return try await InvoicePayments.shared.run(bolt11, unclear: mayStillSettle, words: failureWords) {
            try await send(bolt11: bolt11, account: account, wallet: pinned ?? started?.wallet ?? PayZapsWith.choice(accountHex: account), pinned: pinned, started: started,
                           maxFeeShare: maxFeeShare, zapRequestJSON: zapRequestJSON)
        }
    }

    private static func send(bolt11: String, account: String, wallet: ZapWallet, pinned: ZapWallet?, started: PayingWallet?,
                             maxFeeShare: Double?, zapRequestJSON: String?) async throws -> String {
        if let started, await !started.holds(now: activeWallet(accountHex: account, using: pinned)) { throw PayingWallet.Changed() }
        switch wallet {
        case .nwc:
            return try await NWCService.payInvoice(bolt11: bolt11,
                                                   metadata: WalletAppRules.payMetadata(zapRequestJSON: zapRequestJSON),
                                                   started: started)
        case .cashu:
            // A chosen built-in wallet that isn't on this device fails closed:
            // never fall back to NWC and pay from a wallet the user didn't pick.
            let wallet = try CashuWalletService.wallet(accountHex: account)
            // Paid, refused after the mint call or still pending: the proofs
            // may have changed, so the Vault copy is brought up to date (A2).
            defer { Task { @MainActor in CashuVaultSyncer.shared.walletChanged(accountHex: account) } }
            let result = try await wallet.payInvoice(bolt11: bolt11, maxFeeShare: maxFeeShare)
            return result.preimage ?? ""
        }
    }

    /// The request went out and may still be paid: wait for the receipt,
    /// don't call it failed and don't pay again. A refused repeat counts too:
    /// the earlier payment went through or still may.
    static func mayStillSettle(_ error: Error) -> Bool {
        if let refusal = error as? InvoicePayRefusal { return refusal.isRepeat }
        if let nwc = error as? NWCService.NWCError { return nwc.mayStillSettle }
        if let cashu = error as? CashuError { return cashu.mayStillSettle }
        return false
    }

    /// The wallet a payment started with was disconnected or switched before
    /// the payment went out: nothing was sent.
    static func walletWentAway(_ error: Error) -> Bool {
        if error is PayingWallet.Changed { return true }
        if case NWCService.NWCError.walletDisconnected? = error as? NWCService.NWCError { return true }
        return false
    }

    /// Why nothing was paid, for the invoice's card.
    static func failureWords(_ error: Error) -> String {
        if case NWCService.NWCError.notConnected? = error as? NWCService.NWCError {
            return "Couldn't reach your wallet, so nothing was paid."
        }
        return error.localizedDescription
    }

    /// The account the app acts as now, as hex ("" when there is none).
    @MainActor static func activeAccountHex() -> String {
        let config = ConfigService.shared.config
        let npub = PostingAccount.resolve(active: config.activeAccountNpub, owner: config.ownerNpub)
        return Bech32.decode(npub)?.hexString ?? ""
    }

    /// The wallet that pays `accountHex`'s zaps now. Read at the tap, and again before paying.
    /// `pinned` for a screen that always pays from that wallet, whatever the choice is.
    @MainActor static func activeWallet(accountHex: String, using pinned: ZapWallet? = nil) -> PayingWallet {
        let link = ConfigService.shared.config.nwcURI
        return PayingWallet(wallet: pinned ?? PayZapsWith.choice(accountHex: accountHex), turn: NWCService.linkTurn,
                            linked: !link.isEmpty, app: WalletAppTag.app(for: link))
    }

    /// `npub` as hex, for callers that hold the account as an npub.
    static func hex(ofNpub npub: String) -> String {
        Bech32.decode(npub)?.hexString ?? ""
    }
}
