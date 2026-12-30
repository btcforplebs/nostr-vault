import SwiftUI

/// Stands in for a feed row hidden only by a muted word (`MutedWordRows`):
/// one slim line, "Hidden: muted word", and a Show button that reveals this
/// one note until the app restarts (`MutedWordReveal`). When `hidden` is
/// false, or the note has been revealed, the row itself is drawn.
///
/// `threadId`: the note is folded with its thread, and the row is the
/// thread's (`MutedThreadRow`).
struct MutedWordRow<Content: View>: View {
    let noteId: String
    let hidden: Bool
    var threadId: String? = nil
    @ViewBuilder let content: () -> Content
    @ObservedObject private var reveal = MutedWordReveal.shared

    var body: some View {
        if let threadId {
            if reveal.isThreadRevealed(threadId) {
                content()
            } else {
                MutedThreadRow { reveal.revealThread(threadId) }
            }
        } else if hidden && !reveal.isRevealed(noteId) {
            MutedLine(text: "Hidden: muted word", hint: "Shows this post", id: "mutedWord") { reveal.reveal(noteId) }
        } else {
            content()
        }
    }
}

/// The one row for everything a muted word hides in a thread
/// (`MutedThreadFold`). Show opens all of it.
struct MutedThreadRow: View {
    let onShow: () -> Void

    var body: some View {
        MutedLine(text: MutedThreadFold.label, hint: "Shows the hidden posts", id: "mutedThread", onShow: onShow)
    }
}

/// A thread's card in the feed, with what a muted word hides folded into one
/// row. `card` draws the thread it is given; `rowId` is the entry whose place
/// the row takes.
struct MutedThreadCard<Card: View>: View {
    let thread: FeedThread<FeedNote>
    @ViewBuilder let card: (_ thread: FeedThread<FeedNote>, _ rowId: String?) -> Card
    @ObservedObject private var reveal = MutedWordReveal.shared

    var body: some View {
        if thread.foldedIds.isEmpty || reveal.isThreadRevealed(thread.rootId) {
            card(thread, nil)
        } else if thread.isOneHiddenPost {
            MutedWordRow(noteId: thread.rootId, hidden: true) { card(thread, nil) }
        } else if thread.isAllFolded {
            MutedThreadRow { reveal.revealThread(thread.rootId) }
        } else {
            let folded = thread.folded
            card(folded.thread, folded.rowId)
        }
    }
}

private struct MutedLine: View {
    let text: String
    let hint: String
    let id: String
    let onShow: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye.slash")
                .font(.appSystem(size: 12, weight: .regular))
                .foregroundColor(.secondary)
            Text(text)
                .font(.appSystem(size: 13, weight: .regular))
                .foregroundColor(.secondary)
            Spacer(minLength: 0)
            Button("Show", action: onShow)
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.accentText)
                .buttonStyle(.borderless)
                .accessibilityIdentifier(id + "Show")
                .accessibilityHint(hint)
        }
        .padding(.vertical, 6)
        // Keeps the Show button's own identifier: set on the stack
        // alone, it replaced every child's.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id + "Row")
    }
}
