import SwiftUI

/// Wallet screen block 2: your own wallet over Nostr Wallet Connect. With no
/// link: paste or scan one, and Connect tests it (`get_balance`) before
/// keeping it. With a link: balance, Send / Receive, and one tap deeper the
/// connection details and the account backup.
struct WalletNWCCard: View {
    @EnvironmentObject var configService: ConfigService
    @EnvironmentObject var nostrService: NostrService
    @ObservedObject private var wallet = WalletState.shared

    @State private var input = ""
    @State private var testing = false
    @State private var connectError: String?
    @State private var showingScanner = false

    @State private var balanceSats: Int?
    /// The link `balanceSats` was read from.
    @State private var balanceURI = ""
    @State private var loadingBalance = false
    @State private var balanceError: String?

    var body: some View {
        Group {
            if wallet.hasNWC { linked } else { connect }
        }
        .task(id: configService.config.nwcURI) {
            // Connect just read this link's balance: don't ask twice.
            if balanceURI == configService.config.nwcURI, balanceSats != nil { return }
            balanceSats = nil
            balanceError = nil
            if wallet.hasNWC { await fetchBalance() }
        }
    }

    // MARK: - No link yet

    private var connect: some View {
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
                balanceSats = msat / 1000
                balanceURI = uri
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
