import SwiftUI

/// "+ Follow Name" pills under a topic-feed row or thread card while the
/// Fill your feed meter is up (GuideFollowPills). The whole 44 pt box takes
/// the tap, not just the drawn pill. Android: GuideFollowPillRow.
struct GuideFollowPillRow: View {
    let authors: [String]

    @ObservedObject private var nostr = NostrService.shared
    @ObservedObject private var feed = FeedService.shared

    var body: some View {
        if !authors.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(authors, id: \.self) { pk in
                        pill(pk)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func pill(_ pubkey: String) -> some View {
        let name = nostr.profiles[pubkey]?.bestName ?? (String(pubkey.prefix(8)) + "…")
        let following = feed.followedPubkeys.contains(pubkey)
        return Button {
            guard !following else { return }
            FollowActions.toggle(pubkey, name: name, isFollowing: false)
        } label: {
            Text(GuideFollowPills.label(name, following: following))
                .font(.appSubheadline.weight(.semibold))
                .foregroundColor(following ? .secondary : .white)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 220)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(following ? Color.havenPurple.opacity(0.12) : Color.havenPurple))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(following)
        .accessibilityLabel(GuideFollowPills.accessibilityLabel(name, following: following))
    }
}
