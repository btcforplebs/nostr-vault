import SwiftUI

/// A Lightning invoice someone pasted into a note, drawn as something you can
/// read and pay: what it costs, what it is for, and whether it has lapsed.
/// Pays the same way as a zap. How a payment stands is kept per invoice, not
/// in the card (`InvoicePayments`), so it is still there after scrolling away,
/// on another card and after a restart.
struct LightningInvoiceCard: View {
    let match: NoteInvoices.Match
    /// In a chat bubble: the smaller card of one height (`MessageInvoiceFace`), paid the same way.
    var inMessage = false
    /// False in a request not accepted yet: the amount and Copy, and nothing to pay with.
    var canPay = true

    @ObservedObject private var payments = InvoicePayments.shared
    @ObservedObject private var walletState = WalletState.shared
    @State private var confirming = false
    @State private var copied = false

    private var details: Bolt11.Details { match.details }
    private var hasWallet: Bool { walletState.hasWallet }

    private func standing(expired: Bool) -> InvoiceCardPay {
        InvoiceCardPay(state: payments.state(of: match.invoice), failure: payments.failure(of: match.invoice),
                       hasWallet: hasWallet, expired: expired, noAmount: details.amount == .unspecified)
    }

    var body: some View {
        // Re-read every 30 s so an invoice that lapses while on screen says so.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let pay = standing(expired: details.isExpired(at: context.date))
            if inMessage {
                messageCard(pay, now: context.date)
            } else {
                card(pay, now: context.date)
            }
        }
        .alert("Pay this invoice?", isPresented: Binding(get: { confirming && canPay }, set: { confirming = $0 })) {
            Button("Cancel", role: .cancel) {}
            Button("Pay") { pay() }
        } message: {
            Text(confirmationMessage)
        }
    }

    private func card(_ pay: InvoiceCardPay, now: Date) -> some View {
        let expired = pay.lapsed
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "bolt.fill")
                    .font(.appSystem(size: 15, weight: .semibold))
                    .foregroundColor(expired ? .secondary : Color.havenZapGold)
                Text(amountText)
                    .font(.appSystem(size: 22, weight: .bold, design: .rounded))
                    .foregroundColor(expired ? .secondary : .primary)
                    .strikethrough(expired)
                Spacer(minLength: 8)
                Text(statusText(pay, now: now))
                    .font(.appSystem(size: 12, weight: .medium))
                    .foregroundColor(expired ? .red.opacity(0.85) : .secondary)
            }

            if let memo = details.memo {
                Text(memo)
                    .font(.appSystem(size: 14))
                    .foregroundColor(.primary.opacity(expired ? 0.5 : 0.9))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if let label = pay.label { payButton(pay, label: label) }
                Button(action: copy) {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.appSystem(size: 14, weight: .medium))
                        .frame(minHeight: 36)
                        .padding(.horizontal, 12)
                        .background(Color.primary.opacity(0.08))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "Invoice copied" : "Copy invoice")
            }

            if let note = pay.note {
                Text(note)
                    .font(.appSystem(size: 12))
                    .foregroundColor(pay.failed ? .red.opacity(0.85) : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.platformTertiaryGroupedBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.havenZapGold.opacity(expired ? 0.12 : 0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }

    private func messageCard(_ pay: InvoiceCardPay, now: Date) -> some View {
        let invoice = MessageInvoice(title: MessageInvoice.title(isTest: match.isTest), amount: amountText, status: statusText(pay, now: now),
                                     memo: details.memo.map { CleanMode.shown($0) }, note: pay.note,
                                     expired: pay.lapsed, failed: pay.failed, unclear: pay.unclear, pay: pay.label,
                                     payEnabled: pay.canPayNow)
        return MessageInvoiceFace(invoice: invoice.shown(canPay: canPay, inFlight: pay.state == .paying), copied: copied,
                                  gold: .havenZapGold, font: { .appSystem(size: $0, weight: $1) },
                                  onPay: { confirming = true }, onCopy: copy)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.platformTertiaryGroupedBackground))
    }

    private func copy() {
        PlatformClipboard.copy(match.invoice)
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
    }

    private func payButton(_ pay: InvoiceCardPay, label: String) -> some View {
        let enabled = pay.canPayNow, paid = pay.state == .paid
        return Button { confirming = true } label: {
            HStack(spacing: 6) {
                if pay.state == .paying {
                    ProgressView().controlSize(.small).tint(.black)
                } else {
                    Image(systemName: paid ? "checkmark" : "bolt.fill")
                }
                Text(label)
            }
            .font(.appSystem(size: 14, weight: .semibold))
            .foregroundColor(enabled || paid ? .black : .secondary)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(enabled || paid ? Color.havenZapGold : Color.primary.opacity(0.08))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: - Words

    private var amountText: String {
        if case .sats(let sats) = details.amount { return "\(sats.formatted()) sats" }
        return "Any amount"
    }

    private func statusText(_ pay: InvoiceCardPay, now: Date) -> String {
        if pay.state == .paid { return "Paid" }
        if pay.unclear { return "" }
        if pay.expired { return "Expired" }
        let left = details.expiresAt.timeIntervalSince(now)
        if left < 60 { return "Expires in under a minute" }
        let f = DateComponentsFormatter()
        f.unitsStyle = .short
        f.maximumUnitCount = 1
        f.allowedUnits = [.day, .hour, .minute]
        return "Expires in \(f.string(from: left) ?? "")"
    }

    /// The last surface before the sats leave, so it repeats the number.
    private var confirmationMessage: String {
        let memo = details.memo.map { " for “\($0)”" } ?? ""
        switch details.amount {
        case .sats(let sats):
            return "This sends \(sats.formatted()) sats\(memo) from your wallet. Lightning payments cannot be reversed."
        default:
            return "This invoice\(memo) names no amount, so your wallet decides what to send — and it may refuse it outright. Lightning payments cannot be reversed."
        }
    }

    private func pay() {
        let invoice = match.invoice
        // `InvoicePayments` keeps how it ends, whether or not this card is still on screen.
        Task { _ = try? await ZapPayer.pay(bolt11: invoice) }
    }
}
