import SwiftUI

/// The built-in Cashu wallet, drain-only (Logen 2026-12-11, NWC only).
/// TEMPORARY: shown only while a wallet already on this device holds sats
/// (made in 3.5.0 (110), or restored from the Vault after Android or web
/// made it), with one way out: "Move your sats out". Hidden once provably
/// empty (`WalletRules.showsBuiltInWallet`). Remove it, and
/// `WalletMoveSatsOutView`, once no one holds sats in one.
struct WalletCashuSlot: View {
    @State private var balance: CashuBalance?
    @State private var loadError: String?
    /// The account `balance` was read for; nothing shows for another one.
    @State private var loadedFor: String?
    @ObservedObject private var configService = ConfigService.shared
    @ObservedObject private var stream = ValueStreamService.shared

    private var account: String { ZapPayer.activeAccountHex() }

    private var shows: Bool {
        loadError != nil || WalletRules.showsBuiltInWallet(total: balance?.total, reserved: balance?.reserved,
                                                           inFlight: balance?.inFlight)
    }

    var body: some View {
        Group {
            if loadedFor == account && shows {
                card
            } else {
                // Something on screen, or the load never runs.
                Color.clear.frame(width: 0, height: 0)
            }
        }
        // On every appearance, and again for the account switched to.
        .task(id: account) { await load(account) }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            WalletCardHeader(title: "BUILT-IN WALLET", systemImage: "banknote.fill", tint: .green)
            if let loadError {
                Text(loadError)
                    .font(.appCaption)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let balance {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Int(balance.total).formatted())
                        .font(.appSystem(size: 28, weight: .bold, design: .rounded))
                    Text("sats")
                        .font(.appSystem(size: 14, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .accessibilityElement(children: .combine)
                if balance.reserved > 0 || balance.inFlight > 0 {
                    Text("\(Int(balance.reserved + balance.inFlight).formatted()) sats are still in a payment.")
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                }
                // One send melts at one mint (Tron L1): say so when the
                // sats sit at more than one.
                let most = CashuWalletService.largestSend(balance)
                if most > 0, most < balance.total {
                    Text("Up to \(Int(most).formatted()) sats per send. Send again for the rest.")
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            Text("The built-in wallet is going away. Move these sats to your own wallet so you can keep using them.")
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            NavigationLink {
                WalletMoveSatsOutView(accountHex: account, balanceSats: balance?.total ?? 0,
                                      maxPerSend: balance.map(CashuWalletService.largestSend) ?? 0)
            } label: {
                Label("Move your sats out", systemImage: "arrow.up.right.circle.fill")
                    .font(.appSystem(size: 15, weight: .semibold))
                    .foregroundColor(.primary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color.green.opacity(0.18))
                    .cornerRadius(10)
            }
            .buttonStyle(.plain)
            .disabled((balance?.total ?? 0) == 0)
            // Only for someone who already streams sats, so they can turn
            // it off: no new way to spend from this wallet.
            if stream.settings.enabled {
                NavigationLink {
                    Form { ValueStreamSettingsSection() }
                        .warmFormBackground()
                        .groupedFormStyleCompat()
                        .navigationTitle("Built-in wallet")
                } label: {
                    HStack {
                        Label("Streaming sats while listening", systemImage: "waveform")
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
        }
        .walletCard()
    }

    private func load(_ account: String) async {
        var read: CashuBalance?
        var problem: String?
        do {
            read = try await CashuWalletService.wallet(accountHex: account).settledBalance()
        } catch {
            problem = "Couldn't read the built-in wallet: \(error.localizedDescription)"
        }
        // A read for the account before a switch is not this one's balance.
        guard !Task.isCancelled, account == ZapPayer.activeAccountHex() else { return }
        if let read { balance = read } else if loadedFor != account { balance = nil }
        loadError = problem
        loadedFor = account
    }
}
