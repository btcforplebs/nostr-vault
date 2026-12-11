import SwiftUI

#if os(iOS)
/// A computer's page › Its web address: the optional https address it is
/// also reached at (was the desktop Vault page's "How it's reached"). It
/// can't change while a public list names it, or while a list is unread.
struct DeviceWebAddressSection: View {
    let vault: DesktopVault
    let lists: [DesktopVaultList: [[String]]]
    let loading: Bool
    @EnvironmentObject var configService: ConfigService
    @State private var address = ""
    @State private var addressLine: String?

    var body: some View {
        Section {
            HStack {
                TextField("https://vault.example.com", text: $address)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .disabled(lockedLine != nil)
                if address != (vault.httpsURL ?? "") {
                    Button("Save", action: save)
                        .buttonStyle(.borderless)
                }
            }
            if let addressLine {
                Text(addressLine).font(.appCaption).foregroundColor(.orange)
            } else if let lockedLine {
                Text(lockedLine).font(.appCaption).foregroundColor(.secondary)
            }
        } header: {
            Text("Its web address")
        } footer: {
            if vault.meshNpub == nil {
                Text("Over the web it holds your public posts, photos and messages. Drafts and private files need it added with Add a device.")
            } else if vault.httpsURL == nil {
                Text("Optional. Without one, everything goes straight between your devices.")
            } else {
                Text("Your devices try the direct link first and this address after. Drafts and private files never go over the web.")
            }
        }
        .onAppear { address = vault.httpsURL ?? "" }
    }

    /// The address can change only once every list is read and none names
    /// it: a list still loading (or that failed to) may name the old host,
    /// which would be left listed with no device (Tron should-fix 4, #2511).
    private var lockedLine: String? {
        if loading { return "Checking your public lists…" }
        if DesktopVaultList.allCases.contains(where: { lists[$0] == nil }) {
            return "Your public lists couldn't be read, so the address can't change now."
        }
        let listed = DesktopVaultList.allCases.contains { list in
            lists[list].map { DesktopVaultsLists.isListed(vault, path: .web, in: list, tags: $0) } ?? false
        }
        return listed ? "Turn off \"Show it in your public lists\" below first to change the address." : nil
    }

    private func save() {
        var line: String?
        configService.editDesktopVaults { line = $0.setDesktopVaultAddress(id: vault.id, to: address) }
        addressLine = line
        if line == nil {
            address = configService.config.desktopVaultsInEffect.first { $0.id == vault.id }?.httpsURL ?? ""
        }
    }
}

/// A computer reached at a web address: its last copy over the web.
struct DeviceWebSyncSection: View {
    let vault: DesktopVault
    @EnvironmentObject var configService: ConfigService

    var body: some View {
        if let line {
            Section {
                Text(line).font(.appCaption).foregroundColor(.secondary)
                if isSyncSlot { MacRelaySyncStatusView() }
            } header: {
                Text("Copying over the web")
            }
        }
    }

    /// The computer the web copy runs against today (the one-slot setting).
    private var isSyncSlot: Bool {
        guard let host = vault.hostKey else { return false }
        return RelayConfiguration.macRelayURL(config: configService.config).contains(host)
    }

    private var line: String? {
        guard let https = vault.httpsURL else { return nil }
        let url = "wss://" + DesktopVaultsLogic.base(https)
        let status = RelayConfiguration.macSyncStatus(under: configService.relayDataDir, vaultURL: url)
        // The shared sync line, in the page's words (copy, not sync).
        return RelayConfiguration.macSyncRowDetail(status, macURL: url) {
            $0.formatted(.relative(presentation: .named))
        }
        .replacingOccurrences(of: "synced", with: "copied")
        .replacingOccurrences(of: "Synced", with: "Copied")
    }
}
#endif
