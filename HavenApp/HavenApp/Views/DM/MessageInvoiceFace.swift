import SwiftUI

/// What the invoice card says in a chat bubble. `LightningInvoiceCard` reads
/// the state and pays; this only picks what is shown.
struct MessageInvoice: Equatable {
    /// What it is; a test network's says so.
    var title = MessageInvoice.title(isTest: false)
    var amount: String
    /// "Expires in 40 min", "Expired" or "Paid".
    var status: String
    /// What it is for, in the payee's words.
    var memo: String?
    /// Why it can't be paid now, or what to know first.
    var note: String?
    var expired = false
    var failed = false
    /// It may already be paid: no Pay, and the note is said in full in place of the status and the memo.
    var unclear = false
    /// The Pay button's words; nil draws no Pay button.
    var pay: String?
    var payEnabled = false

    static func title(isTest: Bool) -> String { isTest ? "Test Lightning invoice" : "Lightning invoice" }

    /// An expired invoice has no Pay button. Without `canPay` (a request not
    /// accepted yet) there is the amount, whether it expired, and Copy.
    func shown(canPay: Bool, inFlight: Bool) -> MessageInvoice {
        var out = self
        if !canPay {
            out.memo = nil
            out.note = nil
            out.failed = false
            out.unclear = false
            if !expired { out.status = "" }
        }
        if !canPay || unclear || (expired && !inFlight) {
            out.pay = nil
            out.payEnabled = false
        }
        return out
    }
}

/// The feed's invoice card as a message shows it: one height, whatever it says
/// and whatever a payment does (`CardShape.messageInvoice`). Only "may already
/// be paid" may make it taller, where it wouldn't fit in full (`unclear`). `onPay` asks to
/// confirm in `LightningInvoiceCard`; nothing is paid from here.
struct MessageInvoiceFace: View {
    let invoice: MessageInvoice
    let copied: Bool
    let gold: Color
    let font: (CGFloat, Font.Weight) -> Font
    let onPay: () -> Void
    let onCopy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if invoice.unclear {
                ZStack(alignment: .topLeading) {
                    CardSpace(shape: .messageInvoice, font: font) { EmptyView() }
                    says
                }
            } else {
                CardSpace(shape: .messageInvoice, font: font) { says }
            }
            HStack(spacing: 8) {
                if let pay = invoice.pay {
                    pill(pay, lit: invoice.payEnabled, action: onPay).disabled(!invoice.payEnabled)
                }
                pill(copied ? "Copied" : "Copy", lit: false, action: onCopy)
                    .accessibilityLabel(copied ? "Invoice copied" : "Copy invoice")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var says: some View {
        VStack(alignment: .leading, spacing: CardShape.messageInvoice.spacing) {
            Text(invoice.title)
                .font(font(11, .semibold))
                .foregroundColor(.secondary)
                .lineLimit(1)
            Text(invoice.amount)
                .font(font(20, .bold))
                .foregroundColor(invoice.expired ? .secondary : .primary)
                .strikethrough(invoice.expired)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if invoice.unclear {
                Text(invoice.note ?? "")
                    .font(font(13, .regular))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(invoice.status)
                    .font(font(12, .regular))
                    .foregroundColor(invoice.expired ? .red.opacity(0.85) : .secondary)
                    .lineLimit(1)
                words
            }
        }
    }

    /// Two lines for the memo and the note; either alone may take both, and a failure always does.
    @ViewBuilder
    private var words: some View {
        let memo = invoice.failed ? nil : invoice.memo?.replacingOccurrences(of: "\n", with: " ")
        let lines = memo == nil || invoice.note == nil ? 2 : 1
        if let memo {
            Text(memo).font(font(13, .regular)).foregroundColor(.primary).lineLimit(lines)
        }
        if let note = invoice.note {
            Text(note)
                .font(font(13, .regular))
                .foregroundColor(invoice.failed ? .red.opacity(0.85) : .secondary)
                .lineLimit(lines)
        }
    }

    private func pill(_ words: String, lit: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(words)
                .font(font(14, .semibold))
                .foregroundColor(lit ? .black : .primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(lit ? gold : Color.primary.opacity(0.08))
                .clipShape(Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
