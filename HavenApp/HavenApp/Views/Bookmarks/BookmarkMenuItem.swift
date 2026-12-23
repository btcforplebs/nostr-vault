import SwiftUI

/// The bookmark items in a note's or article's ••• menu: add it publicly or
/// privately, move it between the two, or remove it. Each changes this one
/// entry on the account's kind 10003 (BookmarkService).
/// Not shown to a read-only sign-in, which can't sign the list.
struct BookmarkMenuItem: View {
    let note: FeedNote
    @ObservedObject private var bookmarks = BookmarkService.shared
    @ObservedObject private var configService = ConfigService.shared

    var body: some View {
        if configService.activeAccountCanSign {
            Group {
                switch bookmarks.menuState(note) {
                case .add:
                    item("Bookmark", "bookmark", .add)
                    item("Bookmark privately", "lock", .makePrivate)
                case .remove:
                    item("Remove Bookmark", "bookmark.slash", .remove)
                    item("Make bookmark private", "lock", .makePrivate)
                case .privately:
                    item("Remove private bookmark", "bookmark.slash", .removePrivate)
                    item("Make bookmark public", "lock.open", .makePublic)
                }
            }
            .disabled(bookmarks.saving.contains(bookmarks.entry(for: note)))
            .task { await bookmarks.refresh() }
        }
    }

    private func item(_ title: String, _ icon: String, _ change: BookmarkList.Change) -> some View {
        Button { bookmarks.change(note, change) } label: { Label(title, systemImage: icon) }
    }
}
