import SwiftUI

/// A device's page › Remove this device: one remove for every kind. A
/// computer that is also in your public lists asks once, "Also take it out
/// of your public lists?" (was Delete this Vault, then remove the device a
/// second time).
struct DeviceRemoveSection: View {
    let entry: DevicesPageLogic.Entry
    let onRemoved: () -> Void
    /// The unlist stopped part way: some lists already went out without the
    /// Vault, so the page re-reads them (its switches would show it listed).
    var onListsChanged: () -> Void = {}
    @EnvironmentObject var configService: ConfigService
    @State private var askRemove = false
    @State private var askLists = false
    @State private var removing = false
    @State private var failLine: String?

    var body: some View {
        Section {
            Button(role: .destructive) {
                if entry.vault != nil, entry.vault?.archy == nil { askLists = true } else { askRemove = true }
            } label: {
                if removing {
                    HStack { ProgressView(); Text("Taking it out of your lists…") }
                } else {
                    Text("Remove this device")
                }
            }
            .disabled(removing)
        } footer: {
            if let failLine {
                Text(failLine).foregroundColor(.orange)
            } else if entry.vault?.archy != nil {
                Text("This device stops copying with it. To shut this device out as well, remove it on the vault's setup page.")
            } else {
                Text(DevicesPageLogic.removeFooter(entry.kind))
            }
        }
        .confirmationDialog("Remove \(entry.name)?", isPresented: $askRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { removeDevice() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Also take \(entry.name) out of your public lists?", isPresented: $askLists,
                            titleVisibility: .visible) {
            Button("Yes, take it out", role: .destructive) { removeVault(unlist: true) }
            Button("No, leave my lists as they are") { removeVault(unlist: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Yes removes its addresses from your relays, message inbox and photo storage. No leaves them there as ordinary entries.")
        }
    }

    private func removeDevice() {
        if let vault = entry.vault, let archy = vault.archy {
            configService.editDesktopVaults { $0.deleteDesktopVault(id: vault.id) }
            MeshCopyV2Service.shared.forget(peer: archy.peer)
            ArchyVaultRoute.shared.release(vaultID: archy.vaultID)
            onRemoved()
            return
        }
        guard let device = entry.device else {
            onRemoved()
            return
        }
        #if os(iOS)
        FipsMeshDevices.remove(device, config: configService)
        #else
        configService.config.meshDevices = MeshDevicesLogic.removing(npub: device.npub, from: configService.config.meshDevices)
        configService.save()
        MeshCopyV2Service.shared.forget(peer: device.npub)
        MacFipsMeshService.shared.sync()
        #endif
        onRemoved()
    }

    /// The Vault first (and its list entries, when asked), then the device.
    /// A list that couldn't be changed stops it, so nothing is left listed
    /// with no device behind it.
    private func removeVault(unlist: Bool) {
        guard let vault = entry.vault else { return removeDevice() }
        failLine = nil
        guard unlist else {
            dropVault(vault, unlisted: false)
            return
        }
        removing = true
        DesktopVaultListEdit.remove(vault) { outcome in
            removing = false
            switch outcome {
            case .published, .unchanged:
                dropVault(vault, unlisted: true)
            default:
                failLine = (outcome.message ?? DesktopVaultListEdit.notLoadedMessage) + " This device wasn't removed."
                if case .partlyPublished = outcome { onListsChanged() }
            }
        }
    }

    private func dropVault(_ vault: DesktopVault, unlisted: Bool) {
        configService.editDesktopVaults {
            $0.deleteDesktopVault(id: vault.id)
            if unlisted { $0.dropMirrors(onHost: vault.hostKey) }
        }
        // Its media entry is no longer this phone's to drop: after "No, leave
        // my lists" a later Media Servers Save must keep it (should-fix 3).
        if let host = vault.hostKey { NostrService.forgetManagedServer(host: host) }
        removeDevice()
    }
}
