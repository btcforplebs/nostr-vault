import SwiftUI

/// Zap for a Nostr song. No split tags: the plain `AudioZapPill` for its
/// signer (tap = default amount, long-press = pick). With NIP-57 split tags:
/// a pill that opens `SongSplitZapSheet`, which shows who gets what before
/// anything is paid.
struct SongZapButton: View {
    /// `kind:pubkey:d`.
    let address: String
    let author: String
    let artist: String
    let zapTags: [[String]]
    var inset: CGFloat = 14
    var compact = false
    @State private var showsSplit = false

    private var recipients: [SongZapSplit.Recipient] {
        SongZapSplit.recipients(tags: zapTags, author: author)
    }

    private var item: AudioZapItem { AudioZapItem(target: .track(address: address)) }

    var body: some View {
        let recipients = recipients
        if SongZapSplit.isSplit(recipients, author: author) {
            splitPill(count: recipients.count)
                .sheet(isPresented: $showsSplit) {
                    SongSplitZapSheet(address: address, artist: artist, recipients: recipients)
                        .environmentObject(NostrService.shared)
                        .environmentObject(ConfigService.shared)
                }
        } else {
            AudioZapPill(pubkey: author, artist: artist, inset: inset, item: item,
                         compact: compact, saysWhenNoAddress: true)
                .environmentObject(NostrService.shared)
                .environmentObject(ConfigService.shared)
        }
    }

    private func splitPill(count: Int) -> some View {
        Button { showsSplit = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "bolt.fill")
                Text(compact ? "Split" : "Zap · split \(count)").lineLimit(1)
            }
            .font(.appSystem(size: compact ? 12 : 14, weight: .semibold))
            .foregroundColor(.orange)
            .padding(.horizontal, compact ? 8 : inset)
            .padding(.vertical, compact ? 4 : 8)
            .background(Capsule().fill(Color.orange.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Zap \(artist), split between \(count) people")
        .accessibilityHint("Shows who gets what before paying")
    }
}
