import SwiftUI

/// "Stream sats while listening" (F4 design §4c-§4d, calls 2 and 7). Off by
/// default. Pays from the built-in wallet, in batches, never more than the
/// caps (fees included). The day cap counts this device only.
struct ValueStreamSettingsSection: View {
    @ObservedObject private var stream = ValueStreamService.shared

    var body: some View {
        Section {
            Toggle("Stream sats while listening", isOn: $stream.settings.enabled)
            if stream.settings.enabled {
                Stepper(value: $stream.settings.satsPerMinute, in: 1...1_000, step: rateStep) {
                    row("Rate", "\(stream.settings.satsPerMinute) sats/min")
                }
                Stepper(value: $stream.settings.capPerEpisode, in: 10...100_000, step: 50) {
                    row("Most per episode", "\(stream.settings.capPerEpisode) sats")
                }
                Stepper(value: $stream.settings.capPerDay, in: 50...1_000_000, step: 250) {
                    row("Most per day", "\(stream.settings.capPerDay) sats")
                }
                row("Paid today", "\(stream.paidToday) sats")
            }
        } header: {
            Text("Streaming sats")
        } footer: {
            Text("Pays the podcaster or artist per minute you listen, from your built-in wallet, in batches of 50 sats or more. Fees count toward the limits. Each account has its own switch. The rate and limits are for this device, all accounts together. Recipients that only take keysend are skipped.")
        }
    }

    private var rateStep: Int { stream.settings.satsPerMinute < 20 ? 1 : 5 }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundColor(.secondary).monospacedDigit()
        }
    }
}
