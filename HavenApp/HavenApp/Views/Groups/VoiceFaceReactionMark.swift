import SwiftUI

/// A reaction on someone's face in the voice room, where the mute mark sits
/// (Logen e11876a8): it pops in, stays, and fades (RoomFaceReactions.shown);
/// each new one pops again. A custom emoji is its image, but only for someone
/// whose face may be shown: anyone else's image host would learn your IP,
/// so theirs is a ✨ read out as its shortcode.
struct VoiceFaceReactionMark: View {
    let face: RoomFaceReactions.Face
    let imageOk: Bool
    var size: CGFloat = 30
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var popped = false

    var body: some View {
        glyph
            .frame(width: size, height: size)
            .background(Circle().fill(Color.platformWindowBackground))
            .overlay(Circle().stroke(face.mine ? Color.havenPurple : Color.platformSeparator, lineWidth: 1.5))
            .scaleEffect(popped || reduceMotion ? 1 : 0.4)
            .onAppear {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { popped = true }
            }
            .accessibilityLabel(face.custom.map { ":\($0.shortcode):" } ?? face.emoji)
            .accessibilityIdentifier("voiceFaceReaction")
    }

    @ViewBuilder private var glyph: some View {
        if let custom = face.custom {
            if imageOk {
                CustomEmojiImage(emoji: custom, size: size * 0.7)
            } else {
                Text("✨").font(.system(size: size * 0.55))
            }
        } else {
            Text(face.emoji).font(.system(size: size * 0.6))
        }
    }
}
