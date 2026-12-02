import SwiftUI

/// Settings › Who Can Reach You › Message Requests: how far out your Web of
/// Trust reaches the Messages inbox (`DMTrust.trusted(hops:...)`). Everyone
/// further out lands in Requests. Kept on this device, for every account.
/// Android twin: `MessageRequestsHopsSection.kt`.
struct MessageRequestsHopsSection: View {
    @AppStorage(DMTrust.hopsKey) private var saved = DMTrust.defaultHops

    private var hops: Binding<Int> {
        Binding(get: { DMTrust.hops(saved: saved) }, set: { saved = DMTrust.hops(saved: $0) })
    }

    var body: some View {
        Section {
            Stepper(value: hops, in: DMTrust.hopsRange) {
                HStack {
                    Text("Trust out to")
                    Spacer()
                    Text(hops.wrappedValue == 1 ? "1 hop" : "\(hops.wrappedValue) hops")
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
            .accessibilityValue(Text(DMTrust.hopsText(hops.wrappedValue)))
        } header: {
            Text("Message Requests")
        } footer: {
            Text("Messages from people this close reach your inbox: 1 hop is the people you follow, 2 adds the people they follow, 3 to 5 use your desktop Vault's rankings. Everyone further out goes to Requests and never notifies. Anyone you have written to is always in your inbox.")
        }
    }
}
