import SwiftUI

/// The Wallet screen's NWC card with no link yet: paste or scan one, and
/// Connect tests it (`get_balance`) before keeping it. `WalletNWCCard` shows
/// it until a link is kept.
struct WalletNWCConnectView: View {
    @EnvironmentObject var configService: ConfigService
    @ObservedObject private var wallet = WalletState.shared

    /// The balance Connect read and the link it read it from.
    let onConnected: (Int, String) -> Void

    @State private var input = ""
    @State private var testing = false
    @State private var connectError: String?
    @State private var showingScanner = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WalletCardHeader(title: "YOUR OWN WALLET", systemImage: "bolt.fill", tint: .havenZapGold)
            Text("Link a wallet you already use, such as Alby Hub, Primal or Coinos, with its Nostr Wallet Connect link.")
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("nostr+walletconnect://…", text: $input, axis: .vertical)
                .font(.appSystem(size: 13, design: .monospaced))
                .lineLimit(1...4)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Wallet Connect link")
                .onChange(of: input) { _, _ in connectError = nil }
            HStack(spacing: 8) {
                Button {
                    if let text = PlatformClipboard.getString() { input = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                        .lineLimit(1)
                        .fixedSize()
                }
                .buttonStyle(.bordered)
                #if os(iOS)
                Button { showingScanner = true } label: {
                    Label("Scan", systemImage: "qrcode.viewfinder")
                        .lineLimit(1)
                        .fixedSize()
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Scan QR code")
                #endif
                Spacer()
                Button(action: connectTapped) {
                    HStack(spacing: 6) {
                        if testing { ProgressView().controlSize(.small) }
                        Text(testing ? "Checking…" : "Connect")
                            .font(.appSystem(size: 15, weight: .semibold))
                    }
                    .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.havenPurple)
                .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || testing)
                .tutorialAnchor(TutorialContent.walletConnectButton)
            }
            if let connectError {
                Text(connectError)
                    .font(.appCaption)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // A wallet saved on the account (another device, Wisp) comes
            // back from the same page that saves one.
            NavigationLink {
                WalletSettingsView()
                    .environmentObject(configService)
                    .navigationTitle("Saved wallet")
            } label: {
                Text("Use a wallet saved on your Nostr account")
                    .font(.appSystem(size: 13, weight: .medium))
                    .foregroundColor(.accentText)
            }
            .buttonStyle(.plain)
        }
        .walletCard()
        .tutorialAnchor(TutorialContent.walletEmpty)
        // The Wallet Connect tutorial starts the first time the wallet opens
        // with nothing linked.
        .task(id: TutorialCenter.shared.revision) {
            TutorialCenter.shared.startIfEligible(.walletConnect, account: NostrService.shared.activeHexPubkey)
        }
        #if os(iOS)
        .sheet(isPresented: $showingScanner) {
            QRScannerView(title: "Scan a Wallet Connect QR",
                          validate: { WalletRules.looksLikeNWC($0) ? nil : "That isn't a Wallet Connect link." }) { code in
                showingScanner = false
                input = code
                connectTapped()
            }
        }
        #endif
    }

    private func connectTapped() {
        let uri = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard WalletRules.looksLikeNWC(uri) else {
            connectError = "That isn't a Wallet Connect link. It starts with nostr+walletconnect://"
            return
        }
        testing = true
        connectError = nil
        Task {
            do {
                // Kept only once the wallet answers: a link that can't pay is
                // worse than none (bolts would show and every zap would fail).
                let msat = try await NWCService.getBalance(uri: uri)
                onConnected(msat / 1000, uri)
                wallet.connectNWC(uri)
                input = ""
            } catch let error as NSError where error.domain == "NWC" {
                // The wallet answered, with an error (a pay-only link that
                // may not read the balance, RESTRICTED / NOT_IMPLEMENTED):
                // it is there and can pay, so the link is kept. Same rule as
                // Android's connectNwc (Tron, D-W1 review).
                wallet.connectNWC(uri)
                input = ""
            } catch {
                connectError = "The wallet didn't answer: \(error.localizedDescription) Check the link and that the wallet is online."
            }
            testing = false
        }
    }
}
