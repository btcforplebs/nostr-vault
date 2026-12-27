import SwiftUI

/// A strip over the inbox: something keeps messages from showing, and the
/// one button that helps.
struct DMInboxBanner: View {
    let text: String
    let button: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "key.horizontal")
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.orange)
                .accessibilityHidden(true)
            Text(text)
                .font(.appSystem(size: 13))
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: action) {
                Text(button)
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.accentText)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(Color.orange.opacity(0.12))
    }
}

/// Messages the signer has not opened yet (without this they were simply
/// missing: the notification arrived, the inbox showed nothing), and relays
/// that want a sign-in before they hand out messages.
struct DMInboxBanners: View {
    @ObservedObject var dmService: DMService

    var body: some View {
        let waiting = dmService.waitingForSignerCount
        if waiting > 0 {
            DMInboxBanner(text: waiting == 1
                            ? "1 message is waiting for your signer to open it."
                            : "\(waiting) messages are waiting for your signer to open them.",
                          button: "Retry") { dmService.retryWaitingForSigner() }
        }
        let relays = dmService.relaysAskingSignIn
        if !relays.isEmpty {
            DMInboxBanner(text: Self.signInText(relays), button: "Sign in") { dmService.signInToAskingRelays() }
        }
    }

    static func signInText(_ relays: [String]) -> String {
        if relays.count == 1, let host = URL(string: relays[0])?.host {
            return "\(host) asks you to sign in before it shows your messages."
        }
        return "\(relays.count) relays ask you to sign in before they show your messages."
    }
}
