import SwiftUI

/// One reaction on a chat message, on its chip or in the "who reacted" list.
/// A custom emoji's picture loads only when you or someone you follow sent it
/// (`pictureMayLoad`); anyone else's shows when this device already has it,
/// else as `:name:`. Reactions on posts load theirs as before (`ReactionGlyph`).
/// Web twin: `ReactionChips.jsx`.
struct MessageReactionGlyph: View {
    let chip: ReactionGrouping.Group
    let me: String
    let fontSize: CGFloat
    @State private var mayLoad: Bool
    @State private var held: PlatformImage?

    init(_ chip: ReactionGrouping.Group, me: String, fontSize: CGFloat) {
        self.chip = chip
        self.me = me
        self.fontSize = fontSize
        _mayLoad = State(initialValue: chip.pictureMayLoad(me: me, follows: FeedService.shared.followedPubkeySet))
        _held = State(initialValue: chip.custom.flatMap { MessageEmojiPictures.inMemory([$0])[$0.url] })
    }

    var body: some View {
        if let custom = chip.custom {
            Group {
                if mayLoad {
                    ReactionGlyph(chip.emoji, custom: custom, fontSize: fontSize)
                } else {
                    picture(custom)
                        .task(id: custom.url) {
                            guard held == nil else { return }
                            held = await MessageEmojiPictures.onDevice([custom])[custom.url]
                        }
                }
            }
            // Follows can load after the chat, and more people can add the same reaction.
            .onReceive(FeedService.shared.$followedPubkeys) { update(follows: Set($0)) }
            .onChange(of: chip) { update(follows: FeedService.shared.followedPubkeySet) }
        } else {
            ReactionGlyph(chip.emoji, custom: nil, fontSize: fontSize)
        }
    }

    private func update(follows: Set<String>) {
        let now = chip.pictureMayLoad(me: me, follows: follows)
        if now != mayLoad { mayLoad = now }
    }

    @ViewBuilder
    private func picture(_ custom: CustomEmoji) -> some View {
        if let held {
            Image(platformImage: held).resizable().aspectRatio(contentMode: .fit)
                .frame(width: fontSize * 1.25, height: fontSize * 1.25)
                .accessibilityLabel(custom.content)
        } else {
            Text(chip.shortName).font(.system(size: fontSize * 0.85)).foregroundColor(.secondary).lineLimit(1)
                .frame(height: fontSize * 1.25)
                .accessibilityLabel(custom.content)
        }
    }
}
