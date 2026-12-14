import SwiftUI

/// A threaded line opened in place (Logen 12-14, one-spring tap engine).
///
/// The open row used to be the full `.wide` post: a new text column, a
/// bigger font and a different header, swapped in for the line in one frame,
/// so the text under the finger jumped sideways and up a size before the
/// list moved. This layout keeps everything the line already showed exactly
/// where the line drew it: the avatar, the name and time (`CondensedNoteLine`'s
/// own sizes and padding). The body (back at the open post's 17 pt, Logen
/// 12-14), media, quotes and action bar run the card's full width under that
/// header row (Logen 12-14, build 122); the card reveals them with the tap's
/// spring.
extension FeedNoteRow {
    @ViewBuilder
    func openFromLineLayout(depth: Int) -> some View {
        let pubkey = rowData.displayPubkey
        // The header row is the line's own (same stack, spacing and padding
        // as `CondensedNoteLine.body`), so the avatar, name and time stay
        // where the line drew them. The body, media and actions sit under it
        // at the card's full width, as the open post did before the tap
        // engine (Logen 12-14, build 122): the line fades over it on the
        // tap's one spring while the clipped height grows.
        VStack(alignment: .leading, spacing: 6) {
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
                // the column keeps the header from moving when it opens.
                .frame(width: avatarSize)

                openFromLineHeader(depth: depth, pubkey: pubkey)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)

            // "X reposted" under the header row, not over it, so the avatar,
            // name and time stay under the finger where the line drew them
            // (Logen 12-14). Lined up with the name. Above the body: its
            // -4 pt top pulls it over this line, and it took the line's taps
            // (they opened the thread instead of the reposter).
            if let reposter = note.repostedBy {
                RepostedByLine(name: rowData.reposterName ?? shortKey(reposter)) { onProfile?(reposter) }
                    .padding(.leading, 8 + avatarSize + 8)
                    .padding(.trailing, 8)
                    .zIndex(1)
            }

            // The body draws its own 4 pt top gap. It starts under the avatar
            // and runs to the card's padding, as before: a deep reply's six
            // action buttons (252 pt) still fit at the deepest indent on a
            // 375 pt phone, where the indented column pushed the card wider
            // than the screen (Logen 12-14, build 122).
            noteBodyContent
                .padding(.top, -4)
                .padding(.leading, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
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
