import SwiftUI

#if os(iOS)
/// A spare phone's page › Waiting to send: what waits to go to it, Send now,
/// and how the last send went. Adding the spare phone is Add a device.
struct HomeVaultSection: View {
    @ObservedObject private var sender = HomeVaultSender.shared

    var body: some View {
        Section {
            HStack {
                Text(sender.queue.isEmpty ? "Nothing waiting" : "\(sender.queue.count) waiting to send")
                    .font(.appCaption)
                    .foregroundColor(.secondary)
                Spacer()
                if sender.sending {
                    ProgressView()
                } else if !sender.queue.isEmpty {
                    Button("Send now") { Task { await sender.drain(userInitiated: true) } }
                        .font(.appCaption)
                }
            }
            if ConfigService.shared.config.activeSigningMode() != "local" {
                Text("Your key is in a remote signer, so media only goes when you tap Send now (up to \(HomeVaultLogic.maxPromptsPerTap) at a time).")
                    .font(.appCaption)
                    .foregroundColor(.secondary)
            }
            if let result = sender.lastResult {
                Text(result)
                    .font(.appCaption)
                    .foregroundColor(.secondary)
            }
        } header: {
            Text("Waiting to send")
        } footer: {
            Text("New posts and photos also go to your spare phone, and it sends your notes on to your relays. They stay on this phone too. What can't reach it waits here and goes when Nostr Vault is open and the spare phone is connected. To show it in your photo storage, add it under Media Servers. The spare phone must let your account add to it.")
        }
    }
}
#endif
