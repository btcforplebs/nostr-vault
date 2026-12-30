import SwiftUI

extension MessageLinkPost {
    init(note: FeedNote) {
        self.init(id: note.id, pubkey: note.pubkey, kind: note.kind,
                  createdAt: FeedEventTime.seconds(note.createdAt), tags: note.tags, content: note.content)
    }

    var note: FeedNote {
        FeedNote(id: id, pubkey: pubkey, content: content,
                 createdAt: Date(timeIntervalSince1970: TimeInterval(createdAt)), tags: tags, kind: kind)
    }
}

/// The screen a loaded link card opens: the reader for an article, the player
/// for a stream on air, the listing sheet, else the post. It is handed the
/// post, so the link (and any relay in it) is not read again.
struct MessageLinkScreen: View {
    let post: MessageLinkPost
    /// Closes it where it isn't a SwiftUI sheet (`PostSheet`).
    var onDone: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        screen
            .environmentObject(NostrService.shared)
            .environmentObject(ConfigService.shared)
            .environmentObject(RelayProcessManager.shared)
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 560)
            #endif
    }

    @ViewBuilder
    private var screen: some View {
        let note = FeedService.shared.findNote(id: post.id) ?? post.note
        if let stream = LiveStream(note: note), stream.isPlayableLive(at: Int64(Date().timeIntervalSince1970)) {
            LiveStreamPlayerView(stream: stream)
        } else if let listing = MarketListing(note: note) {
            MarketplaceListingSheet(listing: listing)
        } else {
            NavigationStack {
                Group {
                    if MessageLinks.label(kind: note.kind) == "Article" {
                        ArticleReaderView(note: note)
                    } else {
                        NoteDetailView(note: note)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { if let onDone { onDone() } else { dismiss() } } }
                }
                .navigationDestination(for: FeedNote.self) { NoteDetailView(note: $0) }
                .navigationDestination(for: ArticleRoute.self) { ArticleReaderView(note: $0.note) }
            }
            // A sheet: links and quoted posts open in it, not in the page or
            // window it covers (NoteDetailViewWrapper).
            .environment(\.pushNoteID, nil)
            .environment(\.noteDetailSelection, nil)
        }
    }
}
