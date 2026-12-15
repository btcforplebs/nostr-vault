import SwiftUI

/// "Live · N" on a group's row while its voice room has people in it
/// (the relay's 39004, `GroupLive`). Hidden when the room is empty.
/// Android twin: ui/screens/groups/GroupLivePill.kt.
struct GroupLivePill: View {
    let participants: [String]?

    var body: some View {
        if let text = GroupLive.pill(participants) {
            HStack(spacing: 3) {
                Image(systemName: "waveform")
                    .font(.appSystem(size: 10, weight: .bold))
                Text(text)
                    .font(.appSystem(size: 11, weight: .semibold))
                    .monospacedDigit()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(Color.liveGreen))
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(GroupLive.spoken(GroupLive.count(participants))))
        }
    }
}
