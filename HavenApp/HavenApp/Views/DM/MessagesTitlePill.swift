import SwiftUI

#if os(iOS)
/// The top left of Messages: where you are. A relay's chats have the picker
/// there (`RelayChatsPicker`).
struct MessagesTitlePill: View {
    var body: some View {
        ChromeMorphCapsule(alignment: .leading, isEnabled: false) {
            HStack(spacing: 8) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.appSystem(size: 15, weight: .semibold))
                    .frame(width: 30, height: 30)
                Text("Messages")
                    .font(.appSystem(size: 17, weight: .bold))
            }
            .foregroundColor(.ink)
            .padding(.leading, 7)
            .padding(.trailing, 18)
            .padding(.vertical, 7)
            // The toolbar proposes a narrow width; keep the name from truncating.
            .fixedSize()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// The pill names the screen, so the bar shows no centred title next to
    /// it (it stays set for Back and VoiceOver).
    @ViewBuilder
    func hidingMessagesBarTitle() -> some View {
        if #available(iOS 18.0, *) {
            self.toolbar(removing: .title)
        } else {
            self
        }
    }
}
#endif
