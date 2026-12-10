import SwiftUI

/// Wallet screen block 1: the built-in Cashu wallet. Shown only when one
/// already exists on this device (a Vault restore, §4 Q4): balance, and one
/// tap deeper "Stream sats while listening". Set up, Send / Receive and the
/// mints come with A3 (`WalletCashuTab`), which fills this slot.
struct WalletCashuSlot: View {
    @State private var balance: CashuBalance?
    @State private var loadError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WalletCardHeader(title: "BUILT-IN WALLET", systemImage: "banknote.fill", tint: .green)
            if let loadError {
                Text(loadError)
                    .font(.appCaption)
                    .foregroundColor(.red)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(balance.map { Int($0.total).formatted() } ?? "--")
                        .font(.appSystem(size: 28, weight: .bold, design: .rounded))
                        .foregroundColor(balance == nil ? .secondary : .primary)
                    Text("sats")
                        .font(.appSystem(size: 14, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            Text("Small amounts held in the app. No other app needed.")
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
            NavigationLink {
                Form { ValueStreamSettingsSection() }
                    .warmFormBackground()
                    .groupedFormStyleCompat()
                    .navigationTitle("Built-in wallet")
            } label: {
                HStack {
                    Label("Stream sats while listening", systemImage: "waveform")
                        .font(.appSystem(size: 14))
                        .foregroundColor(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.appSystem(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .walletCard()
        .task { await load() }
    }

    private func load() async {
        let account = ZapPayer.activeAccountHex()
        do {
            balance = try await CashuWalletService.wallet(accountHex: account).balance()
            loadError = nil
        } catch {
            loadError = "Couldn't read the built-in wallet: \(error.localizedDescription)"
        }
    }
}
