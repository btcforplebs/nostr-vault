import SwiftUI

/// The note a reply or a quote answers, shown with the composer. It is folded
/// to two lines so the editor keeps its room; a tap opens the whole note, and
/// the arrow at the top right folds it again. The arrow shows only when there
/// is more to see (longer text, or photos and videos).
struct ComposerAnsweredNote: View {
    enum Role { case reply, quote }

    let note: FeedNote
    let role: Role
    @Binding var isOpen: Bool

    @EnvironmentObject var nostrService: NostrService
    /// Height of the text as shown, and as it would be with no line limit:
    /// when they differ the fold is hiding something.
    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    static let foldedLines = 2

    private var name: String {
        nostrService.profiles[note.pubkey]?.bestName ?? String(note.pubkey.prefix(8))
    }

    // Same treatment the note gets everywhere else it is shown (FeedView,
    // QuotedNoteView): raw content printed `nostr:nevent1…`, media URLs and
    // npubs. Blank lines squeezed out, or they use up the folded lines.
    private var text: AttributedString {
        NostrContentFormatter.format(CondensedText.squeezeBlankLines(note.content), mediaURLs: note.mediaURLs)
    }

    /// Open, the note keeps its blank lines between paragraphs.
    private var fullText: AttributedString {
        NostrContentFormatter.format(note.content, mediaURLs: note.mediaURLs)
    }

    private var hasMedia: Bool { !note.mediaURLs.isEmpty }
    private var isClipped: Bool { fullHeight > shownHeight + 1 }
    private var canOpen: Bool { isOpen || isClipped || hasMedia }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                AvatarView(url: nostrService.profiles[note.pubkey]?.pictureURL, pubkey: note.pubkey, size: 32)
                Rectangle()
                    .fill(Color.havenPurple.opacity(0.3))
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(role == .reply ? "Replying to \(name)..." : "Quoting \(name)")
                    .font(.appSystem(size: 13, weight: .bold))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    // Room for the arrow at the top right.
                    .padding(.trailing, canOpen ? 30 : 0)

                // A note that is nothing but a quote strips to empty; the line
                // above already carries the context, so no empty row.
                if !text.characters.isEmpty {
                    Text(isOpen ? fullText : text)
                        .font(.appSystem(size: 13, weight: .regular))
                        .foregroundColor(.secondary.opacity(isOpen ? 0.9 : 0.7))
                        .lineLimit(isOpen ? nil : Self.foldedLines)
                        .fixedSize(horizontal: false, vertical: isOpen)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                        .background(alignment: .topLeading) {
                            Text(text)
                                .font(.appSystem(size: 13, weight: .regular))
                                .fixedSize(horizontal: false, vertical: true)
                                .hidden()
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                        }
                        .padding(.bottom, 4)
                }

                if isOpen && hasMedia { mediaRow }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.havenPurple.opacity(0.05))
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.havenPurple.opacity(0.15), lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            if canOpen { foldButton.padding(8) }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        // A tap anywhere opens it; folding is the arrow's job, so a tap to
        // select text in the open note does not snap it shut.
        // VoiceOver uses the arrow, which says what it does.
        .onTapGesture { if canOpen && !isOpen { toggle() } }
    }

    private var foldButton: some View {
        Button(action: toggle) {
            Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                .font(.appSystem(size: 12, weight: .bold))
                .foregroundColor(.accentText)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.havenPurple.opacity(0.12)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(isOpen ? "Fold the post" : "Show the whole post")
        .accessibilityLabel(isOpen ? "Fold the post" : "Show the whole post")
    }

    /// The note's photos and videos, small, once it is open.
    private var mediaRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(note.mediaURLs, id: \.self) { url in
                    CardThumbnailImage(url: url, maxSide: 96) {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.platformTertiaryGroupedBackground)
                            .overlay(Image(systemName: "photo").foregroundColor(.secondary))
                    }
                    .frame(width: 96, height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .padding(.bottom, 4)
    }

    /// A plain note folds; a quoted stream, song, listing, article or 3D
    /// object keeps its own card (QuotedNoteView), which is what it is.
    static func folds(_ note: FeedNote) -> Bool {
        note.kind == 1 && LiveStream(note: note) == nil
            && NostrSongQuoteCard.track(of: note) == nil && MarketListing(note: note) == nil
    }

    private func toggle() {
        withAnimation(.easeInOut(duration: 0.2)) { isOpen.toggle() }
    }
}
