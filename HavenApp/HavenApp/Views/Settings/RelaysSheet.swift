import SwiftUI

#if os(iOS)
/// Settings › Relays as a sheet, opened from the profile picture's menu
/// (Relay settings, Relays page plan A-O11), as `MeshSettingsSheet` is for
/// Mesh settings. The page's own Done closes it once nothing is unsaved;
/// with unsaved changes its Back asks first.
struct RelaysSheet: View {
    @EnvironmentObject var configService: ConfigService

    var body: some View {
        NavigationStack {
            RelayMatrixView(inSheet: true)
                .environmentObject(configService)
                .navigationTitle("Relays")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}
#endif
