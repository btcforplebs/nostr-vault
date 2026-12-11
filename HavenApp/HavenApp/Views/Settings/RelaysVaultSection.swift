import SwiftUI

/// Settings › Relays › Your Vault (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md
/// §1.1 section 4): this device's own relay, never a relay choice, with
/// whether it is running. A Mac relay others can reach shows too, since it is
/// in the lists, and on iPhone the desktop Vault entries of the published
/// lists (set on each Vault's page). Twin of web's Your Vault section.
struct RelaysVaultSection: View {
    let ownRelay: String
    var desktopRelays: [[String]] = []
    var desktopInboxes: [String] = []
    @ObservedObject private var relayManager = RelayProcessManager.shared

    private var here: String {
        #if os(macOS)
        return "On this Mac"
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? "On this iPad" : "On this iPhone"
        #endif
    }

    private var state: (text: String, dot: RelayStatusLine.Dot) {
        if relayManager.isApplyingConfig { return ("Restarting…", .yellow) }
        if relayManager.isBooting { return ("Starting…", .yellow) }
        return relayManager.isRunning ? (RelaysPageLogic.Words.vaultRunning, .green) : ("Stopped", .red)
    }

    var body: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.connected.to.line.below")
                    .foregroundColor(.accentText)
                    .accessibilityHidden(true)
                Text(here).font(.appBody)
                Spacer(minLength: 8)
                RelayStatusDot(dot: state.dot)
                Text(state.text).font(.appCaption).foregroundColor(.secondary)
            }
            .accessibilityElement(children: .combine)
            if !ownRelay.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "globe").foregroundColor(.teal).accessibilityHidden(true)
                    Text(RelayMatrix.label(ownRelay)).font(.appBody).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text("On the web").font(.appCaption).foregroundColor(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text(RelaysPageLogic.Words.vault)
        } footer: {
            Text(ownRelay.isEmpty ? RelaysPageLogic.Words.vaultFooter
                 : RelaysPageLogic.Words.vaultFooter + " " + RelaysPageLogic.Words.vaultOnWeb(RelayMatrix.label(ownRelay)))
        }
        #if os(iOS)
        DesktopVaultEntryRows(relays: desktopRelays, inboxes: desktopInboxes)
        #endif
    }
}
