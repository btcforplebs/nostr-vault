import SwiftUI

/// A group named in a post by its `nostr:naddr1…` (kind 39000): a card that
/// opens the group's preview (one Join), in place of the quote card that
/// looked for a note and never found one (Logen 12-16). `groupLinks(in:)`
/// picks the naddrs; the row skips their quote ids (`isGroupQuote`).
struct GroupLinkCard: View {
    let link: GroupLink
    @ObservedObject private var groups = GroupService.shared

    var body: some View {
        Button {
            GroupPreviewInbox.shared.open(link)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "person.3.fill")
                    .font(.appSystem(size: 14, weight: .semibold))
                    .foregroundColor(.havenPurple)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.havenPurple.opacity(0.12)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(groups.displayName(link.ref))
                        .font(.appSystem(size: 14, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text("Group · \(link.ref.host)")
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.appSystem(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.platformSecondaryGroupedBackground))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Group \(groups.displayName(link.ref))")
        .accessibilityHint("Opens the group, where you can join.")
    }

    /// The groups a post names by naddr, in order, repeats dropped.
    static func groupLinks(in content: String) -> [GroupLink] {
        var seen = Set<GroupRef>()
        return QuoteReference.identifiers(in: content).compactMap { id -> GroupLink? in
            guard id.lowercased().hasPrefix("naddr1"),
                  let link = GroupLink.parse(urlString: "nostr:" + id, allowLoopbackWS: GroupService.allowLoopback),
                  seen.insert(link.ref).inserted else { return nil }
            return link
        }
    }

    /// A quote id (`naddr:kind:pubkey:d` for an naddr) that is a group's 39000.
    static func isGroupQuote(_ quoteId: String) -> Bool {
        QuoteReference.parseCoordinate(quoteId)?.kind == GroupKinds.metadata
    }
}
