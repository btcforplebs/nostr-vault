import SwiftUI

/// A threaded line opened in place (Logen 12-14, one-spring tap engine).
///
/// The open row used to be the full `.wide` post: a new text column, a
/// bigger font and a different header, swapped in for the line in one frame,
/// so the text under the finger jumped sideways and up a size before the
/// list moved. This layout keeps everything the line already showed exactly
/// where the line drew it: the avatar, the name and time, the text column and
/// its font (`CondensedNoteLine`'s own sizes and padding). Opening only adds
/// what the line left out, under the text: the rest of the text, media,
/// quotes and the action bar. The card reveals them with the tap's spring.
extension FeedNoteRow {
    /// The body text's size: the line's own size when opened from a line.
    var bodyTextSize: CGFloat {
        lineDepth.map(CondensedNoteLine.bodySize(forDepth:)) ?? 17
    }

    @ViewBuilder
    func openFromLineLayout(depth: Int) -> some View {
        let pubkey = rowData.displayPubkey
        // Same stack, spacing and padding as `CondensedNoteLine.body`.
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 6) {
                AvatarView(url: rowData.displayProfile?.pictureURL, pubkey: pubkey, size: avatarSize)
                    .contentShape(Circle())
                    .onTapGesture { toggleUserMenu() }
                if showingUserMenu {
                    userMenuToolbar
                }
            }
            // As on the line: the menu is wider than the photo, and pinning
            // the column keeps the text from moving when it opens.
            .frame(width: avatarSize)

            VStack(alignment: .leading, spacing: 2) {
                openFromLineHeader(depth: depth, pubkey: pubkey)
                // The body draws its own 4 pt top gap; the line has none.
                // The line ends its text 16 pt short of the edge (its spacing
                // plus an 8 pt spacer); the same width wraps the same words.
                noteBodyContent
                    .padding(.top, -4)
                    .padding(.trailing, 16)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    /// The line's header row, same fonts and order; the post's menu sits
    /// over its trailing end so it adds no height.
    private func openFromLineHeader(depth: Int, pubkey: String) -> some View {
        HStack(spacing: 4) {
            Text(rowData.displayProfile?.shownName ?? shortKey(pubkey))
                .font(.appSystem(size: CondensedNoteLine.nameSize(forDepth: depth), weight: .semibold))
                .foregroundColor(Color.ink)
                .lineLimit(1)
                .onTapGesture { onProfile?(pubkey) }

            if let nip05 = rowData.displayProfile?.nip05, !nip05.isEmpty {
                Image(systemName: "checkmark.seal.fill")
                    .font(.appSystem(size: 9))
                    .foregroundColor(Color(red: 0.2, green: 0.8, blue: 0.6))
            }
            if bodySource.isFromNostrVault {
                NostrVaultBadge(size: 9)
            }

            Text("· \(CondensedNoteLine.relativeTime(postedAt))")
                .font(.appSystem(size: 11))
                .foregroundColor(.secondary)

            Spacer(minLength: 4)
        }
        // Room for the menu, so a long name truncates before it.
        .padding(.trailing, 32)
        .overlay(alignment: .trailing) {
            moreMenu
        }
    }
}
