import SwiftUI

/// Settings › Relays as a sheet, opened from the profile picture's menu
/// (Relay settings, Relays page plan A-O11) and from My Relays on the Relays
/// screen, as `MeshSettingsSheet` is for Mesh settings. On iPhone and iPad
/// the page's own Done closes it once nothing is unsaved; with unsaved
/// changes its Back asks first. The page has no Back on the Mac, so Done is
/// always there and asks.
struct RelaysSheet: View {
    var title = "Relays"
    @EnvironmentObject var configService: ConfigService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            #if os(iOS)
            RelayMatrixView(inSheet: true)
                .environmentObject(configService)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
            #else
            RelayMatrixView()
                .environmentObject(configService)
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { MediaServersLeaveGuard.relays.requestLeave { dismiss() } }
                    }
                }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 520, idealHeight: 680)
        #endif
    }
}
