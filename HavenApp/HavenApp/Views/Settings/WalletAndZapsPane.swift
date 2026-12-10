import SwiftUI

/// Settings › Wallet & Zaps: the same Wallet screen the Profile wallet button
/// opens, not a part of it (plan §2a). iPhone and iPad push it in Settings'
/// own stack; the Mac's Settings is one long scrolling page with no stack,
/// so there it opens as the same sheet.
struct WalletAndZapsPane: View {
    #if os(macOS)
    @State private var showingWallet = false
    #endif

    var body: some View {
        #if os(iOS)
        WalletHomeView()
            .environmentObject(ConfigService.shared)
            .environmentObject(NostrService.shared)
        #else
        VStack(alignment: .leading, spacing: 8) {
            Text("Your wallets, the zap buttons on posts and your default zap, in one place. The ⚡ on your profile opens the same screen.")
                .font(.appCaption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Wallet") { showingWallet = true }
        }
        .sheet(isPresented: $showingWallet) {
            WalletSheet { showingWallet = false }
                .environmentObject(ConfigService.shared)
                .environmentObject(NostrService.shared)
        }
        #endif
    }
}
