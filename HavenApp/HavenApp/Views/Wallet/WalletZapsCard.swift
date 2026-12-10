import SwiftUI

/// Wallet screen block 3: zap buttons on posts (a real switch, which replaces
/// Settings › Appearance › Post buttons), the one-tap amount, and which
/// wallet pays. Greyed with no wallet, so people still learn where zaps live.
struct WalletZapsCard: View {
    @EnvironmentObject var configService: ConfigService
    @ObservedObject private var wallet = WalletState.shared
    @State private var customSats = ""
    @FocusState private var customFocused: Bool

    private var amountSats: Int { configService.config.defaultZapAmount / 1000 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WalletCardHeader(title: "ZAPS", systemImage: "bolt.heart.fill", tint: .havenZapGold)
            if !wallet.hasWallet {
                Text("Connect a wallet to zap.")
                    .font(.appSystem(size: 13, weight: .medium))
                    .foregroundColor(.secondary)
            }
            Group {
                switchRow
                Divider()
                amountRow
                Divider()
                payerRow
            }
            .disabled(!wallet.hasWallet)
            .opacity(wallet.hasWallet ? 1 : 0.45)
        }
        .walletCard()
        .onAppear { customSats = WalletRules.zapPresets.contains(amountSats) ? "" : String(amountSats) }
    }

    // MARK: - Zap buttons on posts

    private var switchRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { wallet.zapButtonsOn }, set: { wallet.setZapButtons($0) })) {
                Text("Zap buttons on posts").settingInfo(.walletZapButtons)
            }
            .tint(.havenPurple)
            Text("A ⚡ under posts, live streams and articles sends sats straight from your wallet to the author. Profile zaps are always there.")
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Default amount

    private var amountRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Default amount").settingInfo(.walletDefaultZap)
                Spacer()
                Text("\(amountSats.formatted()) sats")
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }
            HStack(spacing: 8) {
                ForEach(WalletRules.zapPresets, id: \.self) { sats in
                    let picked = sats == amountSats
                    Button { setAmount(sats); customSats = "" } label: {
                        Text(sats >= 1_000 ? "\(sats / 1_000)K" : "\(sats)")
                            .font(.appSystem(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .foregroundColor(picked ? .onAccent : .primary)
                            .background(picked ? Color.havenPurple : Color.secondary.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(sats) sats")
                    .accessibilityAddTraits(picked ? .isSelected : [])
                }
                TextField("Other", text: $customSats)
                    .font(.appSystem(size: 14))
                    .multilineTextAlignment(.center)
                    .monospacedDigit()
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                    .focused($customFocused)
                    .accessibilityLabel("Other amount in sats")
                    .onSubmit(commitCustom)
                    .onChange(of: customFocused) { _, focused in if !focused { commitCustom() } }
            }
        }
    }

    private func commitCustom() {
        guard let sats = WalletRules.zapSats(fromText: customSats) else {
            // Nothing saved: show the amount that is actually set.
            if !customSats.isEmpty { customSats = WalletRules.zapPresets.contains(amountSats) ? "" : String(amountSats) }
            return
        }
        setAmount(sats)
    }

    /// Saved now: on the Profile path no Settings debounce saves it later.
    private func setAmount(_ sats: Int) {
        guard (1...WalletRules.maxZapSats).contains(sats),
              sats * 1000 != configService.config.defaultZapAmount else { return }
        configService.config.defaultZapAmount = sats * 1000
        configService.save()
    }

    // MARK: - Pay zaps from

    @ViewBuilder
    private var payerRow: some View {
        if wallet.hasNWC && wallet.hasCashu {
            Picker(selection: Binding(get: { wallet.payer ?? .nwc }, set: { wallet.choosePayer($0) })) {
                Text("Built-in wallet").tag(ZapWallet.cashu)
                Text("Your own wallet").tag(ZapWallet.nwc)
            } label: {
                Text("Pay zaps from")
            }
        } else {
            HStack {
                Text("Pay zaps from")
                Spacer()
                Text(payerName)
                    .foregroundColor(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var payerName: String {
        switch wallet.payer {
        case .cashu: return "Built-in wallet"
        case .nwc: return "Your own wallet"
        case nil: return "No wallet yet"
        }
    }
}
