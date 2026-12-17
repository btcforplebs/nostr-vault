import SwiftUI

/// The signer pill for a FIPS signer (Meshign through FIPS Node): the §1.5
/// state in a few words, and the one step that fixes it. Signing never falls
/// back to a relay, so the pill is the only thing that changes.
struct FipsSignerPill: View {
    @ObservedObject var pairing = FipsNodePairing.shared
    /// Retry the sign-in (`.retry`, and after pairing).
    var onRetry: () -> Void = {}

    static let fipsNodePage = URL(string: "https://btcforplebs.com/fips/")!

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                icon
                Text(pairing.state.text())
                    .font(.appCaption)
                    .foregroundColor(pairing.state == .wrongNode ? .red : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let title = pairing.state.actionTitle {
                    Button(title) { act() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color.secondary.opacity(0.12)))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("fipsSignerPill")
            if let message = pairing.pairMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.appCaption)
                    .foregroundColor(.red)
            }
        }
    }

    @ViewBuilder private var icon: some View {
        switch pairing.state.signing {
        case .on: Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        case .pending, .queued: ProgressView().controlSize(.small)
        case .off: Image(systemName: pairing.state == .wrongNode ? "xmark.octagon.fill" : "exclamationmark.circle")
            .foregroundColor(pairing.state == .wrongNode ? .red : .orange)
        }
    }

    private func act() {
        pairing.pairMessage = nil
        switch pairing.state.action {
        case .none: break
        case .installFipsNode: PlatformURL.open(Self.fipsNodePage)
        case .openFipsNode: if let u = URL(string: "fipsnode://") { PlatformURL.open(u) }
        case .pair: pairing.startPairing()
        case .openMeshign: if let u = URL(string: "meshign://") { PlatformURL.open(u) }
        case .retry: onRetry()
        }
    }
}
