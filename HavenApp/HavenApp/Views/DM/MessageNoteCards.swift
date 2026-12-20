import SwiftUI

/// The notes a message links to (`note1`/`nevent1`) that are already on the
/// device, as cards under the bubble; a tap opens the note. Nothing here asks
/// the network: a private message must not make the app fetch anything, so a
/// note not held yet stays a "Note" link in the text (`MessageMentions`),
/// fetched only when it is tapped. Shared by the DM and group bubbles.
struct MessageNoteCards: View {
    let text: String
    let width: CGFloat
    let onOpen: (String) -> Void

    var body: some View {
        let held = MessageMentions.linkedNoteIDs(in: text).compactMap { FeedService.shared.findNote(id: $0) }
        if !held.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(held, id: \.id) { note in
                    QuotedNoteView(note: note)
                        .frame(width: width)
                        .contentShape(Rectangle())
                        .onTapGesture { onOpen(note.id) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("Opens the note.")
                }
            }
        }
    }
}

extension View {
    /// The note a bubble's "Note" link or card opened, as a sheet.
    func messageNoteSheet(_ opened: Binding<IdentifiableString?>) -> some View {
        sheet(item: opened) { item in
            NoteDetailViewWrapper(noteId: item.id, onDismiss: { opened.wrappedValue = nil })
                .environmentObject(NostrService.shared)
                .environmentObject(ConfigService.shared)
        }
    }
}
