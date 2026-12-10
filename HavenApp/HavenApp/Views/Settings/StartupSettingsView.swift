import SwiftUI

/// Mac only in the sidebar: when the relay comes up, and whether the app
/// shows in the Dock.
/// iPhone shows auto-start inline in the Settings list instead.
struct StartupSettingsView: View {
    @EnvironmentObject var configService: ConfigService

    var body: some View {
        Form {
            Section {
                #if os(macOS)
                Toggle("Launch at Login", isOn: $configService.config.launchAtLogin)
                #endif
                Toggle(isOn: $configService.config.autoStartRelay) {
                    Text("Start Vault Automatically").settingInfo(.relayAutoStart)
                }
                #if os(macOS)
                RunInBackgroundToggle()
                ShowInDockToggle()
                #endif
            }
        }
        .warmFormBackground()
        .groupedFormStyleCompat()
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
