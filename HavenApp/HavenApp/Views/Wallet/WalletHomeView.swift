import SwiftUI

/// The one Wallet screen (plan §2): the Profile wallet button opens it, and
/// Settings › Wallet & Zaps opens the same screen. NWC only (Logen
/// 2026-12-11): your own wallet, Zeus first (2026-12-13), its lightning address
/// (moved from Edit Profile 2026-12-14), then Zaps. A built-in Cashu
/// wallet already on this device shows on top, drain-only, while it holds sats.
/// Android twin: `ui/screens/wallet/WalletHome.kt` (lane D-W1).
struct WalletHomeView: View {
    @EnvironmentObject var configService: ConfigService
    @EnvironmentObject var nostrService: NostrService
    @ObservedObject private var wallet = WalletState.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // TEMPORARY: a built-in wallet made before NWC-only (3.5.0
                // (110), or restored from the Vault) keeps "Move your sats
                // out" until it's empty. Nothing makes a new one.
                if wallet.hasCashu {
                    WalletCashuSlot()
                }
                WalletNWCCard()
                WalletLightningAddressCard()
                WalletZapsCard()
                Spacer(minLength: 20)
            }
            .padding(.top, 12)
        }
        .onAppear { wallet.refresh() }
        // "Open Minibits, then pull to refresh" (WalletAppRules.readTimedOut).
        .refreshable {
            if wallet.hasNWC { await NWCBalanceStore.shared.refresh() }
        }
    }
}

/// The card look every Wallet screen block shares.
struct WalletCardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.platformControlBackground.opacity(0.6))
            .cornerRadius(12)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.platformSeparator.opacity(0.4), lineWidth: 1)
            )
            .padding(.horizontal, 16)
    }
}

/// A card's small capital header, as on the Lightning cards.
struct WalletCardHeader: View {
    let title: String
    let systemImage: String
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.appSystem(size: 14, weight: .semibold))
                .foregroundColor(tint)
            Text(title)
                .font(.appSystem(size: 12, weight: .bold))
                .foregroundColor(.secondary)
            Spacer()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    func walletCard() -> some View { modifier(WalletCardBackground()) }
}
