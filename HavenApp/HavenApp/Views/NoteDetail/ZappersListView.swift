import SwiftUI

// MARK: - ZappersListView

struct ZappersListView: View {
    let zaps: [NoteDetailView.ZapDetail]
    /// Who a zap on this note may pay (`ZapReceiptCheck`).
    let recipients: Set<String>
    var onDismiss: (() -> Void)? = nil
    @EnvironmentObject var nostrService: NostrService

    var body: some View {
        PeopleListSheet(title: "Zaps", items: zaps, pubkey: { $0.zapperPubkey }, onDismiss: onDismiss, showsChevron: false) { zap in
            PeopleListPerson(pubkey: zap.zapperPubkey, profile: nostrService.profiles[zap.zapperPubkey]) {
                if !zap.comment.isEmpty {
                    Text(zap.comment)
                        .font(.appSystem(size: 13))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
            } trailing: {
                HStack(spacing: 6) {
                    ZapNotCheckedLabel(receipts: [zap.receipt], recipients: recipients, size: 12)
                    Text("\(zap.amountSats) sats")
                        .font(.appSystem(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(Color.havenZapGold)
                }
            }
        }
    }
}
