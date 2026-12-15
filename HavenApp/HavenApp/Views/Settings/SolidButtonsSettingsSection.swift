import SwiftUI

/// Settings › Appearance › Buttons: the Solid Buttons switch (`SolidChrome`).
struct SolidButtonsSettingsSection: View {
    @ObservedObject private var solid = SolidChrome.shared

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { solid.isOn }, set: { solid.set($0) })) {
                Label("Solid Buttons", systemImage: "button.horizontal.fill")
            }
            .accessibilityIdentifier("appearance.solidButtons")
        } header: {
            Text("Buttons")
        } footer: {
            Text("On, bars, pills, menus and floating buttons get a solid fill and a clear edge instead of see-through glass.")
        }
    }
}
