import SwiftUI

/// The thread header for a conversation with several people (DMRoom): their
/// pictures and names; a tap lists them, and each opens that profile.
/// Android twin: ui/screens/dm/DMRoomHeader.kt.
struct DMRoomHeader: View {
    let members: [String]
    let profiles: [String: FeedProfile]
    let onOpenProfile: (String) -> Void

    var body: some View {
        Menu {
            ForEach(members, id: \.self) { pubkey in
                Button(profiles[pubkey]?.shownName ?? String(pubkey.prefix(8)) + "…") { onOpenProfile(pubkey) }
            }
        } label: {
            HStack(spacing: 8) {
                DMRoomAvatar(members: members, profiles: profiles, size: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text(DMRoomAvatar.title(members, profiles: profiles))
                        .font(.appSystem(size: 15, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text("\(members.count + 1) people")
                        .font(.appSystem(size: 11))
                        .foregroundColor(.secondary)
                }
            }
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel("Group chat with \(DMRoomAvatar.title(members, profiles: profiles))")
        .accessibilityHint("Lists everyone in it")
    }
}

/// Shown above the message box of a group chat until replies go to everyone
/// in it (groups plan §4, next PR): replying to one person there would drop the rest.
struct DMRoomReplyNotice: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "person.3")
                .font(.appSystem(size: 11, weight: .semibold))
            Text("Replying to a group chat isn't available yet.")
                .font(.appSystem(size: 12, weight: .medium))
            Spacer()
        }
        .foregroundColor(.secondary)
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .accessibilityElement(children: .combine)
    }
}
