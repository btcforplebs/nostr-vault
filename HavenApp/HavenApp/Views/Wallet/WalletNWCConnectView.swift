import SwiftUI

/// The Wallet screen's NWC card with no link yet. NWC is the only way to add
/// a wallet (Logen 2026-12-11): Minibits first and recommended (Get it, then
/// Connect it), any other NWC wallet under "Other wallet". Connect tests the
/// link (`get_balance`) before keeping it. `WalletNWCCard` shows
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
    @State private var showingOther = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WalletCardHeader(title: "YOUR OWN WALLET", systemImage: "bolt.fill", tint: .havenZapGold)
            minibits
            Divider()
            DisclosureGroup(isExpanded: $showingOther) {
                otherWallet.padding(.top, 8)
            } label: {
                Text("Other wallet")
                    .font(.appSystem(size: 15, weight: .semibold))
                    .foregroundColor(.primary)
            }
            .tint(.secondary)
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

    // MARK: - Any other NWC wallet

    /// Alby Hub, Primal, Coinos…: paste or scan its link, Connect tests it.
    private var otherWallet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Any wallet with Nostr Wallet Connect works, such as Alby Hub, Primal or Coinos. Paste its connection link.")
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
                        // Short here: the note under the button names Minibits.
                        Text(testing ? "Checking…" : "Connect")
                            .font(.appSystem(size: 15, weight: .semibold))
                    }
                    .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.havenPurple)
                .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || testing)
            }
            wakingNote
            if let connectError {
                Text(connectError)
                    .font(.appCaption)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Minibits first (Logen 2026-12-11)

    /// Minibits, recommended: Get it, then Connect it. Minibits has no link
    /// that makes a connection for another app (its own source, 2026-12-11),
    /// so Connect is: make one in Minibits, copy it, come back, one tap.
    private var minibits: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "bolt.circle.fill")
                    .font(.appSystem(size: 34))
                    .foregroundColor(.havenZapGold)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Minibits")
                            .font(.appSystem(size: 17, weight: .semibold))
                        Text("RECOMMENDED")
                            .font(.appSystem(size: 10, weight: .bold))
                            .foregroundColor(.onAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.havenPurple))
                    }
                    Text("A free bitcoin wallet for your phone. Your zaps are paid from it.")
                        .font(.appSystem(size: 13))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)

            stepRow(1, "Get Minibits") {
                Link(destination: WalletRules.minibitsAppStoreURL) {
                    Label("Get Minibits", systemImage: "arrow.down.app.fill")
                        .font(.appSystem(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(.havenPurple)
                .accessibilityHint("Opens Minibits on the App Store")
                #if os(macOS)
                Text("Minibits runs on your iPhone. Connect it there, or copy its link to this Mac.")
                    .font(.appSystem(size: 12))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                #endif
            }

            stepRow(2, "Connect Minibits") {
                Text("In Minibits, open Settings › Nostr Wallet Connect › Add. Name it Nostr Vault, set a daily limit of 1000 and tap Save. On the new row, tap the QR icon, then the copy icon, and come back.")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(action: pasteAndConnect) {
                        HStack(spacing: 6) {
                            if testing { ProgressView().controlSize(.small) }
                            Label(testing ? WalletAppRules.checkingLabel(input) : "Paste link from Minibits",
                                  systemImage: testing ? "bolt.horizontal" : "doc.on.clipboard")
                                .font(.appSystem(size: 15, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.havenPurple)
                    .disabled(testing)
                    .tutorialAnchor(TutorialContent.walletConnectButton)
                    #if os(iOS)
                    Button { showingScanner = true } label: {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.appSystem(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Scan QR code")
                    #endif
                }
                if !showingOther { wakingNote }
                if !showingOther, let connectError {
                    Text(connectError)
                        .font(.appCaption)
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// While a Minibits link is tested: the wait is long on purpose.
    @ViewBuilder
    private var wakingNote: some View {
        if testing, WalletAppRules.isMinibits(input) {
            Text("Minibits can take up to 45 seconds to wake up. Keep this screen open.")
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stepRow<Content: View>(_ n: Int, _ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(n)")
                    .font(.appSystem(size: 12, weight: .bold, design: .rounded))
                    .foregroundColor(.onAccent)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.havenPurple))
                Text(title)
                    .font(.appSystem(size: 14, weight: .semibold))
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func pasteAndConnect() {
        guard let text = PlatformClipboard.getString()?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            connectError = "Nothing copied yet. In Minibits, copy the connection link, then tap Paste link from Minibits."
            return
        }
        guard WalletRules.looksLikeNWC(text) else {
            connectError = "What you copied isn't a Minibits connection link. In Minibits, tap the QR icon on the Nostr Vault row, then the copy icon."
            return
        }
        input = text
        connectTapped()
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
                // Logen 2026-12-11 kept this rule; the wait is long enough for a
                // sleeping Minibits to be woken by its push (WalletAppRules).
                let msat = try await NWCService.getBalance(uri: uri, timeout: WalletAppRules.connectTestWait)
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
            } catch NWCService.NWCError.timedOut {
                connectError = WalletAppRules.connectTimedOut(uri)
            } catch {
                connectError = "The wallet didn't answer: \(error.localizedDescription) Check the link and that the wallet is online."
            }
            testing = false
        }
    }
}
