import SwiftUI

/// Wallet screen block 1 while the account has no built-in wallet: what it
/// is, and Set up (A3). Opens `WalletCashuSetupView`. The Built-in Wallet
/// tutorial points here. Android twin: `ui/screens/wallet/WalletCashuSetupCard.kt` (D3).
struct WalletCashuSetupCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WalletCardHeader(title: "BUILT-IN WALLET", systemImage: "banknote.fill", tint: .green)
            Text("Built-in wallet")
                .font(.appSystem(size: 17, weight: .semibold))
                .settingInfo(.walletBuiltIn)
            Text("Keep small amounts of bitcoin in the app, held by a mint you pick.")
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            NavigationLink {
                WalletCashuSetupView()
            } label: {
                Text("Set up")
                    .font(.appSystem(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color.green.opacity(0.18))
                    .foregroundColor(.primary)
                    .cornerRadius(10)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Pick the mints for your built-in wallet")
        }
        .walletCard()
        .tutorialAnchor(TutorialContent.walletCashuSetup)
        // Starts the first time the wallet opens with no built-in wallet,
        // after Wallet Connect (whose last card hands over here) is seen or
        // can't show because a wallet is already linked.
        .task(id: TutorialCenter.shared.revision) {
            let center = TutorialCenter.shared
            let account = NostrService.shared.activeHexPubkey
            guard WalletState.shared.hasNWC || center.status(.walletConnect, account: account) != .notStarted else { return }
            center.startIfEligible(.builtInWallet, account: account)
        }
    }
}
