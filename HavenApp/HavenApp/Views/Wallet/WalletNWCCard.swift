import SwiftUI

/// Wallet screen block 2: your own wallet over Nostr Wallet Connect. With no
/// link: paste or scan one, and Connect tests it (`get_balance`) before
/// keeping it. With a link: balance, Send / Receive, and one tap deeper the
/// connection details and the account backup.
struct WalletNWCCard: View {
    @EnvironmentObject var configService: ConfigService
    @EnvironmentObject var nostrService: NostrService
    @ObservedObject private var wallet = WalletState.shared
    @ObservedObject private var store = NWCBalanceStore.shared
    @ObservedObject private var fipswc = FipswcStatus.shared

    var body: some View {
        Group {
            if wallet.hasNWC {
                linked
            } else {
                WalletNWCConnectView { sats, uri in
                    // Connect just read this link's balance: kept, so the
                    // linked card doesn't ask twice.
                    store.set(sats: sats, uri: uri)
                }
            }
        }
        .task(id: configService.config.nwcURI) {
            // Connect just read this link's balance: don't ask twice.
            if store.uri == configService.config.nwcURI, store.error == nil,
               let at = store.fetchedAt, Date().timeIntervalSince(at) < 5 { return }
            if wallet.hasNWC { await store.refresh() }
        }
    }

    // MARK: - Linked

    private var linked: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                WalletCardHeader(title: "YOUR OWN WALLET", systemImage: "bolt.fill", tint: .havenZapGold)
                if store.loading {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { await store.refresh() } } label: {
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
            if FipswcLink.names(configService.config.nwcURI) {
                NWCFipswcStatusRow()
            } else if let host = WalletRules.nwcRelayHost(configService.config.nwcURI) {
                Text("Connected through \(host)")
                    .font(.appSystem(size: 12))
                    .foregroundColor(.secondary)
            }
            balance
            WalletLightningAddressOffer(uri: configService.config.nwcURI)
            HStack(spacing: 8) {
                lightningLink("Send", systemImage: "arrow.up.circle.fill", tint: .orange)
                lightningLink("Receive", systemImage: "arrow.down.circle.fill", tint: .green)
            }
            // A FIPSWC wallet pays only over a live mesh path: grey these out otherwise.
            .disabled(!sendReceiveOn)
            .opacity(sendReceiveOn ? 1 : 0.4)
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

    private var sendReceiveOn: Bool {
        FipswcState.sendReceiveOn(fipswc: FipswcLink.names(configService.config.nwcURI), state: fipswc.state)
    }

    private var balance: some View {
        NWCBalanceView(uri: configService.config.nwcURI)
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
}
