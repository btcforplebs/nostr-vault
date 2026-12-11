import SwiftUI

#if os(iOS)
/// Your devices as a sheet, opened from the profile picture's hold menu.
struct DevicesSheet: View {
    @EnvironmentObject var configService: ConfigService
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            DevicesPage()
                .environmentObject(configService)
                .settingsPage("Your devices")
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
