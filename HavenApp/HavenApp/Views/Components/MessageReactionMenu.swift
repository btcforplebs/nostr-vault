import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Long-press (right-click on the Mac) a chat bubble to react: the quick
/// bar's emoji (the feed's tapback options), "More Emoji…" for the full
/// picker (custom emoji and Make Genmoji included, `EmojiPickerView`),
/// "Remove" for each reaction of yours on it, and Copy for its words, since
/// the press now opens this menu.
/// Used by the DM bubble (`MessageBubbleView`) and the group bubble.
struct MessageReactionMenu: ViewModifier {
    /// False for a bubble that can't take reactions (still sending, or a
    /// DM stored before reactions, with no rumor id).
    let enabled: Bool
    /// The text Copy puts on the clipboard; nil hides Copy.
    let copyText: String?
    /// Your own reactions on this message.
    let mine: [MessageReaction]
    let onPick: (ReactionPick) -> Void
    let onRemove: (MessageReaction) -> Void
    /// A group admin's "Delete for everyone" (9005); nil hides it.
    var onDelete: (() -> Void)? = nil
    /// Reply to this message (groups, a `q` tag); nil hides it.
    var onReply: (() -> Void)? = nil
    @State private var showingPicker = false

    func body(content: Content) -> some View {
        if enabled {
            content
                .contextMenu { menu }
                .sheet(isPresented: $showingPicker) {
                    EmojiPickerView(onSelect: { pick in
                        showingPicker = false
                        choose(pick)
                    })
                    #if os(iOS)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    #endif
                }
        } else {
            content
        }
    }

    @ViewBuilder private var menu: some View {
        let options = ReactionTapback.options(defaultContent: ConfigService.shared.config.defaultReactionEmoji)
        ControlGroup {
            ForEach(options.prefix(4), id: \.self) { pick in
                Button { choose(pick) } label: {
                    Text(pick.custom.map { ":\($0.shortcode):" } ?? pick.content)
                }
                .accessibilityLabel("React \(pick.content)")
            }
        }
        Button { showingPicker = true } label: { Label("More Emoji…", systemImage: "face.smiling") }
        if let onReply {
            Button(action: onReply) { Label("Reply", systemImage: "arrowshape.turn.up.left") }
        }
        ForEach(mine, id: \.id) { reaction in
            Button(role: .destructive) { onRemove(reaction) } label: {
                Label("Remove \(ReactionGrouping.emoji(for: reaction.content))", systemImage: "xmark.circle")
            }
        }
        if let copyText, !copyText.isEmpty {
            Button {
                #if os(iOS)
                UIPasteboard.general.string = copyText
                #else
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copyText, forType: .string)
                #endif
            } label: { Label("Copy", systemImage: "doc.on.doc") }
        }
        if let onDelete {
            Button(role: .destructive, action: onDelete) { Label("Delete for everyone", systemImage: "trash") }
        }
    }

    /// Picking an emoji you already put on it takes that one back instead.
    private func choose(_ pick: ReactionPick) {
        if let same = mine.first(where: { ($0.content == pick.content || $0.content == pick.custom?.content) }) {
            onRemove(same)
            return
        }
        EmojiPaletteStore.shared.recordUse(pick)
        onPick(pick)
    }
}

extension View {
    func messageReactionMenu(enabled: Bool, copyText: String?, mine: [MessageReaction],
                             onPick: @escaping (ReactionPick) -> Void,
                             onRemove: @escaping (MessageReaction) -> Void,
                             onDelete: (() -> Void)? = nil, onReply: (() -> Void)? = nil) -> some View {
        modifier(MessageReactionMenu(enabled: enabled, copyText: copyText, mine: mine, onPick: onPick, onRemove: onRemove,
                                     onDelete: onDelete, onReply: onReply))
    }
}
