import SwiftUI

/// Boost (F4 design §4e): pick an amount, write a message, see who gets
/// what and the fee, then send. Each recipient is zapped when its LNURL
/// takes zaps, else paid with a `"Boost @12:34 · …"` comment
/// (`BoostPlan`, `BoostSender`). Paid with "Pay zaps with" (NWC or the
/// built-in wallet). Android twin `ui/screens/audio/BoostSheet.kt`.
struct BoostSheet: View {
    let track: PlayerTrack
    let show: String
    let recipients: [ValueStreamLedger.Recipient]
    /// Where the listener was when they opened it, for the comment.
    let seconds: Double
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var nostr = NostrService.shared
    @State private var sats: Int64 = BoostPlan.presets[1]
    @State private var custom = ""
    @State private var message = ""
    @State private var sending = false
    @State private var results: [String: BoostSender.Result]?
    /// "It can't be cancelled" (Cancel while the payment is out).
    @State private var showsUnderway = false
    /// "Boost again?": an earlier boost here may still be paying.
    @State private var asksAgain = false

    private var payments: [BoostPlan.Payment] { BoostPlan.payments(sats: amount, recipients: recipients) }

    private var amount: Int64 {
        // A typed amount is sent as typed or not at all, never swapped for the preset.
        typesAmount ? Int64(TypedAmount.sats(custom, max: Int(BoostPlan.maxSats)) ?? 0) : sats
    }

    private var typesAmount: Bool { !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var cashu: Bool { PayZapsWith.choice(accountHex: ZapPayer.activeAccountHex()) == .cashu }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Amount", selection: $sats) {
                        ForEach(BoostPlan.presets, id: \.self) { Text("\($0)").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(typesAmount)
                    TextField("Other amount (sats)", text: $custom)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                } header: {
                    Text("Amount")
                } footer: {
                    if typesAmount && amount == 0 {
                        Text("Type a whole number of sats, up to \(BoostPlan.maxSats.formatted()).")
                    }
                }
                .disabled(sending || results != nil)
                Section {
                    TextField("Message", text: $message, axis: .vertical)
                        .lineLimit(1...4)
                        .disabled(sending || results != nil)
                } header: {
                    Text("Message")
                } footer: {
                    Text("Sent as \"Boost @\(BoostPlan.timestamp(seconds)) · \(track.title): …\", or as the zap's note where they take zaps.")
                }
                Section {
                    ForEach(payments, id: \.recipient.address) { row($0) }
                    ForEach(BoostPlan.skipped(recipients, payments: payments), id: \.address) { r in
                        HStack {
                            Text(name(r)).foregroundColor(.secondary)
                            Spacer()
                            Text(ValueRecipients.skippedReason(r)).foregroundColor(.secondary)
                        }
                        .font(.appSystem(size: 14))
                    }
                } header: {
                    Text("Who gets it")
                } footer: {
                    Text(BoostPlan.feeLine(cashu: cashu))
                }
            }
            .navigationTitle("Boost \(show)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(results == nil ? "Cancel" : "Done") {
                        // Cancel can't take back a payment that has started.
                        if sending { showsUnderway = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if sending {
                        ProgressView()
                    } else if results == nil {
                        Button("Send \(BoostPlan.total(payments)) sats") { tapSend() }
                            .disabled(payments.isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(sending)
            .alert("Your boost is already being sent", isPresented: $showsUnderway) {
                Button("Keep open", role: .cancel) {}
                Button("Close") { dismiss() }
            } message: {
                Text("It can't be cancelled now. If you close this, the payment carries on.")
            }
            .alert("Boost again?", isPresented: $asksAgain) {
                Button("Don't boost", role: .cancel) {}
                Button("Boost again") { send() }
            } message: {
                Text("Your last boost here may still be on its way. Boosting again pays a second time.")
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
    }

    private func row(_ p: BoostPlan.Payment) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name(p.recipient))
                Text(p.recipient.address).font(.appSystem(size: 12)).foregroundColor(.secondary)
            }
            Spacer()
            if let result = results?[p.recipient.address] {
                status(result)
            } else {
                Text("\(p.sats) sats").monospacedDigit().foregroundColor(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func status(_ result: BoostSender.Result) -> some View {
        switch result {
        case .paid:
            Label("Paid", systemImage: "checkmark.circle.fill").foregroundColor(.green)
        case .mayStillSettle:
            Label("Waiting on the wallet", systemImage: "clock").foregroundColor(.orange)
        case .failed(let why):
            Label(why, systemImage: "xmark.circle.fill").foregroundColor(.red)
                .multilineTextAlignment(.trailing)
        }
    }

    private func name(_ r: ValueStreamLedger.Recipient) -> String {
        if let key = r.pubkey, let profile = nostr.profiles[key] { return profile.bestName }
        if r.isFee { return r.name.map { "\($0) (app)" } ?? "App" }
        if r.lacksAddress { return r.name ?? String(r.address.prefix(8)) }
        return r.name ?? r.address
    }

    private func item() -> AudioZapItem {
        if let podcast = track.podcast { return podcast.zapItem }
        return NowPlayingView.nostrSongZap(track)?.item ?? AudioZapItem()
    }

    /// One key per song or episode, so closing and opening Boost again still asks.
    private var pendingKey: String { "boost:\(track.id)" }

    private func tapSend() {
        if PendingPayments.shared.isPending(pendingKey) { asksAgain = true } else { send() }
    }

    private func send() {
        guard !sending else { return }
        let toPay = payments
        let account = ZapPayer.activeAccountHex()
        let context = BoostSender.Context(episode: track.title, seconds: seconds, message: message, item: item(),
                                          account: account, wallet: ZapPayer.activeWallet(accountHex: account))
        sending = true
        Task {
            let out = await PendingPayments.shared.run(pendingKey, unclear: { $0.values.contains(.mayStillSettle) }) {
                await BoostSender.send(toPay, context: context)
            }
            results = out
            // Said here too: the sheet may be closed by now.
            if out.values.contains(.accountChanged) {
                ErrorNotificationManager.shared.show("You switched accounts, so the rest of your boost wasn't sent.")
            } else if out.values.contains(.walletChanged) {
                ErrorNotificationManager.shared.show("Your wallet was disconnected or switched, so the rest of your boost wasn't sent.")
            }
            sending = false
        }
    }
}
