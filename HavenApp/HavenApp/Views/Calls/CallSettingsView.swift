import SwiftUI

/// Settings › Calls: how long a call rings, and how old a call signal may
/// be before it is ignored (Logen, go 26ee9eed). Android twin:
/// ui/screens/settings/CallSettingsScreen.kt.
struct CallSettingsView: View {
    @State private var ringSeconds = CallSettings.ringSeconds()
    @State private var staleSeconds = CallSettings.staleSeconds()

    private let ringChoices = [15, 30, 45, 60, 90, 120]
    private let staleChoices = [10, 20, 30, 45, 60]

    var body: some View {
        Form {
            Section {
                Picker("Ring for", selection: $ringSeconds) {
                    ForEach(ringChoices, id: \.self) { Text("\($0) seconds").tag($0) }
                }
                Picker("Ignore call signals older than", selection: $staleSeconds) {
                    ForEach(staleChoices, id: \.self) { Text("\($0) seconds").tag($0) }
                }
            } footer: {
                Text("Only people you follow can ring you. A call is direct: once it's accepted, the other person sees your internet address (IP), never your home network. A call that can't connect directly ends with the reason.")
            }
        }
        .navigationTitle("Calls")
        .onChange(of: ringSeconds) { _, value in CallSettings.setRingSeconds(value) }
        .onChange(of: staleSeconds) { _, value in CallSettings.setStaleSeconds(value) }
    }
}
