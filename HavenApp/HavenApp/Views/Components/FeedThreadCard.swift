import SwiftUI

/// One conversation in the feed: a root note plus its replies, drawn as a
/// single card of condensed lines rather than one card per note.
///
/// A tap means exactly what it means in the feed's other condensed layout:
/// the first tap opens that line in place into the full note with its action
/// bar, a second tap on the open note goes to the thread. Replying is one tap
/// from the timeline, and the gesture is the same one whichever condensed
/// layout you are in.
///
/// Replies past `collapsedReplyLimit` stay folded so a long argument can't take
/// over the timeline; the fold opens in place instead of pushing a new screen.
/// The fold keeps the newest replies showing — a new reply is what brought the
/// thread back to the top — and hides the earlier ones above them.
struct FeedThreadCard: View {
    let thread: FeedThread<FeedNote>
    /// Which note is open in place. Feed-wide, and owned by the feed, for two
    /// reasons: opening a note has to close whatever the condensed layout
    /// opened — it is one gesture, so it is one selection — and a card
    /// scrolled out of a LazyVStack loses its own `@State`, which would
    /// silently collapse an open note while you were away.
    ///
    /// Plain values and setters, not Bindings: the fold's Binding was built
    /// from closures on every feed pass, so SwiftUI saw it as changed and
    /// re-ran every card, past `EquatableFeedThreadCard`, which already
    /// compares both values (78-104 hidden cards redrawn while a thread page
    /// was open).
    let openNoteId: String?
    var setOpenNoteId: (String?) -> Void = { _ in }
    /// Whether this thread's fold is open. Held by the feed for the same
    /// recycling reason.
    let isExpanded: Bool
    /// Folds or unfolds, on the feed's spring. `closesOpen`: the open note is
    /// among the lines that go.
    var setExpanded: (_ isOpen: Bool, _ closesOpen: Bool) -> Void = { _, _ in }
    let profileFor: (String) -> FeedProfile?
    /// Resolves the row data a full note needs. Required for the expanded row;
    /// without it a line has nothing to expand into and stays condensed.
    var rowDataFor: ((FeedNote) -> FeedNoteRowData)? = nil
    var focusedNoteId: String? = nil
    /// Opens the thread at a given note — the second tap, on an already-open
    /// note. nil makes the lines non-interactive, which the enclosing
    /// navigation link relies on.
    var onOpen: ((FeedNote) -> Void)? = nil
    var onReply: ((FeedNote) -> Void)? = nil
    var onQuote: ((FeedNote) -> Void)? = nil
    var onProfile: ((String) -> Void)? = nil
    var onMedia: ((URL, [URL]) -> Void)? = nil
    /// No relay returned the root after every fetch pass; say so instead of
    /// loading forever.
    var rootUnavailable: Bool = false
    /// Where each line's top sits in the feed's scroll view, read when a line
    /// is tapped. nil outside the feed.
    var lineTops: ThreadLineTops? = nil
    /// Opens a line in place and brings it to the landing line, as one
    /// motion (`FeedTapOpen`). nil outside the feed: the line just opens, on
    /// the same spring.
    var onOpenInPlace: ((_ noteId: String) -> Void)? = nil

    /// The OLED rail colour, passed in rather than read from `ConfigService`:
    /// observing the config redrew every card on screen at each config save
    /// (a toolbar tap, a language pick), past `EquatableFeedThreadCard`.
    var isOLED: Bool = false

    /// The first reply a muted word hides: the "Thread contains muted words"
    /// row takes its place (`MutedThreadFold`), and nothing of it is drawn.
    var mutedRowId: String? = nil

    @Environment(\.feedActions) private var actions

    /// Three replies is enough to show a conversation is happening without
    /// letting one thread own the screen.
    private static let collapsedReplyLimit = 3

    private var replies: [FeedThreadEntry<FeedNote>] { thread.replies }

    private var visibleReplies: [FeedThreadEntry<FeedNote>] {
        guard !isExpanded, replies.count > Self.collapsedReplyLimit else { return replies }
        // A reply or a new root can fold the open post away under its reader.
        // It stays, and once closed its line does: dropped at the tap that
        // closes it, the posts under it jumped.
        if let openNoteId, !foldedLineIds.contains(openNoteId) { kept.ids.insert(openNoteId) }
        return thread.latestReplies(limit: Self.collapsedReplyLimit, keeping: kept.ids)
    }

    /// Lines the fold leaves out that were open in it. Kept until the reader
    /// folds the card or it is built anew. Noted while the card is drawn, so a
    /// plain object: writing it redraws nothing.
    private final class KeptLines { var ids: Set<String> = [] }
    @State private var kept = KeptLines()

    private var hiddenReplyCount: Int { replies.count - visibleReplies.count }

    /// A line can only open in place if the caller can supply row data and the
    /// card is interactive at all.
    private var canOpenInPlace: Bool { rowDataFor != nil && onOpen != nil }

    var body: some View {
        FoldingHeight(isExpanded: isExpanded) { card }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let root = thread.root {
                line(for: FeedThreadEntry(note: root, depth: 0), replyCount: directReplyCount(of: root.id))
            } else if !rootUnavailable {
                // A root no relay has, after every pass, gets no line at all:
                // the replies read as posts, rather than every such card
                // announcing what it can't show.
                missingRootHeader
            }

            if hiddenReplyCount > 0 {
                expandButton
            }

            ForEach(visibleReplies) { entry in
                if entry.id == mutedRowId {
                    MutedThreadRow { MutedWordReveal.shared.revealThread(thread.rootId) }
                        .padding(.leading, CondensedNoteLine.indentWidth(forDepth: entry.depth) + 8)
                        .padding(.trailing, 8)
                } else {
                    line(for: entry, replyCount: directReplyCount(of: entry.note.id))
                }
            }

            if isExpanded && replies.count > Self.collapsedReplyLimit {
                collapseButton
            }

            // Present whatever the fold is doing: the fold only ever grows
            // this card to the whole conversation, it never leaves the
            // timeline. This is the labelled way to do that — the second tap
            // on an open note reaches the same place but has no label.
            //
            // Only when there is a conversation to open. A reply-less note is
            // its own one-line thread, and most of a Global feed is exactly
            // that — a row reading "Open thread" under every one of them is
            // noise, and it is not even true.
            if !replies.isEmpty, let anchor = threadAnchorNote {
                openThreadRow(for: anchor)
            }
        }
        .threadCard()
        .background {
            if replies.count > Self.collapsedReplyLimit, let hold = lineTops?.foldHold {
                Color.clear.onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    hold.laidOut(thread.rootId, height: $0)
                }
            }
        }
        // No `.animation` on `isExpanded` or `openNoteId`: the tap's own
        // transaction carries the one spring (`MotionStage`), and an
        // animation here would give the card a second curve.
        .onAppear {
            // The feed can hold replies whose root it never loaded. Fetch it so
            // the conversation gets its opening line.
            if thread.root == nil {
                actions.fetchMissingNote(thread.rootId)
            }
            // A reply whose parent never loaded is drawn under the root; fetch
            // the parent so the next grouping puts the reply back under it.
            for id in thread.missingParentIds {
                actions.fetchMissingNote(id)
            }
        }
    }

    // MARK: - Rows

    private func line(for entry: FeedThreadEntry<FeedNote>, replyCount: Int) -> some View {
        let id = entry.note.id
        return VStack(alignment: .leading, spacing: 0) {
            // A zero-height marker at the line's top, the target the feed
            // scrolls to. Zero height makes `scrollTo`'s anchor a plain
            // fraction of the viewport, whatever height the line opens to.
            Color.clear
                .frame(height: 0)
                .id(ThreadLineTops.anchorId(for: id))
            // The line and its open post share one top-aligned, clipped stack
            // (`OpenSwap`): opening reveals the post through the growing
            // height instead of swapping one layout for another.
            FoldingHeight(isExpanded: openNoteId == id) { ZStack(alignment: .topLeading) {
                if openNoteId == id, let rowDataFor {
                    // In a stack of its own: a modifier in the transition's
                    // own chain is never told that the post leaves.
                    ZStack {
                        HoldsMediaShapes(kept: lineTops?.openShapes.shapes(for: id)) {
                            openRow(for: entry, rowData: rowDataFor(entry.note))
                        }
                        .leavesUnderLine(lineTops?.lineHeights[id] ?? 0)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lineTops?.openHeight = $0 }
                    }
                    .transition(.openPost)
                } else {
                    condensedLine(for: entry, replyCount: replyCount)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lineTops?.lineHeights[id] = $0 }
                        .transition(.openLine)
                        .zIndex(1)
                }
            }
            // One unit for the spring: SwiftUI animates each leaf's own
            // position, so without the group the just-inserted post had no
            // "from" and sat at its end point while the line it replaces
            // slid there (a ghost).
            .geometryGroup() }
            .modifier(OpenLineSwap.HeightClip())
        }
        // The line's top in the list's own space, which scrolling leaves
        // alone: how much of the list sits under an open line.
        .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .named(ThreadLineTops.contentSpace)).minY
        } action: { y in
            lineTops?.contentTops[id] = y
            lineTops?.foldHold.lineMoved(id, top: y)
        }
        .onAppear { lineTops?.foldHold.lineBack(id) }
        .onDisappear { lineTops?.foldHold.lineGone(id) }
    }

    private func condensedLine(for entry: FeedThreadEntry<FeedNote>, replyCount: Int) -> some View {
        let note = entry.note
        // A bare kind-6 repost carries no text: show the note it reposted,
        // credited to its author, as the condensed feed row does.
        let isBareRepost = note.kind == 6 && note.content.isEmpty && note.repostedEventId != nil
        let original = isBareRepost ? rowDataFor?(note).resolvedOriginal : nil
        let shown = original ?? note
        let override = contentOverride(for: note, original: original)
        let live = LiveNoteCleanup.cleaned(content: override ?? shown.content,
                                           mediaURLs: shown.mediaURLs, find: actions.findNote)
        return CondensedNoteLine(
            note: note,
            profile: profileFor(shown.pubkey),
            displayPubkey: original?.pubkey,
            original: original,
            reposterName: note.repostedBy.map { profileFor($0)?.bestName ?? CondensedNoteLine.shortKey($0) },
            depth: entry.depth,
            isFocused: note.id == focusedNoteId,
            replyCount: replyCount,
            contentOverride: live?.content ?? override,
            postedAt: original.map { $0.originalCreatedAt ?? $0.createdAt },
            mediaURLs: live?.mediaURLs ?? shown.mediaURLs,
            quotes: CondensedQuote.resolve(
                for: shown,
                find: actions.findNote,
                unavailable: FeedService.shared.unavailableNoteIds
            ),
            onMissingQuote: actions.fetchMissingNote,
            onProfile: onProfile,
            // No zap bolt in feed cards (Logen 11-16): it sat under every
            // line. It stays inside an opened note's thread.
            onTap: tapAction(for: note)
        )
        // Skipped when only the feed around it redrew; see `CondensedNoteLine`.
        .equatable()
    }

    private func contentOverride(for note: FeedNote, original: FeedNote?) -> String? {
        if let original { return original.condensedTitle ?? original.content }
        if note.kind == 6 && note.content.isEmpty, let refId = note.repostedEventId {
            return FeedService.shared.unavailableNoteIds.contains(refId)
                ? String(localized: "feed.note.repostUnavailable", defaultValue: "The reposted note is unavailable")
                : String(localized: "feed.note.loadingRepost")
        }
        return note.condensedTitle
    }

    /// The first tap opens a line in place; with no row data to expand into,
    /// it falls back to opening the thread so the line is never a dead target.
    private func tapAction(for note: FeedNote) -> (() -> Void)? {
        guard let onOpen else { return nil }
        guard canOpenInPlace else { return { onOpen(note) } }
        return {
            if let onOpenInPlace {
                onOpenInPlace(note.id)
            } else {
                MotionStage.feed.tap { setOpenNoteId(note.id) }
            }
        }
    }

    /// A line opened in place: the full note in the line's own layout
    /// (`lineDepth`), with its action bar, and the same rail and indent the
    /// condensed line had, so nothing shifts under the tap. Tapping it again
    /// goes to the thread.
    private func openRow(for entry: FeedThreadEntry<FeedNote>, rowData: FeedNoteRowData) -> some View {
        let note = entry.note
        return HStack(alignment: .top, spacing: 0) {
            if entry.depth > 0 {
                CondensedNoteLine.rail(isOLED: isOLED)
            }

            FeedNoteRow(
                note: note,
                profile: profileFor(note.pubkey),
                rowData: rowData,
                onReply: { onReply?(note) },
                onQuote: { onQuote?(note) },
                onProfile: onProfile,
                onMedia: onMedia,
                // The rail already says what this answers, and the card owns
                // the chrome — a second card inside it reads as a mistake.
                showParent: false,
                layoutMode: .wide,
                isFocused: note.id == focusedNoteId,
                suppressCardStyling: true,
                // Match the condensed line's own avatar size at this depth so
                // opening a line adds its action bar without the avatar
                // jumping in size — the rail and indent already leave this
                // row less width than a flat feed row gets.
                avatarSize: CondensedNoteLine.avatarSize(forDepth: entry.depth),
                lineDepth: entry.depth
            )
            .contentShape(Rectangle())
            // The second tap: the thread page. Also while the first one's
            // spring still runs; it used to be lost for that half second.
            .cleanTap(whileScripted: true) { onOpen?(note) }
        }
        .padding(.leading, CondensedNoteLine.indentWidth(forDepth: entry.depth))
    }

    /// Stands in for a root the relay hasn't returned yet, so replies aren't
    /// left dangling with no opening line.
    private var missingRootHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.appSystem(size: 12, weight: .semibold))
                .foregroundColor(Color.accentText.opacity(0.7))
            Text("Loading the start of this thread…")
                .font(.appSystem(size: 12, weight: .medium, design: .monospaced))
                .foregroundColor(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var expandButton: some View {
        threadButton(
            icon: "arrow.turn.down.right",
            title: "Show \(hiddenReplyCount) earlier \(hiddenReplyCount == 1 ? "reply" : "replies")"
        ) {
            setExpanded(true, false)
        }
    }

    private var collapseButton: some View {
        threadButton(icon: "chevron.up", title: "Show fewer replies") {
            // A note opened in place that the fold hides closes with it:
            // left open it stayed the feed's open note while hidden, holding
            // back auto-load and the room under the last posts, and came back
            // open on the next Show (Tom 12-16 expand hunt).
            let hidesOpen = openNoteId.map { !foldedLineIds.contains($0) } ?? false
            kept.ids = []
            setExpanded(false, hidesOpen)
        }
    }

    /// The lines a folded card shows: the root and the latest replies with
    /// their parents (`visibleReplies` when not expanded).
    private var foldedLineIds: Set<String> {
        var ids = Set(thread.latestReplies(limit: Self.collapsedReplyLimit).map(\.note.id))
        if let root = thread.root { ids.insert(root.id) }
        return ids
    }

    private func threadButton(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.appSystem(size: 11, weight: .bold))
                Text(title)
                    .font(.appSystem(size: 12, weight: .bold, design: .rounded))
            }
            .foregroundColor(Color.accentText)
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .background(Color.havenPurple.opacity(0.1))
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
        .padding(.leading, 22)
        .padding(.top, 2)
    }

    /// The note to open the full thread screen on — the root when it has
    /// loaded, otherwise the first reply, so the row still works while the
    /// root is in flight.
    private var threadAnchorNote: FeedNote? {
        thread.root ?? replies.first?.note
    }

    private func openThreadRow(for note: FeedNote) -> some View {
        Button(action: { onOpen?(note) }) {
            HStack(spacing: 6) {
                Text("Open thread")
                    .font(.appSystem(size: 12, weight: .bold, design: .rounded))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.appSystem(size: 11, weight: .bold))
            }
            .foregroundColor(.secondary)
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            // The gap between "Open thread" and the chevron is part of it.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 22)
        .disabled(onOpen == nil)
    }

    /// How many notes in this thread answer `id` directly.
    private func directReplyCount(of id: String) -> Int {
        thread.entries.filter { $0.note.parentEventId == id }.count
    }
}

/// The feed's record of the open line's geometry: where each line's top
/// sits in the list (for the room under the last posts), the viewport's
/// height and what floats over the list's top. A plain class so the
/// per-frame writes while scrolling don't invalidate the feed.
@MainActor
final class ThreadLineTops {
    static let coordinateSpace = "feedThreadScroll"
    static func anchorId(for noteId: String) -> String { "thread-line-\(noteId)" }

    /// Line tops in the list's content space, unmoved by scrolling.
    static let contentSpace = "feedThreadContent"
    var contentTops: [String: CGFloat] = [:]
    /// How tall each line is while it isn't open.
    var lineHeights: [String: CGFloat] = [:]
    /// Moves the list; there from the first tap or fold on.
    var proxy: ScrollViewProxy?
    /// The open post's picture shapes: they outlive its card, which is built
    /// anew when its thread gets another root.
    let openShapes = OpenPostShapes()
    /// How tall the open post is.
    var openHeight: CGFloat = 0
    /// The top of that space, from the list's top edge.
    var contentTop: CGFloat = 0
    /// How far the list is scrolled from its top; nil where nothing reports it.
    var listOffset: CGFloat?
    /// The card "Show fewer" folds, held by its end.
    let foldHold = ThreadFoldHold()
    var viewportHeight: CGFloat = 0
    /// The New Posts pill's bottom edge, from the list's top edge; 0 when
    /// it isn't up. The landing line drops under it.
    var floatBottom: CGFloat = 0
}
