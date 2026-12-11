import SwiftUI

/// Settings › Relays › Recommended (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md
/// §1.1): a section on the page, not a tab. The starter relays you don't use
/// in all three lists (Add = all three), up to 3 relays people you follow post
/// to (Add = Where you read), up to 2 fast ones (Add = posts and read). Hidden
/// when there's nothing to add. Add edits the draft; Save publishes it.
/// Picks: `RelaysPageLogic.picks`. Twin of web `RelaysRecommended.jsx`.
struct RelaysRecommendedSection: View {
    let picks: [RelaysPageLogic.Pick]
    let result: (String) -> RelayProbe.Result?
    let add: (RelaysPageLogic.Pick) -> Void
    var locked = false

    var body: some View {
        if !picks.isEmpty {
            Section {
                // Ids apart from the list rows above, which can hold the same relay.
                ForEach(picks.map { ("pick|\($0.id)", $0) }, id: \.0) { _, pick in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(RelayMatrix.label(pick.url)).font(.appBody).lineLimit(1).truncationMode(.middle)
                                if pick.starter { RelayTag(text: RelaysPageLogic.Words.recommended, tint: .havenPurple) }
                            }
                            Text(pick.sub).font(.appCaption).foregroundColor(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button(RelaysPageLogic.Words.addButton) { add(pick) }
                            .buttonStyle(.borderedProminent)
                            .tint(.havenPurple)
                            .controlSize(.small)
                            .disabled(locked)
                            .accessibilityLabel("Add \(RelayMatrix.label(pick.url))")
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text(RelaysPageLogic.Words.recommended)
            } footer: {
                Text(RelaysPageLogic.Words.recommendedFooter)
            }
        }
    }
}
