import SwiftUI

struct WalletSettingsView: View {
    @EnvironmentObject var configService: ConfigService
    /// The wallet slot on this Nostr account (NIP-78, Wisp's format), and
    /// whose account it was read for: an action on another account's state
    /// would publish into the wrong slot.
    @State private var backupStatus: NWCBackup.Status = .unknown
    @State private var backupStatusAccount = ""
    @State private var backupChecked = false
    @State private var backupBusy = false
    @State private var backupError: String?

    @State private var confirmingDisconnect = false

    /// One tap deeper than the Wallet screen's NWC card: the link's details,
    /// Disconnect, and the copy saved on the Nostr account. Pasting a link,
    /// the balance and the zap settings live on the Wallet screen itself.
    var body: some View {
        Form {
            if !currentWallet.isEmpty {
                connectionSection
            }

            if backupChecked {
                accountBackupSection
            } else {
                Section {
                    HStack {
                        Text("Checking your Nostr account for a saved wallet…")
                            .foregroundColor(.secondary)
                        Spacer()
                        ProgressView().controlSize(.small)
                    }
                }
            }
        }
        .warmFormBackground()
        .groupedFormStyleCompat()
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onChange(of: configService.config.nwcURI) { _, _ in
            backupError = nil
        }
        .task(id: configService.activeAccountHexPubkey) {
            await refreshBackupStatus(askSigner: false)
        }
        .confirmationDialog("Disconnect this wallet?", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { WalletState.shared.disconnectNWC() }
        } message: {
            Text("Nostr Vault forgets the link on this device. The wallet and its sats are not touched, and a copy saved on your Nostr account stays there.")
        }
    }

    // MARK: - Connection

    private var connectionSection: some View {
        Section {
            if let host = WalletRules.nwcRelayHost(currentWallet) {
                LabeledContent("Relay", value: host)
            }
            if let wallet = try? NWCService.parseURI(currentWallet) {
                LabeledContent("Wallet") {
                    Text(String(wallet.pubkey.prefix(8)) + "…" + String(wallet.pubkey.suffix(4)))
                        .font(.system(.body, design: .monospaced))
                        .foregroundColor(.secondary)
                }
            }
            Button("Disconnect", role: .destructive) { confirmingDisconnect = true }
        } header: {
            Text("Wallet Connect").settingInfo(.walletNWC)
        }
    }

    // MARK: - Wallet saved on the Nostr account

    private var currentWallet: String {
        configService.config.nwcURI.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var savedDay: String {
        guard let at = backupStatus.savedAt else { return "" }
        return Date(timeIntervalSince1970: TimeInterval(at)).formatted(date: .abbreviated, time: .omitted)
    }

    @ViewBuilder
    private var accountBackupSection: some View {
        Section {
            switch backupStatus {
            case .unknown:
                Text("Couldn't check your Nostr account for a saved wallet.")
                    .foregroundColor(.secondary)
                Button("Check again") { Task { await refreshBackupStatus(askSigner: false) } }
            case .empty:
                if currentWallet.isEmpty {
                    Text("No wallet saved on your Nostr account.")
                        .foregroundColor(.secondary)
                } else {
                    saveToggle(isOn: false)
                }
                // One relay's answer decides "empty"; a slower one may still
                // hold a wallet, so it can be asked again.
                Button("Check again") { Task { await refreshBackupStatus(askSigner: false) } }
                    .disabled(backupBusy)
            case .saved(let uri, _):
                if currentWallet.isEmpty {
                    Button {
                        WalletState.shared.connectNWC(uri)
                    } label: {
                        Label("Use saved wallet", systemImage: "arrow.down.circle")
                    }
                } else {
                    saveToggle(isOn: uri == currentWallet)
                }
            case .needsSigner:
                Text("A wallet is saved on your Nostr account (\(savedDay)). Your signer has to open it.")
                    .foregroundColor(.secondary)
                Button("Load with signer") { Task { await refreshBackupStatus(askSigner: true) } }
                    .disabled(backupBusy)
                replaceButton
            case .unreadable:
                Text("A wallet is saved on your Nostr account (\(savedDay)), but this device can't read it.")
                    .foregroundColor(.secondary)
                Button("Try again") { Task { await refreshBackupStatus(askSigner: true) } }
                    .disabled(backupBusy)
                replaceButton
            }
            // Offered whenever a wallet may be on the account: removing needs
            // no proof it is there (see NWCBackup.Status.offersRemove).
            if backupStatus.offersRemove(current: currentWallet) {
                Button("Remove from my account", role: .destructive) { runBackupAction(save: false) }
                    .disabled(backupBusy)
            }
        } header: {
            HStack {
                Text("Your Nostr account")
                if backupBusy {
                    Spacer()
                    ProgressView().controlSize(.small)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if case .saved(let uri, _) = backupStatus, !currentWallet.isEmpty, uri != currentWallet {
                    Text("Your account holds a different wallet, saved \(savedDay). Turning this on replaces it.")
                } else if case .saved = backupStatus, currentWallet.isEmpty {
                    Text("Saved \(savedDay). It may have come from Nostr Vault on another device or from Wisp.")
                }
                Text("Stored encrypted to your key (NIP-44) on your relays, so Nostr Vault on your other devices, or Wisp, can use it. Anyone who has your key can read it and spend from this wallet.")
                if let backupError {
                    Text(backupError).foregroundColor(.red)
                }
            }
        }
    }

    /// Saving needs no read: with a wallet in use, a slot this device can't
    /// read can still be replaced by it.
    @ViewBuilder
    private var replaceButton: some View {
        if !currentWallet.isEmpty {
            Button("Save this wallet instead") { runBackupAction(save: true) }
                .disabled(backupBusy)
        }
    }

    private func saveToggle(isOn: Bool) -> some View {
        Toggle("Save wallet to my Nostr account", isOn: Binding(
            get: { isOn },
            set: { runBackupAction(save: $0) }
        ))
        .disabled(backupBusy)
    }

    private func refreshBackupStatus(askSigner: Bool) async {
        let account = configService.activeAccountHexPubkey
        if account != backupStatusAccount {
            backupStatus = .unknown
            backupChecked = false
        }
        backupStatusAccount = account
        backupBusy = askSigner
        let status = await NWCBackupService.status(for: account, askSigner: askSigner, nostrService: NostrService.shared)
        // A switch while the lookup ran: that answer belongs to someone else.
        guard configService.activeAccountHexPubkey == account else { return }
        backupStatus = status
        backupChecked = true
        backupBusy = false
    }

    /// Saves the wallet in use (`save`) or takes the slot off, as the account
    /// the screen shows. Locked to that account all the way to publishing.
    private func runBackupAction(save: Bool) {
        guard !backupBusy else { return }
        let lock = ModePostPublisher.lockAccount(configService: configService)
        guard lock.hex == backupStatusAccount else {
            backupError = NWCBackupService.BackupError.accountChanged.localizedDescription
            Task { await refreshBackupStatus(askSigner: false) }
            return
        }
        let uri = configService.config.nwcURI
        backupBusy = true
        backupError = nil
        Task {
            var next: NWCBackup.Status?
            do {
                if save {
                    try await NWCBackupService.save(uri, lockedTo: lock, nostrService: NostrService.shared)
                    next = NWCBackup.plaintext(forSaving: uri).map { .saved(uri: $0, savedAt: Int64(Date().timeIntervalSince1970)) }
                } else {
                    try await NWCBackupService.clear(lockedTo: lock, nostrService: NostrService.shared)
                    next = .empty
                }
            } catch {
                backupError = error.localizedDescription
            }
            // Only the account it was done for gets the new state.
            if let next, configService.activeAccountHexPubkey == lock.hex { backupStatus = next }
            backupBusy = false
        }
    }
}
