import SwiftUI

struct QuotedNoteView: View {
    let note: FeedNote
    /// Whether a tap opens the quoted note's thread. Never for a hidden quote,
    /// which would open the blocked note in full, nor for a stream, whose tap
    /// plays it and which has no thread.
    var opensThread = false
    /// On a condensed line (feed and thread replies) the quote's photo is the
    /// same 56 pt square at the right that a plain note gets, not a full-width
    /// picture. The opened note, the expanded card and compose keep it big.
    var condensedMedia = false
    /// A list item rather than a quote inside a post (Vault › Bookmarks): it
    /// follows Carded / Uncarded, so in Uncarded it drops its box.
    var isListItem = false
    @AppStorage(PostStyle.storageKey) private var postStyleSetting = PostStyle.carded.rawValue
    @EnvironmentObject var nostrService: NostrService
    @State private var blocked = ConfigService.shared.activeAccountBlockedHexPubkeys
    /// The quoted post is judged by the mute list too (a muted word, hashtag
    /// or thread): a follow quoting it showed it in full.
    @State private var mutes = MuteListStore.shared.active

    var body: some View {
        content
            .onAppear { reloadHides() }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("BlockedAccountsUpdated"))) { _ in
                reloadHides()
            }
    }

    private func reloadHides() {
        blocked = ConfigService.shared.activeAccountBlockedHexPubkeys
        mutes = MuteListStore.shared.active
    }

    @ViewBuilder
    private var content: some View {
        if !BlockedPeople.showsQuote(author: note.pubkey, kind: note.kind, tags: note.tags, blocked: blocked) {
            placeholder("Quote from someone you blocked")
        } else if mutes.hides(note) {
            placeholder("Quote hidden by your mute list")
        } else if let stream = LiveStream(note: note) {
            // A quoted live stream is something to watch, not text to read.
            LiveStreamEmbedView(stream: stream)
        } else if let song = NostrSongQuoteCard.track(of: note) {
            // A quoted song is something to play, not its lyrics as text.
            NostrSongQuoteCard(track: song)
        } else if opensThread {
            NoteNavigationLink(note: note) { card }
                .buttonStyle(.plain)
        } else {
            card
        }
    }

    @ViewBuilder
    private var card: some View {
        if let listing = MarketListing(note: note) {
            // A shared listing's content is usually NIP-15 JSON, so the
            // plain note card would print the JSON.
            MarketplaceListingEmbedView(listing: listing)
        } else {
            noteCard
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.appSystem(size: 12, weight: .regular))
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.platformTertiaryGroupedBackground)
            .cornerRadius(8)
    }

    private var noteCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                let profile = nostrService.profiles[note.pubkey]
                AvatarView(url: profile?.pictureURL, pubkey: note.pubkey, size: 18)
                
                Text(profile?.shownName ?? "Someone")
                    .font(.appSystem(size: 12, weight: .semibold))
                    .foregroundColor(.primary.opacity(0.9))

                Spacer()

                Text(relativeTime(note.createdAt))
                    .font(.appSystem(size: 10, weight: .regular, design: .monospaced))
                    .foregroundColor(.secondary.opacity(0.7))
            }

            if isLongForm {
                articleBody
            } else if note.kind == SnoObject.kind {
                // A quoted 3D object: drawn, not its geometry JSON as text.
                SnoObjectView(note: note, compact: true)
            } else {
                noteBody
            }
        }
        .if(isListItem && !PostStyle(setting: postStyleSetting).isCarded) { view in
            view.uncardedPostSurface()
        }
        .if(!isListItem || PostStyle(setting: postStyleSetting).isCarded) { view in
            view.modifier(QuoteBox())
        }
    }

    /// A NIP-23 article. Its `content` is a whole markdown document, so showing
    /// the first three lines of it shows `##` markup rather than the article —
    /// the headline, cover and summary live in tags instead.
    private var isLongForm: Bool { note.kind == 30023 }

    @ViewBuilder
    private var articleBody: some View {
        HStack(alignment: .top, spacing: 10) {
            if let imageURL = note.longFormMetadata.imageURL {
                CachedAsyncImage(url: imageURL) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Color.platformTertiaryGroupedBackground
                }
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("Article")
                    .font(.appSystem(size: 10, weight: .semibold))
                    .foregroundColor(.accentText.opacity(0.8))

                Text(note.longFormDisplayTitle)
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.primary.opacity(0.9))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if let summary = articleSummary {
                    Text(summary)
                        .font(.appSystem(size: 12, weight: .regular))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var articleSummary: String? {
        if let summary = note.longFormMetadata.summary { return summary }
        let body = note.gatedArticle == nil ? note.content : GatedArticleTeaser.strip(note.content)
        let plain = MarkdownParser.plainText(body, limit: 200)
        return plain.isEmpty ? nil : plain
    }

    @ViewBuilder
    private var noteBody: some View {
        if condensedMedia, let first = note.mediaURLs.first {
            HStack(alignment: .top, spacing: 8) {
                noteText
                Spacer(minLength: 0)
                CondensedMediaThumbnail(url: first, count: note.mediaURLs.count,
                                        author: note.pubkey, tags: note.tags)
                    .allowsHitTesting(false)
            }
        } else {
            noteText

            if !note.mediaURLs.isEmpty {
                FeedMediaView(
                    url: note.mediaURLs[0],
                    maxHeight: 180,
                    portraitMaxHeight: 220,
                    isThumbnail: false
                )
                .meshMediaNote(author: note.pubkey, tags: note.tags)
                .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var noteText: some View {
        let formattedContent = NostrContentFormatter.format(note.content, mediaURLs: note.mediaURLs)
        if !formattedContent.characters.isEmpty {
            Text(formattedContent)
                .font(.appSystem(size: 13, weight: .regular))
                .tint(Color.accentText)
                .foregroundColor(.secondary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
        }
    }

    private func relativeTime(_ date: Date) -> String {
        let diff = Date().timeIntervalSince(date)
        switch diff {
        case ..<60:         return "now"
        case ..<3600:       return "\(Int(diff / 60))m"
        case ..<86400:      return "\(Int(diff / 3600))h"
        case ..<604800:     return "\(Int(diff / 86400))d"
        default:
            let fmt = DateFormatter()
            fmt.dateFormat = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
                ? "MMM d" : "MMM d, yyyy"
            return fmt.string(from: date)
        }
    }
}

/// A quote's own box inside a post.
private struct QuoteBox: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(10)
            .background(Color.platformTertiaryGroupedBackground)
            .cornerRadius(8)
            .overlay(
                // The fill step alone (tertiary sitting on the note card's secondary)
                // is 1.10-1.22:1 — a seam, not a boundary — and the old purple accent
                // stroke it wore instead only reached 1.17-1.55:1. `borderStrong` is
                // the ramp's token for exactly this: a border that is the only real
                // cue a card is nested inside another. 3.16-3.22:1 here.
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.borderStrong, lineWidth: 1)
            )
    }
}
