import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Zaps an artist, a podcaster or a commenter the default amount;
/// long-press picks one. Pays the person, and names the song (`a`) or the
/// podcast item (NIP-73 `i`/`k`) it is for (Audio plan B8, `AudioZapItem`).
/// Hidden while the person's profile has no lightning address, or, with
/// `saysWhenNoAddress`, a quiet "can't take zaps" note once the profile has
/// loaded without one (an unloaded profile still shows nothing).
struct AudioZapPill: View {
    let pubkey: String
    /// The name read out by VoiceOver.
    let artist: String
    var inset: CGFloat = 14
    var item: AudioZapItem? = nil
    /// A podcaster the feed names: read out as "linked by the feed", never verified.
    var linkedByFeed = false
    /// Just the bolt and the amount, for a comment row.
    var compact = false
    /// Show `AudioNoZapsNote` instead of nothing when the profile has no address.
    var saysWhenNoAddress = false
    @EnvironmentObject private var nostrService: NostrService
    @EnvironmentObject private var configService: ConfigService
    @State private var picker: ZapSheetContext?
    @State private var burst = false

    private var defaultSats: Int {
        configService.config.quickZapSats
    }

    private var lightningAddress: String? {
        guard let profile = nostrService.profiles[pubkey] else { return nil }
        if let lud06 = profile.lud06, !lud06.isEmpty { return "lnurl:" + lud06 }
        if let lud16 = profile.lud16, !lud16.isEmpty { return lud16 }
        return nil
    }

    var body: some View {
        if let address = lightningAddress {
            HStack(spacing: 5) {
                Image(systemName: "bolt.fill")
                Text(compact ? "\(defaultSats)" : "Zap \(defaultSats)").lineLimit(1)
            }
            .font(.appSystem(size: compact ? 12 : 14, weight: .semibold))
            .foregroundColor(.orange)
            .padding(.horizontal, inset)
            .padding(.vertical, compact ? 4 : 8)
            .background(Capsule().fill(Color.orange.opacity(0.15)))
            .overlay { ZapBurstView(isAnimating: $burst) }
            .contentShape(Capsule())
            .onLongPressGesture {
                #if os(iOS)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                #endif
                picker = ZapSheetContext(defaultAmount: defaultSats)
            }
            .onTapGesture { zap(address) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(linkedByFeed
                ? "Zap \(artist), podcaster linked by the feed, \(defaultSats) sats"
                : "Zap \(artist) \(defaultSats) sats")
            .accessibilityHint("Long-press to choose an amount")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { zap(address) }
            .sheet(item: $picker) { context in
                CustomZapSheet(defaultAmount: context.defaultAmount) { amount, comment in
                    zap(address, amount: amount, comment: comment)
                }
                #if os(iOS)
                .presentationDetents([.height(440), .medium])
                .smallSheetSizing()
                .presentationDragIndicator(.visible)
                .presentationBackground(Color.platformWindowBackground)
                #endif
            }
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
        } else if saysWhenNoAddress, nostrService.profiles[pubkey] != nil {
            AudioNoZapsNote(artist: artist, compact: compact, inset: inset)
        }
    }

    /// A failed zap is reported by the zap toast (`ZapService`).
    private func zap(_ address: String, amount: Int? = nil, comment: String = "") {
        Task {
            do {
                try await ZapService.shared.zapNote(noteId: item?.commentId ?? "", notePubkey: pubkey, lud16: address,
                                                   amountSats: amount, message: comment, item: item)
                await MainActor.run { burst = true }
            } catch {
                #if DEBUG
                print("AudioZapPill: Zap failed: \(error)")
                #endif
            }
        }
    }
}
