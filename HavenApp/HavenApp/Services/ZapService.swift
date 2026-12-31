import Foundation
import Combine

@MainActor
class ZapService: ObservableObject {
    static let shared = ZapService()
    
    private init() {}

    /// Zaps from their tap until the wallet or a receipt confirms them.
    private let pending = PendingPayments.shared
    
    enum ZapError: Error, LocalizedError {
        case lnurlResolutionFailed
        case invoiceFetchFailed
        case paymentFailed(String)
        case signFailed
        /// The provider's invoice was not for the amount asked (ZapInvoiceCheck).
        case wrongInvoiceAmount
        case invoiceExpired
        /// Sent to the wallet, no answer yet. The zap pill says so and turns to Zapped when our
        /// receipt arrives; not a failure, so callers don't report it as one.
        case pending
        /// A second zap to the same thing was declined at "Zap again?".
        case notRepeated
        /// The account active at the tap isn't the active one any more (PayingAccount).
        case accountChanged
        /// The wallet the zap started with was disconnected or switched before it was sent (PayingWallet).
        case walletChanged

        /// Neither a payment nor a failure to report: `pending` and `notRepeated`.
        var isQuiet: Bool {
            switch self {
            case .pending, .notRepeated: return true
            default: return false
            }
        }

        var errorDescription: String? {
            switch self {
            case .lnurlResolutionFailed: return "Failed to resolve Lightning Address"
            case .invoiceFetchFailed: return "Failed to fetch invoice from provider"
            case .wrongInvoiceAmount: return "The zap server asked for a different amount. Nothing was paid."
            case .invoiceExpired: return "The zap server's invoice had already expired. Nothing was paid."
            case .paymentFailed(let msg): return "Payment failed: \(msg)"
            case .signFailed: return "Failed to sign Zap Request"
            case .pending: return "Sent to your wallet. Waiting for it to confirm."
            case .notRepeated: return "Not zapped again."
            case .accountChanged: return PayingAccount.changed
            case .walletChanged: return PayingWallet.Changed.words
            }
        }
    }
    
    /// Where a zap's receipt should be published. Your own relay is listed
    /// only when it is public: a provider cannot reach a loopback or LAN
    /// address, so listing it there only wasted a slot.
    /// - Parameter extra: relays someone else needs to find the receipt on —
    ///   a gated article's key server reads the relays its author named — so
    ///   they go first and are never the ones the cap cuts.
    static func receiptRelays(me: String, recipient: String, extra: [String] = []) -> [String] {
        let config = ConfigService.shared.config
        let lists = NostrService.shared.relayLists
        var candidates = extra + [config.nostrURL]
        candidates += config.readRelays
        candidates += lists[me] ?? []
        candidates += (lists[recipient] ?? []).prefix(3)
        var seen = Set<String>()
        return Array(candidates
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { isPublicRelay($0) && seen.insert($0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))).inserted }
            .prefix(10))
    }

    /// `passed`, or the address in `recipient`'s newest profile when
    /// `passed` came from the cached one and the newest names another.
    /// Waits at most ~3 s per step (ProfileRefresh: relay list, then kind 0).
    static func freshAddress(passed: String, recipient: String) async -> String {
        let cachedBefore = await MainActor.run { () -> String? in
            let p = NostrService.shared.profiles[recipient]
            return ZapAddress.of(lud16: p?.lud16, lud06: p?.lud06)
        }
        guard passed == cachedBefore else { return passed }
        let fresh = await NostrService.shared.refreshTargetProfile(recipient, timeout: 3)
        let picked = ZapAddress.pick(passed: passed, cachedBefore: cachedBefore,
                                     fresh: ZapAddress.of(lud16: fresh?.lud16, lud06: fresh?.lud06))
        if picked != passed {
            RelayProcessManager.shared.addLog("Zap: recipient's newest profile names \(picked), not \(passed); paying the newest", level: "INFO")
        }
        return picked
    }

    static func isPublicRelay(_ url: String) -> Bool {
        guard let host = URL(string: url)?.host?.lowercased(), !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".local") || host == "::1" { return false }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 {
            switch (octets[0], octets[1]) {
            case (127, _), (10, _), (192, 168), (169, 254), (0, _): return false
            case (172, 16...31), (100, 64...127): return false
            default: return true
            }
        }
        return true
    }

    /// Executes a full Zap flow: LNURL -> Zap Request -> Invoice -> NWC Payment
    /// - Parameter addressTag: `a` address (`kind:pubkey:d`) of an addressable event the
    ///   zap belongs to. A live stream is the case that needs it: clients count
    ///   a stream's zaps by its address, so a receipt with only `e` and `p` is
    ///   invisible on the stream it paid for.
    /// - Parameter extraReceiptRelays: see `receiptRelays(me:recipient:extra:)`.
    /// - Parameter item: the song or podcast item an Audio zap names (`AudioZapItem`).
    /// - Parameter account: who pays, as hex: the account active at the tap. Nil means the one active now.
    /// - Parameter wallet: the wallet that pays, read at the tap. Nil means the one in use now.
    func zapNote(noteId: String, notePubkey: String, lud16: String, amountSats: Int? = nil, message: String = "", addressTag: String? = nil, extraReceiptRelays: [String] = [], item: AudioZapItem? = nil, account: String? = nil, wallet: PayingWallet? = nil) async throws {
        let account = account ?? ZapPayer.activeAccountHex()
        let wallet = wallet ?? ZapPayer.activeWallet(accountHex: account)
        let amountSats = amountSats ?? (ConfigService.shared.config.quickZapSats)
        guard amountSats > 0 else {
            throw ZapError.paymentFailed("Zap amount must be greater than 0")
        }
        guard amountSats <= 10_000_000 else {
            throw ZapError.paymentFailed("Zap amount exceeds safety limit")
        }
        let amountMsat = amountSats * 1000
        
        let recipientName = NostrService.shared.profiles[notePubkey]?.bestName ?? String(notePubkey.prefix(8))
        let pendingKey = ZapPendingGuard.key(noteId: noteId, address: addressTag ?? item?.pendingItem(paying: notePubkey), pubkey: notePubkey)
        // Counted from here, before the first wait: a second tap while the address, signature or
        // invoice is still on its way asks too.
        let claimed = await pending.claim(pendingKey) {
            RelayProcessManager.shared.addLog("Zap: last zap to \(lud16) not confirmed yet; asking before zapping again", level: "INFO")
            return await ZapRepeatPrompt.confirm(recipientName: recipientName)
        }
        guard let zapId = claimed else { throw ZapError.notRepeated }
        let notifId = ZapNotificationManager.shared.addZap(recipientName: recipientName, amountSats: amountSats)
        
        RelayProcessManager.shared.addLog("Zap: Starting zap for \(lud16) (\(amountSats) sats)", level: "INFO")
        
        // 0. The recipient's newest profile, from their own write relays and
        //    the indexers: the address handed in is the cached one, which
        //    can be one they replaced (ZapAddress.pick).
        let lud16 = await Self.freshAddress(passed: lud16, recipient: notePubkey)

        do {
            // 1. Resolve LNURL — supports both LUD-16 (user@domain.com) and LUD-06 (bech32 lnurl1...)
            let lnurlResponse: LNURLService.LNURLPayResponse
            do {
                if lud16.lowercased().hasPrefix("lnurl:") {
                    // LUD-06: raw bech32-encoded LNURL stored with "lnurl:" sentinel prefix
                    lnurlResponse = try await LNURLService.resolveRawLNURL(lud16)
                } else {
                    // LUD-16: user@domain.com lightning address
                    lnurlResponse = try await LNURLService.resolveAddress(lud16)
                }
            } catch {
                RelayProcessManager.shared.addLog("Zap: LNURL resolution failed: \(error.localizedDescription)", level: "ERROR")
                throw ZapError.lnurlResolutionFailed
            }
            
            // 2. Build Zap Request (Kind 9734)
            // The provider publishes the receipt to these relays, so they must
            // be ones it can reach and that get read: the relays Given and the
            // feed query, your published inbox, and the recipient's inbox.
            let relayList = Self.receiptRelays(me: account, recipient: notePubkey,
                                                extra: extraReceiptRelays)

            let tags = ZapRequestTags.build(recipient: notePubkey, relays: relayList, amountMsat: amountMsat,
                                            noteId: noteId, addressTag: addressTag,
                                            addressRelay: extraReceiptRelays.first ?? LiveChat.streamRelay,
                                            itemTags: item?.tags ?? [], lnurl: lud16)

            try Self.requireActive(account, wallet)
            guard let signedZapReq = await NostrService.shared.signEventAsync(kind: 9734, content: ZapComment.content(message), tags: tags) else {
                RelayProcessManager.shared.addLog("Zap: Failed to sign Zap Request", level: "ERROR")
                throw ZapError.signFailed
            }
            try Self.requireActive(account, wallet, signer: signedZapReq.pubkey)
            
            // 3. Fetch Invoice
            let invoice: String
            do {
                invoice = try await LNURLService.fetchInvoice(
                    callback: lnurlResponse.callback,
                    amountMsat: amountMsat,
                    zapRequest: signedZapReq
                )
            } catch {
                RelayProcessManager.shared.addLog("Zap: Invoice fetch failed: \(error.localizedDescription)", level: "ERROR")
                throw ZapError.invoiceFetchFailed
            }
            
            // 4. Never pay more than was asked, or a dead invoice (LUD-06).
            switch ZapInvoiceCheck.problem(invoice: invoice, amountMsat: amountMsat) {
            case .wrongAmount?:
                RelayProcessManager.shared.addLog("Zap: invoice amount does not match \(amountMsat) msat; not paying", level: "ERROR")
                throw ZapError.wrongInvoiceAmount
            case .expired?:
                RelayProcessManager.shared.addLog("Zap: invoice already expired; not paying", level: "ERROR")
                throw ZapError.invoiceExpired
            case nil:
                break
            }

            // 5. Pay (NWC or the built-in wallet, ZapPayer), and look for our receipt at the same time: whichever says paid first
            // wins. A wallet that hasn't answered may still pay (Minibits review, 2026-11-19).
            try Self.requireActive(account, wallet)
            pending.paying(pendingKey, zapId)
            let receipt = ZapReceiptWatcher.Zap(zapRequest: signedZapReq, invoice: invoice, recipient: notePubkey,
                                                noteId: noteId, publisher: lnurlResponse.nostrPubkey, relays: relayList)
            switch await payAndWatch(invoice: invoice, account: account, wallet: wallet, receipt: receipt) {
            case .paid(let preimage):
                RelayProcessManager.shared.addLog("Zap: Successfully paid! Preimage: \(preimage)", level: "INFO")
                pending.end(pendingKey, zapId)
                ZapNotificationManager.shared.markSuccess(id: notifId)
                SentZapLog.record(account: account, sats: amountSats, invoice: invoice)
            case .receipt:
                RelayProcessManager.shared.addLog("Zap: paid (receipt seen before the wallet answered)", level: "INFO")
                pending.end(pendingKey, zapId)
                ZapNotificationManager.shared.markSuccess(id: notifId)
                SentZapLog.record(account: account, sats: amountSats, invoice: invoice)
            case .mayStillSettle(let error, let watch):
                RelayProcessManager.shared.addLog("Zap: \(error.localizedDescription) Waiting for the receipt.", level: "WARN")
                // The wallet's own error words, when it answered with one (Zeus's mint at 429).
                var walletWords: String?
                if case NWCService.NWCError.walletError(_, let message)? = error as? NWCService.NWCError {
                    walletWords = ZapWalletWords.line(app: wallet.app, message: message)
                }
                ZapNotificationManager.shared.markPending(id: notifId, invoice: invoice, walletWords: walletWords)
                // Only "sent, no reply" means the wallet may never have seen it.
                let walletReplied: Bool
                if case NWCService.NWCError.sentNoReply? = error as? NWCService.NWCError { walletReplied = false } else { walletReplied = true }
                // The wallet that was asked, not one connected since.
                let app = wallet.appIfUnanswered(now: ZapPayer.activeWallet(accountHex: account))
                Task { @MainActor [weak self] in
                    let found = await watch.value
                    self?.settlePending(found: found, key: pendingKey, zapId: zapId, notifId: notifId, noteId: noteId, amountSats: amountSats,
                                        account: account, invoice: invoice,
                                        end: WalletAppRules.unansweredZapEnd(walletReplied: walletReplied, app: app))
                }
                throw ZapError.pending
            case .failed(let error) where ZapPayer.walletWentAway(error):
                RelayProcessManager.shared.addLog("Zap: the wallet was disconnected or switched; not sent", level: "WARN")
                throw ZapError.walletChanged
            case .failed(let error):
                RelayProcessManager.shared.addLog("Zap: NWC Payment failed: \(error.localizedDescription)", level: "ERROR")
                // An expired or deleted Zeus connection says so (Z1), not just "restricted".
                var code: String?
                if case NWCService.NWCError.walletError(let c, _)? = error as? NWCService.NWCError { code = c }
                throw ZapError.paymentFailed(WalletAppRules.expiredConnection(code: code, app: wallet.app)
                                             ?? error.localizedDescription)
            }
        } catch {
            // Every error but `pending` means nothing was or will be paid: it can be tried again.
            if (error as? ZapError)?.isQuiet != true {
                pending.end(pendingKey, zapId)
                ZapNotificationManager.shared.markFailed(id: notifId, message: error.localizedDescription)
            }
            throw error
        }
    }

    /// Throws once the active account or its wallet isn't the one the zap was tapped with.
    private static func requireActive(_ account: String, _ wallet: PayingWallet, signer: String? = nil) throws {
        guard PayingAccount.holds(account, activeNow: ZapPayer.activeAccountHex(), signer: signer) else {
            RelayProcessManager.shared.addLog("Zap: the account changed; not sent", level: "WARN")
            throw ZapError.accountChanged
        }
        guard wallet.holds(now: ZapPayer.activeWallet(accountHex: account)) else {
            RelayProcessManager.shared.addLog("Zap: the wallet was disconnected or switched; not sent", level: "WARN")
            throw ZapError.walletChanged
        }
    }

    /// What paying an invoice came to: the wallet's answer or our receipt, whichever came first.
    private enum PayResult {
        case paid(String)
        case receipt
        /// The wallet didn't say paid or failed. `watch` is still looking for the receipt.
        case mayStillSettle(Error, Task<Bool, Never>)
        case failed(Error)
    }

    private final class Once {
        var done = false
        var walletAnswered = false
    }

    /// `account` is the zap request's signer, active at the tap: `wallet` pays, or nothing does.
    private func payAndWatch(invoice: String, account: String, wallet: PayingWallet, receipt: ZapReceiptWatcher.Zap) async -> PayResult {
        let once = Once()
        let watch = Task { @MainActor in
            await ZapReceiptWatcher.waitForReceipt(receipt, stop: { once.walletAnswered })
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<PayResult, Never>) in
            @MainActor func finish(_ result: PayResult) {
                guard !once.done else { return }
                once.done = true
                continuation.resume(returning: result)
            }
            Task { @MainActor in
                do {
                    let preimage = try await ZapPayer.pay(bolt11: invoice, accountHex: account, started: wallet,
                                                          zapRequestJSON: LNURLService.zapRequestJSON(receipt.zapRequest))
                    once.walletAnswered = true
                    finish(.paid(preimage))
                } catch where ZapPayer.mayStillSettle(error) {
                    finish(.mayStillSettle(error, watch))
                } catch {
                    once.walletAnswered = true
                    finish(.failed(error))
                }
            }
            Task { @MainActor in
                if await watch.value { finish(.receipt) }
            }
        }
    }

    /// A zap that was still on its way: the receipt makes it Zapped, bolt lit; no receipt in
    /// `ZapWait.receipt` leaves it "not confirmed", and a second zap keeps asking first until
    /// `ZapPendingGuard.unclearWindow` passes.
    /// A Zeus or Minibits zap with no reply and no receipt was never received (its request is lost
    /// once the wake push misses): say so, and let the next zap go without asking.
    private func settlePending(found: Bool, key: String, zapId: UUID, notifId: UUID, noteId: String, amountSats: Int,
                               account: String, invoice: String,
                               end: WalletAppRules.UnansweredZapEnd) {
        guard found else {
            if case .neverReceived(let app) = end {
                RelayProcessManager.shared.addLog("Zap: no reply and no receipt in \(Int(ZapWait.receipt))s; \(app.rawValue) never got it", level: "WARN")
                pending.end(key, zapId)
                ZapNotificationManager.shared.markNeverReceived(id: notifId, app: app)
                return
            }
            RelayProcessManager.shared.addLog("Zap: no receipt in \(Int(ZapWait.receipt))s; not confirmed", level: "WARN")
            ZapNotificationManager.shared.markUnconfirmed(id: notifId)
            return
        }
        pending.end(key, zapId)
        ZapNotificationManager.shared.markSuccess(id: notifId)
        SentZapLog.record(account: account, sats: amountSats, invoice: invoice)
        guard !noteId.isEmpty else { return }
        FeedService.shared.zappedEventIds[noteId] = amountSats
        FeedService.shared.saveInteractionState()
    }
}
