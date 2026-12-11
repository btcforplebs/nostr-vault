import SwiftUI

/// Your devices on a phone (DevicesPage), or that computer's page when
/// `vaultID` is set; on a Mac, this vault's own web address.
struct MacSyncSettingsPage: View {
    var vaultID: String?

    var body: some View {
        #if os(iOS)
        if let vault = ConfigService.shared.config.desktopVaultsInEffect.first(where: { $0.id == vaultID }) {
            DevicePage(entryID: DevicesPageLogic.Entry(device: nil, vault: vault).id)
        } else {
            DevicesPage()
        }
        #else
        MacRelayDomainSettingsView()
        #endif
    }
}
