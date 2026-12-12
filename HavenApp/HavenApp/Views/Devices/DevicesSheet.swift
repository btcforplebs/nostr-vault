import SwiftUI

#if os(iOS)
/// Vault Mesh as a sheet, opened from the Profile tab's mesh button and
/// the profile picture's hold menu.
struct DevicesSheet: View {
    @EnvironmentObject var configService: ConfigService
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            DevicesPage()
                .environmentObject(configService)
                .settingsPage("Vault Mesh")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", action: onClose)
                            .foregroundColor(.accentText)
                    }
                }
        }
    }
}
#endif
