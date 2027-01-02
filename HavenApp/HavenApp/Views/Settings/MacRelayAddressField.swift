import SwiftUI

#if os(macOS)
/// The relay address field with a Clear button (the Mac). Shown on the
/// domain page and, with Public on the web off, on that page too, so an old
/// domain the card and links still use can be taken out. Clearing asks first:
/// anything reaching this vault through a tunnel on that address stops
/// signing in.
struct MacRelayAddressField: View {
    @EnvironmentObject var configService: ConfigService
    @State private var confirmingClear = false

    private var address: String { configService.config.sanitizedRelayURL }

    var body: some View {
        HStack(spacing: 8) {
            CommitOnEndTextField("Relay address", text: Binding(
                get: { configService.config.relayURL },
                // Listed: the public lists change with it (OwnDomainListing).
                set: { OwnDomainListing.shared.setAddress($0) }
            ), prompt: "relay.yourdomain.com")
                .font(.system(.body, design: .monospaced))
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                // In a Form the title would sit beside the field as a label;
                // the prompt shows inside it instead.
                .labelsHidden()
            if !address.isEmpty {
                Button("Clear") { confirmingClear = true }
                    .accessibilityHint(Text("Removes this vault's web address"))
            }
        }
        .alert("Clear the relay address?", isPresented: $confirmingClear) {
            Button("Clear", role: .destructive) { OwnDomainListing.shared.setAddress("") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(MacRelayAddressField.clearWarning(address))
        }
    }

    static func clearWarning(_ address: String) -> String {
        "Sign-in through a tunnel on \(address) will stop working. Your vault keeps running and your devices still reach it over the mesh."
    }
}
#endif
