import SwiftUI

/// One link of a message, under its words: a post's card, an invoice, a Cashu token or an audio file.
/// Drawing any of them asks the network for nothing.
struct MessageLinkItem: View {
    let item: MessageLinks.Item
    /// Names already known (`MessageMentions.known`).
    let names: [String: String]
    /// Whether an invoice may be paid from here; not in a request that isn't accepted yet.
    /// A test network's never can.
    let canPay: Bool

    var body: some View {
        switch item {
        case .card(let ref): MessageLinkCard(ref: ref, names: names)
        case .invoice(let match): LightningInvoiceCard(match: match, inMessage: true, canPay: canPay && !match.isTest)
        case .cashu(let token): MessageCashuChip(token: token)
        case .audio(let url): MessageAudioRow(url: url)
        }
    }
}
