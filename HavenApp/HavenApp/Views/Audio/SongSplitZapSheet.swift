import SwiftUI

/// Zapping a song whose NIP-57 `zap` tags split it: the amount, then each
/// person's part (weight %, sats) before anything is paid. Zap sends one zap
/// per person who has a lightning address, each naming the song (`a`);
/// a part that rounds to 0 sats, or a person with no lightning address,
/// is shown and skipped, never given to someone else.
struct SongSplitZapSheet: View {
    let address: String
    let artist: String
    let recipients: [SongZapSplit.Recipient]
    @EnvironmentObject private var nostrService: NostrService
    @EnvironmentObject private var configService: ConfigService
    @Environment(\.dismiss) private var dismiss
    /// `.sent` to the wallet, which hasn't confirmed it yet: a clock instead of the check mark.
    @State private var waiting: Set<String> = []
    @State private var amountText = ""
    @State private var comment = ""
    @State private var status: [String: RowStatus] = [:]
    @State private var sending = false

    enum RowStatus: Equatable { case sending, sent, failed, accountChanged, walletChanged }

    private var amount: Int { TypedAmount.sats(amountText, max: 10_000_000) ?? 0 }
    private var shares: [SongZapSplit.Share] { SongZapSplit.shares(recipients, total: amount) }
    private var finished: Bool { !status.isEmpty && !status.values.contains(.sending) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Sats", text: $amountText)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .disabled(sending)
                    TextField("Comment (optional)", text: $comment).disabled(sending)
                } header: {
                    Text("Zap \(artist)")
                } footer: {
                    Text("This song shares its zaps. Each person below gets their part as a separate zap.")
                }
                Section("Who gets what") {
                    ForEach(shares, id: \.recipient.pubkey) { share in
                        row(share)
                    }
                }
            }
            .navigationTitle("Split zap")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(finished ? "Done" : "Cancel") { dismiss() }.disabled(sending && !finished)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Zap \(payable.reduce(0) { $0 + $1.sats })", action: send)
                        .disabled(sending || payable.isEmpty)
                }
            }
        }
        .interactiveDismissDisabled(sending && !finished)
        .onAppear {
            if amountText.isEmpty { amountText = String(configService.config.quickZapSats) }
            let missing = recipients.map(\.pubkey).filter { nostrService.profiles[$0] == nil }
            if !missing.isEmpty { nostrService.fetchMissingProfiles(for: missing) }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    /// The parts that will be sent: over 0 sats, to someone with a lightning address.
    private var payable: [SongZapSplit.Share] {
        shares.filter { $0.sats > 0 && lightningAddress($0.recipient.pubkey) != nil }
    }

    private func lightningAddress(_ pubkey: String) -> String? {
        guard let profile = nostrService.profiles[pubkey] else { return nil }
        return ZapAddress.of(lud16: profile.lud16, lud06: profile.lud06)
    }

    private func row(_ share: SongZapSplit.Share) -> some View {
        let pubkey = share.recipient.pubkey
        let profile = nostrService.profiles[pubkey]
        let name = profile?.bestName ?? String(pubkey.prefix(8))
        let percent = SongZapSplit.percent(share.recipient, of: recipients)
        return HStack(spacing: 10) {
            AvatarView(url: profile?.pictureURL, pubkey: pubkey, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.appSystem(size: 15, weight: .semibold)).lineLimit(1)
                Text(note(for: share, loaded: profile != nil))
                    .font(.appSystem(size: 12)).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(share.sats) sats").font(.appSystem(size: 15, weight: .semibold).monospacedDigit())
                Text("\(percent)%").font(.appSystem(size: 12).monospacedDigit()).foregroundColor(.secondary)
            }
            statusIcon(pubkey)
        }
        .accessibilityElement(children: .combine)
    }

    private func note(for share: SongZapSplit.Share, loaded: Bool) -> String {
        if status[share.recipient.pubkey] == .accountChanged { return "Not sent: you switched accounts" }
        if status[share.recipient.pubkey] == .walletChanged { return "Not sent: your wallet changed" }
        if !loaded { return "Looking up…" }
        if lightningAddress(share.recipient.pubkey) == nil { return "Can't take zaps: skipped" }
        if share.sats == 0 { return "Under 1 sat: skipped" }
        return waiting.contains(share.recipient.pubkey) ? "Sent to your wallet, not confirmed yet" : "Gets \(share.sats) sats"
    }

    @ViewBuilder
    private func statusIcon(_ pubkey: String) -> some View {
        switch status[pubkey] {
        case _ where waiting.contains(pubkey):
            Image(systemName: "clock").foregroundColor(.secondary).accessibilityLabel("Not confirmed yet")
        case .sending?: ProgressView().controlSize(.small)
        case .sent?: Image(systemName: "checkmark.circle.fill").foregroundColor(.green).accessibilityLabel("Sent")
        case .failed?, .accountChanged?, .walletChanged?: Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange).accessibilityLabel("Failed")
        case nil: EmptyView()
        }
    }

    /// One zap per payable part, in order. A failed one is marked and the
    /// rest still go (the zap toast says why it failed). Switching accounts
    /// or
    /// wallets stops the rest: they pay from the ones at the tap, or not at all.
    private func send() {
        let parts = payable.compactMap { share in
            lightningAddress(share.recipient.pubkey).map { (share, $0) }
        }
        guard !parts.isEmpty else { return }
        sending = true
        for (share, _) in parts { status[share.recipient.pubkey] = .sending }
        let item = AudioZapItem(target: .track(address: address))
        let message = comment
        let account = ZapPayer.activeAccountHex()
        let wallet = ZapPayer.activeWallet(accountHex: account)
        Task {
            for (index, (share, lud)) in parts.enumerated() {
                do {
                    try await ZapService.shared.zapNote(noteId: "", notePubkey: share.recipient.pubkey, lud16: lud,
                                                       amountSats: share.sats, message: message,
                                                       extraReceiptRelays: share.recipient.relay.map { [$0] } ?? [],
                                                       item: item, account: account, wallet: wallet)
                    status[share.recipient.pubkey] = .sent
                } catch ZapService.ZapError.accountChanged {
                    for (unsent, _) in parts[index...] { status[unsent.recipient.pubkey] = .accountChanged }
                    // Said here too: the sheet may be closed by now.
                    ErrorNotificationManager.shared.show("You switched accounts, so the rest of your split zap wasn't sent.")
                    return
                } catch ZapService.ZapError.walletChanged {
                    for (unsent, _) in parts[index...] { status[unsent.recipient.pubkey] = .walletChanged }
                    ErrorNotificationManager.shared.show("Your wallet was disconnected or switched, so the rest of your split zap wasn't sent.")
                    return
                } catch {
                    let pending: Bool
                    if case ZapService.ZapError.pending = error { pending = true } else { pending = false }
                    if pending { waiting.insert(share.recipient.pubkey) }
                    status[share.recipient.pubkey] = pending ? .sent : .failed
                }
            }
        }
    }
}
