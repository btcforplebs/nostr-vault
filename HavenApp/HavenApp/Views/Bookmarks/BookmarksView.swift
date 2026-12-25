import SwiftUI

/// Vault > Bookmarks: the active account's kind 10003, newest first. Notes
/// and articles bookmarked in any app, the private ones (encrypted in the
/// list) in their own section. Bookmark sets (30003) are not in v1.
/// Twin of Android `BookmarksScreen.kt`.
struct BookmarksView: View {
    @ObservedObject private var bookmarks = BookmarkService.shared
    @ObservedObject private var configService = ConfigService.shared
    @EnvironmentObject var nostrService: NostrService

    @State private var events: [BookmarkList.Entry: NostrEvent] = [:]
    @State private var loading = true
    @State private var reading: ArticleRoute?

    var body: some View {
        // A Vault mode (VaultMode.bookmarks): it sits in the Vault's own
        // scroll view, so a stack rather than a List.
        LazyVStack(alignment: .leading, spacing: 12) {
            if loading && events.isEmpty {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading your bookmarks…").foregroundColor(.secondary) }
                    .padding(.horizontal, 16)
            } else if bookmarks.loadFailed {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Couldn't read your bookmarks: none of your relays answered.")
                        .foregroundColor(.secondary)
                    Button("Try Again") { Task { await load(force: true) } }
                }
                .padding(.horizontal, 16)
            } else if bookmarks.publicEntries.isEmpty && bookmarks.privateList.isEmpty && !bookmarks.privateUnreadable {
                Text("No bookmarks yet. Use Bookmark in a note's ••• menu to keep it here.")
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 16)
            }
            ForEach(bookmarks.publicEntries, id: \.self) { entry in
                row(entry)
            }
            if bookmarks.privateUnreadable && !loading {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your private bookmarks couldn't be opened. Your signer may be away.")
                        .foregroundColor(.secondary)
                    Button("Try Again") { Task { await load(force: true) } }
                }
                .padding(.horizontal, 16)
            }
            if !bookmarks.privateList.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Private bookmarks").font(.appSystem(size: 13, weight: .semibold)).foregroundColor(.secondary)
                    Text("Only you can see these. They are encrypted in your bookmarks list.")
                        .font(.appCaption).foregroundColor(.secondary)
                }
                .padding(.top, 8)
                .padding(.horizontal, 16)
                ForEach(bookmarks.privateList, id: \.self) { entry in
                    row(entry)
                }
            }
        }
        .task(id: configService.config.activeAccountNpub) { await load(force: true) }
        .onChange(of: bookmarks.list?.id) { _, _ in Task { await loadEvents() } }
        .onChange(of: bookmarks.privateList) { _, _ in Task { await loadEvents() } }
        .sheet(item: $reading) { route in
            NavigationStack { ArticleReaderView(note: route.note) }
                .environmentObject(nostrService)
                .environmentObject(configService)
        }
    }

    @ViewBuilder
    private func row(_ entry: BookmarkList.Entry) -> some View {
        Group {
            if let event = events[entry] {
                let note = event.asFeedNote
                if entry.coordinate != nil {
                    ArticleCardView(note: note, profile: nostrService.profiles[note.pubkey])
                        .contentShape(Rectangle())
                        .onTapGesture { reading = ArticleRoute(note: note) }
                } else {
                    QuotedNoteView(note: note, isListItem: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(loading ? "Loading…" : "Not found on your relays")
                        .foregroundColor(.secondary)
                    Text(label(entry)).font(.appCaption).foregroundColor(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .postListRow(inset: 16, gap: 12)
        .contextMenu {
            if let event = events[entry] { BookmarkMenuItem(note: event.asFeedNote) }
        }
    }

    private func label(_ entry: BookmarkList.Entry) -> String {
        switch entry {
        case .event(let id): return id
        case .address(let coordinate): return coordinate
        }
    }

    private func load(force: Bool) async {
        loading = true
        await bookmarks.refresh(force: force)
        await loadEvents()
    }

    private func loadEvents() async {
        loading = true
        let hidden = bookmarks.privateList
        let wanted = bookmarks.publicEntries + hidden
        let found = await bookmarks.events(for: wanted.filter { events[$0] == nil }, privately: Set(hidden))
        events.merge(found) { held, new in held.created_at >= new.created_at ? held : new }
        nostrService.fetchMissingProfiles(for: Array(Set(found.values.map(\.pubkey))))
        loading = false
    }
}
