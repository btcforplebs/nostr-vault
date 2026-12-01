import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Zaps the artist the default amount; long-press picks one. The same zap
/// as a profile's Zap pill: to the person, not to a note. Hidden while the
/// artist's profile has no lightning address.
struct ArtistZapPill: View {
    let pubkey: String
    let artist: String
    var inset: CGFloat = 14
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
                Text("Zap \(defaultSats)").lineLimit(1)
            }
            .font(.appSystem(size: 14, weight: .semibold))
            .foregroundColor(.orange)
            .padding(.horizontal, inset)
            .padding(.vertical, 8)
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
            .accessibilityLabel("Zap \(artist) \(defaultSats) sats")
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
        }
    }

    /// A failed zap is reported by the zap toast (`ZapService`).
    private func zap(_ address: String, amount: Int? = nil, comment: String = "") {
        Task {
            do {
                try await ZapService.shared.zapNote(noteId: "", notePubkey: pubkey, lud16: address, amountSats: amount, message: comment)
                await MainActor.run { burst = true }
            } catch {
                #if DEBUG
                print("ArtistZapPill: Zap failed: \(error)")
                #endif
            }
        }
    }
}
