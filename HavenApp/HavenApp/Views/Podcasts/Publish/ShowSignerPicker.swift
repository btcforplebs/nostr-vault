import SwiftUI

/// New show: who signs it (Logen 9f8514ac). "Publish as me" is the default
/// and greys out once the account already is a show (10154 is replaceable,
/// one per account) or when no relay answered the check.
struct ShowSignerPicker: View {
    @Binding var signer: ShowPublishFlow.Signer
    /// nil while the relay check runs.
    let slot: ShowPublishFlow.AsMeSlot?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Who publishes it").font(.appSystem(size: 13, weight: .semibold))
            row(.asMe, title: "Publish as me", disabled: slot != .free)
            row(.ownKey, title: "Separate show key", disabled: false)
            if slot == nil {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking your relays…")
                }
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
            } else if let slot, let why = ShowPublishFlow.asMeBlocked(slot) {
                Text(why).font(.appSystem(size: 12)).foregroundColor(.secondary)
            }
            Text(ShowPublishFlow.signerNote(signer))
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
        }
    }

    private func row(_ value: ShowPublishFlow.Signer, title: String, disabled: Bool) -> some View {
        Button { signer = value } label: {
            HStack(spacing: 8) {
                Image(systemName: signer == value ? "largecircle.fill.circle" : "circle")
                    .foregroundColor(signer == value ? .accentText : .secondary)
                Text(title).font(.appSystem(size: 14))
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .accessibilityAddTraits(signer == value ? [.isSelected] : [])
    }
}
