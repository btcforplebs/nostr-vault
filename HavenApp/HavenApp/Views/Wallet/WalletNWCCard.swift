import SwiftUI

/// Wallet screen block 2: your own wallet over Nostr Wallet Connect. With no
/// link: paste or scan one, and Connect tests it (`get_balance`) before
/// keeping it. With a link: balance, Send / Receive, and one tap deeper the
/// connection details and the account backup.
struct WalletNWCCard: View {
    @EnvironmentObject var configService: ConfigService
    @EnvironmentObject var nostrService: NostrService
    @ObservedObject private var wallet = WalletState.shared

    @State private var balanceSats: Int?
    /// The link `balanceSats` was read from.
    @State private var balanceURI = ""
    @State private var loadingBalance = false
    @State private var balanceError: String?

    var body: some View {
        Group {
            if wallet.hasNWC {
                linked
            } else {
                WalletNWCConnectView { sats, uri in
                    // Connect just read this link's balance: kept, so the
                    // linked card doesn't ask twice.
                    balanceSats = sats
                    balanceURI = uri
                }
            }
        }
        .task(id: configService.config.nwcURI) {
            // Connect just read this link's balance: don't ask twice.
            if balanceURI == configService.config.nwcURI, balanceSats != nil { return }
            balanceSats = nil
            balanceError = nil
            if wallet.hasNWC { await fetchBalance() }
        }
    }

    // MARK: - Linked

    private var linked: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                WalletCardHeader(title: "YOUR OWN WALLET", systemImage: "bolt.fill", tint: .havenZapGold)
                if loadingBalance {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { await fetchBalance() } } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.appSystem(size: 12, weight: .semibold))
                            .foregroundColor(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Refresh")
                    .accessibilityLabel("Refresh balance")
                }
            }
            if let host = WalletRules.nwcRelayHost(configService.config.nwcURI) {
                Text("Connected through \(host)")
                    .font(.appSystem(size: 12))
                    .foregroundColor(.secondary)
            }
            balance
            HStack(spacing: 8) {
                lightningLink("Send", systemImage: "arrow.up.circle.fill", tint: .orange)
                lightningLink("Receive", systemImage: "arrow.down.circle.fill", tint: .green)
            }
            NavigationLink {
                WalletSettingsView()
                    .environmentObject(configService)
                    .navigationTitle("Connection & backup")
            } label: {
                HStack {
                    Label("Connection & backup", systemImage: "link")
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
    }

    @ViewBuilder
    private var balance: some View {
        if let balanceError {
            Text(balanceError)
                .font(.appCaption)
                .foregroundColor(.red)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(balanceSats.map { $0.formatted() } ?? "--")
                    .font(.appSystem(size: 28, weight: .bold, design: .rounded))
                    .foregroundColor(balanceSats == nil ? .secondary : .primary)
                Text("sats")
                    .font(.appSystem(size: 14, weight: .medium))
                    .foregroundColor(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// Send and Receive both open today's Lightning page (balance, receive,
    /// send, history), one tap deeper.
    private func lightningLink(_ title: String, systemImage: String, tint: Color) -> some View {
        NavigationLink {
            WalletLightningTab()
                .environmentObject(nostrService)
                .environmentObject(configService)
                .navigationTitle("Your wallet")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
        } label: {
            Label(title, systemImage: systemImage)
                .font(.appSystem(size: 14, weight: .semibold))
                .foregroundColor(tint)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(tint.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    private func fetchBalance() async {
        loadingBalance = true
        balanceError = nil
        do {
            balanceSats = try await NWCService.getBalance() / 1000
            balanceURI = configService.config.nwcURI
        } catch {
            balanceError = error.localizedDescription
        }
        loadingBalance = false
    }
}
