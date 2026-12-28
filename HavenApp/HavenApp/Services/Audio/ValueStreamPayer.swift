import Foundation

/// Pays one streaming settle (F4 design §4c): lightning address → LNURL
/// callback with the amount and a comment → bolt11 → a melt from the
/// built-in Cashu wallet, refused when the invoice isn't for exactly the
/// amount asked (`ZapInvoiceCheck`) or the mint's fee reserve is over 10%.
/// No keysend. Android twin `service/audio/ValueStreamPayer.kt`.
enum ValueStreamPayer {
    enum Outcome: Equatable {
        case paid(feeSat: Int64)
        /// Nothing moved; it stays owed (fee too high, LNURL down, below
        /// the service's minimum, no wallet).
        case notNow(String)
        /// The mint may still pay: keep it in flight, never pay again.
        case mayStillSettle
    }

    /// The service's `minSendable`, in sats, for the ledger's thresholds.
    static func minSendableSat(_ address: String) async -> Int64? {
        guard let pay = try? await LNURLService.resolveAddress(address) else { return nil }
        return Int64(LNURLAmountRange.satsRoundedUp(msat: pay.minSendable))
    }

    /// `willMelt` can still stop it: when it throws, nothing is paid.
    static func settle(address: String, msat: Int64, show: String, episode: String, accountHex: String,
                       willMelt: @escaping (CashuMeltQuote) async throws -> Void) async -> Outcome {
        let pay: LNURLService.LNURLPayResponse
        do { pay = try await LNURLService.resolveAddress(address) } catch { return .notNow("lightning address didn't answer") }
        guard msat >= Int64(pay.minSendable) else { return .notNow("below the minimum") }
        guard msat <= Int64(pay.maxSendable) else { return .notNow("above the maximum") }
        let comment = ValueStreamLedger.comment(show: show, episode: episode, allowed: pay.commentAllowed)
        let bolt11: String
        do {
            bolt11 = try await LNURLService.fetchInvoice(callback: pay.callback, amountMsat: Int(msat),
                                                         zapRequest: nil, comment: comment)
        } catch { return .notNow("no invoice") }
        // Never melt more than was asked, or a dead invoice (LUD-06): a
        // service could send a bigger invoice than the batch.
        guard ZapInvoiceCheck.problem(invoice: bolt11, amountMsat: Int(msat)) == nil else {
            return .notNow("their invoice didn't match")
        }
        let wallet: CashuWalletService
        do { wallet = try CashuWalletService.wallet(accountHex: accountHex) } catch { return .notNow("no built-in wallet") }
        defer { Task { @MainActor in CashuVaultSyncer.shared.walletChanged(accountHex: accountHex) } }
        do {
            let result = try await wallet.payInvoice(bolt11: bolt11, maxFeeShare: ValueStreamLedger.maxFeeShare,
                                                     willMelt: willMelt)
            let amountSat = msat / 1000
            return .paid(feeSat: max(0, Int64(result.spent) - Int64(result.change) - amountSat))
        } catch let e as CashuError where e.mayStillSettle {
            return .mayStillSettle
        } catch let e as CashuError where e.code == "fee_too_high" {
            return .notNow("fee too high")
        } catch {
            return .notNow("not paid")
        }
    }

    // MARK: - A settle with no answer

    /// How a settle that never got a clear answer ended. Lets the wallet
    /// finish what it can first, then asks the mint about the quote. When the
    /// wallet was deleted with its account, only the mint is asked.
    static func check(_ sent: ValueStreamLedger.Sent?, accountHex: String) async -> ValueStreamLedger.Answer {
        let account = sent?.account ?? accountHex
        guard CashuWalletService.exists(accountHex: account) else {
            return ValueStreamLedger.answerWithoutWallet(for: sent, state: await quoteState(sent))
        }
        guard let wallet = try? CashuWalletService.wallet(accountHex: account),
              let before = try? await wallet.pending() else { return .unclear }
        if !before.isEmpty {
            try? await wallet.recover()
            await MainActor.run { CashuVaultSyncer.shared.walletChanged(accountHex: wallet.accountHex) }
        }
        guard let ops = try? await wallet.pending() else { return .unclear }
        let melts = ops.filter { $0.kind == "melt" }
        return ValueStreamLedger.answer(for: sent, openQuotes: Set(melts.compactMap(\.quote)),
                                        meltsOpen: melts.contains(where: \.isUnsettled), state: await quoteState(sent))
    }

    /// `GET /v1/melt/quote/bolt11/{quote}` (NUT-05). Reads only.
    private static func quoteState(_ sent: ValueStreamLedger.Sent?) async -> ValueStreamLedger.QuoteState? {
        guard let mint = sent?.mint, let quote = sent?.quote,
              let url = ValueStreamLedger.quoteURL(mint: mint, quote: quote) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return ValueStreamLedger.quoteState(data, quote: quote)
    }
}
