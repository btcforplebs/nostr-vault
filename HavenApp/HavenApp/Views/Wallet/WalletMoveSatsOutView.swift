import SwiftUI

/// "Move your sats out" (Logen 2026-12-11, NWC only): the one thing left to
/// do with a built-in Cashu wallet that already holds sats on this device.
/// Paste a Lightning invoice made in your own wallet (Minibits or any other)
/// and the built-in wallet pays it (`CashuWalletService.payInvoice`, the same
/// melt zaps use). Nothing can be added to the built-in wallet any more.
struct WalletMoveSatsOutView: View {
    /// Whose wallet the card showed. This page pays from that one, also when
    /// another account is opened while it is on screen.
    let accountHex: String
    /// The balance the card showed, for the "a few sats less" hint.
    let balanceSats: UInt64
    /// The most one send can move: it melts at one mint (Tron L1).
    let maxPerSend: UInt64

    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var paying = false
    @State private var showingConfirm = false
    @State private var showingScanner = false
    @State private var error: String?
    @State private var sent: String?

    private var invoice: String? {
        if case .invoice(let s) = LightningPayTarget.parse(input) { return s }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(balanceSats.formatted()) sats in the built-in wallet")
                        .font(.appSystem(size: 17, weight: .semibold))
                    Text("Nostr Vault now uses your own wallet. Move these sats there:")
                        .font(.appSystem(size: 14))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                steps
                entry
                if let sent {
                    Label(sent, systemImage: "checkmark.circle.fill")
                        .font(.appSystem(size: 14, weight: .semibold))
                        .foregroundColor(.green)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Done") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .tint(.havenPurple)
                }
            }
            .padding(16)
        }
        .navigationTitle("Move your sats out")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingScanner) {
            QRScannerView(title: "Scan a Lightning invoice",
                          validate: { code in
                              if case .invoice = LightningPayTarget.parse(code) { return nil }
                              return "That isn't a Lightning invoice."
                          }) { code in
                showingScanner = false
                input = code
            }
        }
        #endif
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 10) {
            step(1, "In your own wallet, tap Receive and make a Lightning invoice.")
            step(2, "Ask for a few sats less than \(maxPerSend.formatted()): the mint takes a small fee.")
            if maxPerSend < balanceSats {
                Text("Your sats sit at more than one mint, so one send moves up to \(maxPerSend.formatted()). Send again for the rest.")
                    .font(.appSystem(size: 12))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            step(3, "Copy the invoice, then paste it here.")
        }
        .walletCardContent()
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)")
                .font(.appSystem(size: 13, weight: .bold, design: .rounded))
                .foregroundColor(.onAccent)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.havenPurple))
            Text(text)
                .font(.appSystem(size: 14))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("lnbc…", text: $input, axis: .vertical)
                .font(.appSystem(size: 13, design: .monospaced))
                .lineLimit(1...4)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.asciiCapable)
                #endif
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Lightning invoice")
                .onChange(of: input) { _, _ in error = nil }
                .disabled(paying || sent != nil)
            HStack(spacing: 8) {
                Button {
                    if let text = PlatformClipboard.getString() { input = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard").lineLimit(1).fixedSize()
                }
                .buttonStyle(.bordered)
                #if os(iOS)
                Button { showingScanner = true } label: {
                    Label("Scan", systemImage: "qrcode.viewfinder").lineLimit(1).fixedSize()
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Scan QR code")
                #endif
                Spacer()
            }
            .disabled(paying || sent != nil)
            amountLine
            Button { showingConfirm = true } label: {
                HStack(spacing: 6) {
                    if paying { ProgressView().controlSize(.small) }
                    Text(paying ? "Sending…" : "Send to my wallet")
                        .font(.appSystem(size: 15, weight: .semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(.havenPurple)
            .disabled(invoice == nil || paying || sent != nil)
            .confirmDestructive(
                "Move your sats",
                isPresented: $showingConfirm,
                consequence: confirmText,
                confirmTitle: "Send",
                action: pay
            )
            if let error {
                Text(error)
                    .font(.appCaption)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var amountLine: some View {
        if let invoice {
            switch Bolt11.amount(invoice) {
            case .sats(let sats):
                Text("Sends \(sats.formatted()) sats, plus the mint's fee")
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.havenZapGold)
            case .unspecified:
                Text("This invoice has no amount. Make one with an amount in your wallet.")
                    .font(.appCaption).foregroundColor(.secondary)
            case .unreadable:
                Text("Nostr Vault can't read this invoice. Check it before you send.")
                    .font(.appCaption).foregroundColor(.secondary)
            }
        } else if !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text("That isn't a Lightning invoice. It starts with lnbc.")
                .font(.appCaption).foregroundColor(.secondary)
        }
    }

    private var confirmText: String {
        if let invoice, case .sats(let sats) = Bolt11.amount(invoice) {
            return "This sends \(sats.formatted()) sats, plus the mint's fee, from the built-in wallet. Lightning payments can't be reversed."
        }
        return "Nostr Vault can't tell the amount of this invoice. The built-in wallet pays whatever it says. Lightning payments can't be reversed."
    }

    private func pay() {
        guard let invoice else { return }
        paying = true
        error = nil
        Task {
            do {
                let wallet = try CashuWalletService.wallet(accountHex: accountHex)
                _ = try await InvoicePayments.shared.run(invoice, unclear: ZapPayer.mayStillSettle) {
                    try await wallet.payInvoice(bolt11: invoice)
                }
                sent = maxPerSend < balanceSats
                    ? "Sent. Go back to see what's left and send again for the rest."
                    : "Sent. The sats are on their way to your wallet."
                input = ""
            } catch let e as CashuError where e.mayStillSettle {
                // The mint may still pay: never offer to pay it again.
                sent = e.errorDescription
                input = ""
            } catch {
                self.error = error.localizedDescription
            }
            paying = false
        }
    }
}

private extension View {
    /// The card look without the screen-edge inset (this page pads itself).
    func walletCardContent() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.platformControlBackground.opacity(0.6))
            .cornerRadius(12)
    }
}
