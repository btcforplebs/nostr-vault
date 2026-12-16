import SwiftUI

/// Under a signer sign-in that is waiting: says the FIPS signer is waking
/// (a locked phone takes ~40 s to answer) instead of leaving a spinner that
/// looks stuck. Shows only while `NIP46Service.wakingSigner` is set.
struct SignerWakingNote: View {
    @ObservedObject private var nip46 = NIP46Service.shared
    var color: Color = .secondary
    var font: Font = .caption

    var body: some View {
        if nip46.wakingSigner {
            Label {
                Text("Waking your signer… A locked phone can take up to two minutes. Keep this screen open.")
            } icon: {
                Image(systemName: "iphone.radiowaves.left.and.right")
            }
            .font(font)
            .foregroundColor(color)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("signer.waking")
            .transition(.opacity)
        }
    }
}
