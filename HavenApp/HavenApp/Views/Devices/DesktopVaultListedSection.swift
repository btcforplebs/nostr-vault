import SwiftUI

#if os(iOS)
/// A Vault's "Listed publicly" switches (Desktop Vaults P4, §2.3, §2.4):
/// relays (10002), DM inbox (10050) and media servers (10063) by its web
/// address, plus media over the Mesh (10063 `fipsmesh`), Beta and off by
/// default (Logen 13:42Z). There is no mesh relay switch yet (Logen 13:53Z).
/// Each switch reads the newest published list and each tap changes only this
/// Vault's entry in it (DesktopVaultListEdit, rule 7). A bare IP address is
/// never listed (rule 8). Android twin: inside `DesktopVaultDetailScreen.kt`.
struct DesktopVaultListedSection: View {
    let vault: DesktopVault
    @Binding var lists: [DesktopVaultList: [[String]]]
    let loading: Bool
    /// Reads the lists again after a failed load.
    let onRetry: () -> Void
    @EnvironmentObject var configService: ConfigService
    @State private var busy: Set<String> = []
    @State private var line: String?

    var body: some View {
        Section {
            if vault.httpsURL != nil {
                webSwitch(.relays, title: "Your relays", detail: "Others read your posts here")
                webSwitch(.inbox, title: "Message inbox", detail: "Others send you messages here")
                webSwitch(.media, title: "Photo storage", detail: "Others load your photos here")
            }
            if vault.meshNpub != nil {
                meshMediaSwitch
            }
            if loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading your lists…").font(.appCaption).foregroundColor(.secondary)
                }
            } else if DesktopVaultList.allCases.contains(where: { lists[$0] == nil }) {
                Button("Try Again", action: onRetry)
            }
        } header: {
            Text("Show it in your public lists")
        } footer: {
            footer
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let line {
            Text(line).foregroundColor(.orange)
        } else if let https = vault.httpsURL, DesktopVaultsEditing.isIPHost(https) {
            Text(DesktopVaultsEditing.ipHostMessage + " It still syncs over this address.")
        } else if !loading, DesktopVaultList.allCases.contains(where: { lists[$0] == nil }) {
            Text(DesktopVaultListEdit.notLoadedMessage)
        } else if DesktopVaultList.allCases.contains(where: { list in
            lists[list].map { DesktopVaultsLists.overGuidance($0, list: list) } ?? false
        }) {
            Text(DesktopVaultsLists.overGuidanceNote)
        } else {
            Text("These lists are public. Turning a switch on puts this computer after your other computers and before your own entries.")
        }
    }

    // MARK: Switches

    private func webSwitch(_ list: DesktopVaultList, title: String, detail: String) -> some View {
        let ipHost = vault.httpsURL.map(DesktopVaultsEditing.isIPHost) ?? true
        return Toggle(isOn: binding(.web, list)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.appCaption).foregroundColor(.secondary)
            }
        }
        .disabled(ipHost || lists[list] == nil || busy.contains(key(.web, list)))
    }

    private var meshMediaSwitch: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: binding(.mesh, .media)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Let people load your public photos from it")
                    Text("Listed in your photo storage after the web ones, for apps that can reach it directly. Auto-Mirror copies there too.")
                        .font(.appCaption)
                        .foregroundColor(.secondary)
                }
            }
            .disabled(lists[.media] == nil || busy.contains(key(.mesh, .media)))
        }
    }

    private func key(_ path: DesktopVaultPath, _ list: DesktopVaultList) -> String { "\(path.rawValue)|\(list.rawValue)" }

    private func binding(_ path: DesktopVaultPath, _ list: DesktopVaultList) -> Binding<Bool> {
        Binding(
            get: { lists[list].map { DesktopVaultsLists.isListed(vault, path: path, in: list, tags: $0) } ?? false },
            set: { on in set(on, path: path, list: list) })
    }

    private func set(_ on: Bool, path: DesktopVaultPath, list: DesktopVaultList) {
        if on, path == .web, let https = vault.httpsURL, DesktopVaultsEditing.isIPHost(https) {
            line = DesktopVaultsEditing.ipHostMessage
            return
        }
        let k = key(path, list)
        busy.insert(k)
        line = nil
        DesktopVaultListEdit.set(on, vault: vault, path: path, list: list) { outcome in
            busy.remove(k)
            if let message = outcome.message {
                line = message
                return
            }
            // Show the change now; the relays echo it back later.
            if case .tags(let next) = DesktopVaultsLists.switching(on, vault, path: path, in: list, tags: lists[list],
                                                                   vaults: configService.config.desktopVaultsInEffect) {
                lists[list] = next
            }
        }
    }
}
#endif
