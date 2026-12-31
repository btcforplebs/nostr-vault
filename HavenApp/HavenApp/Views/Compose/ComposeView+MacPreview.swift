import SwiftUI

/// The Mac composer: one column. Preview swaps the editor for the note as it
/// will post, and a second press (now "Edit") goes back. The note being
/// answered (a reply's parent, a quote's note) stays pinned above both, so it
/// can be read while writing and while checking the preview.
extension ComposeView {
    /// Mac only: the replied-to or quoted note above the editor and the preview.
    var pinsAnsweredNote: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    /// The replied-to or quoted note: folded to two lines, opened by a tap
    /// (ComposerAnsweredNote). A quoted stream, song or listing keeps its card.
    @ViewBuilder
    func answeredCard(_ note: FeedNote, role: ComposerAnsweredNote.Role) -> some View {
        if role == .reply || ComposerAnsweredNote.folds(note) {
            ComposerAnsweredNote(note: note, role: role, isOpen: $answeredNoteOpen)
        } else {
            QuotedNoteView(note: note)
                .environmentObject(nostrService)
        }
    }

    #if os(macOS)
    /// The note being answered, pinned above the editor and the preview. A tall
    /// quote scrolls inside its own box so the editor keeps its room.
    @ViewBuilder
    var answeredNoteBar: some View {
        if effectiveReplyTo != nil || effectiveQuoteTo != nil {
            ScrollView {
                answeredNote
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { answeredNoteHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            // Its own height, up to 220 pt (420 pt open); past that it scrolls.
            .frame(height: min(max(answeredNoteHeight, 1), answeredNoteOpen ? 420 : 220))
            .padding(.horizontal, 20)
            .padding(.top, 16)
        }
    }

    @ViewBuilder
    private var answeredNote: some View {
        if let parent = effectiveReplyTo {
            answeredCard(parent, role: .reply)
        } else if let quoted = effectiveQuoteTo {
            answeredCard(quoted, role: .quote)
        }
    }

    /// Preview / Edit, beside Post in the Mac header.
    var macPreviewButton: some View {
        Button {
            // Built before the pane shows, so it never shows older text.
            if !showingPreview { drawPreview() }
            showingPreview.toggle()
            isEditorFocused = !showingPreview
        } label: {
            Text(showingPreview ? "Edit" : "Preview")
                .fontWeight(.semibold)
        }
        .buttonStyle(.bordered)
        .keyboardShortcut("p", modifiers: [.command, .shift])
        .help(showingPreview ? "Back to editing (⇧⌘P)" : "See the note as it will post (⇧⌘P)")
        .accessibilityLabel(showingPreview ? "Edit note" : "Preview note")
    }
    #endif
}
