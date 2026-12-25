import Foundation

/// Sends a boost (F4 design §4e), one payment per recipient from
/// `BoostPlan.payments`. Each is a zap (signed 9734 naming the episode or
/// song) when the recipient's LNURL takes zaps and we know their key, else
/// an LNURL-pay with the `"Boost @mm:ss · …"` comment. The invoice is
/// checked for the exact amount and paid through `ZapPayer` (NWC or the
/// built-in wallet, "Pay zaps with"), refusing a melt fee over 10%. One
/// recipient failing never stops the others; switching accounts does. Android twin
/// `service/audio/BoostSender.kt`.
enum BoostSender {
    enum Result: Equatable {
        case paid
        /// The wallet didn't answer: it may still pay. Never sent again here.
        case mayStillSettle
        case failed(String)

        static let accountChanged = Result.failed("not sent: you switched accounts")
    }

    struct Context {
        var episode: String
        var seconds: Double
        var message: String
        var item: AudioZapItem
        /// The account active at the tap (hex). It signs and pays, or nobody does.
        var account: String
    }

    static func send(_ payments: [BoostPlan.Payment], context: Context) async -> [String: Result] {
        var out: [String: Result] = [:]
        for p in payments {
            // Once the account changed, nothing more goes out, even after a switch back.
            out[p.recipient.address] = out.values.contains(.accountChanged) ? .accountChanged : await send(p, context: context)
        }
        return out
    }

    private static func holds(_ context: Context, signer: String? = nil) async -> Bool {
        await PayingAccount.holds(context.account, activeNow: ZapPayer.activeAccountHex(), signer: signer)
    }

    private static func send(_ p: BoostPlan.Payment, context: Context) async -> Result {
        let msat = Int(p.sats) * 1000
        let pay: LNURLService.LNURLPayResponse
        do { pay = try await LNURLService.resolveAddress(p.recipient.address) } catch {
            return .failed("lightning address didn't answer")
        }
        guard msat >= pay.minSendable else { return .failed("under their minimum of \(LNURLAmountRange.satsRoundedUp(msat: pay.minSendable)) sats") }
        guard msat <= pay.maxSendable else { return .failed("over their maximum") }

        var zapRequest: NostrEvent?
        if BoostPlan.zaps(p.recipient, allowsNostr: pay.allowsNostr), let pubkey = p.recipient.pubkey {
            let relays = await MainActor.run { ZapService.receiptRelays(me: context.account, recipient: pubkey) }
            let tags = ZapRequestTags.build(recipient: pubkey, relays: relays, amountMsat: msat, noteId: "",
                                            addressTag: nil, addressRelay: "", itemTags: context.item.tags,
                                            lnurl: p.recipient.address)
            guard await holds(context) else { return .accountChanged }
            guard let signed = await NostrService.shared.signEventAsync(
                kind: 9734, content: ZapComment.content(context.message), tags: tags) else {
                return .failed("couldn't sign the zap")
            }
            guard await holds(context, signer: signed.pubkey) else { return .accountChanged }
            zapRequest = signed
        }
        let comment = zapRequest == nil
            ? BoostPlan.comment(at: context.seconds, episode: context.episode, message: context.message,
                                allowed: pay.commentAllowed)
            : nil

        let invoice: String
        do {
            invoice = try await LNURLService.fetchInvoice(callback: pay.callback, amountMsat: msat,
                                                          zapRequest: zapRequest, comment: comment)
        } catch { return .failed("no invoice") }
        // Never pay more than was asked, or a dead invoice.
        guard ZapInvoiceCheck.problem(invoice: invoice, amountMsat: msat) == nil else {
            return .failed("their invoice didn't match")
        }
        guard await holds(context) else { return .accountChanged }
        do {
            _ = try await ZapPayer.pay(bolt11: invoice, accountHex: context.account, maxFeeShare: ValueStreamLedger.maxFeeShare)
            return .paid
        } catch let e as CashuError where e.code == "fee_too_high" {
            return .failed("fee over 10%")
        } catch {
            return ZapPayer.mayStillSettle(error) ? .mayStillSettle : .failed("not paid")
        }
    }
}
