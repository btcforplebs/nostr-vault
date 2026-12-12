import SwiftUI

/// Settings › Feed › Low Data: Auto, On or Off (NV 3.5 media engine, E1).
/// Auto follows the system's Low Data Mode. What it changes is MediaPolicy:
/// small copies of photos, a tap for photos over 5 MB, video stills only,
/// no banners or link-card pictures, slower background sync.
/// Web twin: `web-vault/src/components/LowDataPicker.jsx`; Android twin:
/// `ui/screens/settings/LowDataSection.kt`.
struct LowDataSettingsSection: View {
    @EnvironmentObject var configService: ConfigService
    @ObservedObject private var light = LightMediaMode.shared

    private var picked: Binding<MediaPolicy.LowDataMode> {
        Binding(
            get: { MediaPolicy.LowDataMode.normalized(configService.config.lowDataMode) },
            set: { newValue in
                guard newValue.rawValue != configService.config.lowDataMode else { return }
                configService.config.lowDataMode = newValue.rawValue
                configService.save()
            }
        )
    }

    var body: some View {
        Section {
            Picker("Low Data", selection: picked) {
                Text("Auto").tag(MediaPolicy.LowDataMode.auto)
                Text("On").tag(MediaPolicy.LowDataMode.on)
                Text("Off").tag(MediaPolicy.LowDataMode.off)
            }
            .accessibilityIdentifier("media.lowData")
        } header: {
            Text("Data Use")
        } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        let what = "Low Data loads small copies of photos, asks before files over 5 MB, shows video stills without loading the clip, and syncs less often in the background."
        switch picked.wrappedValue {
        case .auto:
            return "Auto turns it on with Low Data Mode\(light.lowData ? " (on now)" : ""). " + what
        case .on, .off:
            return what
        }
    }
}
