import SwiftUI

/// "not checked" (or "2 not checked") beside zaps whose receipts the payee's
/// wallet service isn't known to have signed. Draws nothing when all are
/// checked; the row it sits in starts the check with `checksZapReceipts`.
struct ZapNotCheckedLabel: View {
    let receipts: [NostrEvent]
    let recipients: Set<String>
    var size: CGFloat = 11
    @ObservedObject private var checks = ZapReceiptChecks.shared

    var body: some View {
        if let text = ZapReceiptCheck.label(notChecked: checks.notChecked(receipts, recipients: recipients), of: receipts.count) {
            Text(text)
                .font(.appSystem(size: size, weight: .medium))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

extension View {
    /// Checks these receipts once this is on screen. On the row and not on
    /// the label, which draws nothing until there is something to say.
    func checksZapReceipts(_ receipts: [NostrEvent], recipients: Set<String>) -> some View {
        task(id: receipts.map(ZapReceiptCheck.Key.init)) { ZapReceiptChecks.shared.check(receipts, recipients: recipients) }
    }
}
