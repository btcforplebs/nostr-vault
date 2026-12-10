#if os(macOS)
import SwiftUI

/// Settings › Your Vault › Startup: the Dock icon on or off (DockIcon).
/// The menu bar item stays either way.
struct ShowInDockToggle: View {
    @AppStorage(DockIcon.defaultsKey) private var shown = true

    var body: some View {
        Toggle(isOn: Binding(get: { shown }, set: { DockIcon.set($0); shown = $0 })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Show in Dock")
                Text("Off keeps Nostr Vault in the menu bar only.")
                    .font(.appCaption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
