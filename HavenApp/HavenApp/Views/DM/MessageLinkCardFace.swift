import SwiftUI

/// What a message's link card shows in each state, at one height in all of
/// them (`CardShape.messageLink`). Draws only what it is given.
struct MessageLinkCardFace: View {
    let label: String
    /// The author's name when it is already known.
    let author: String?
    let state: MessageLinkLoader.State
    /// Words shown instead of everything the post holds (MessageLinkHide).
    var hidden: String? = nil
    /// The group's name, for a group link; its state never leaves idle.
    var knownTitle: String? = nil
    var names: [String: String] = [:]
    /// The cover, when this device already holds it.
    var cover: Image? = nil
    /// A song or podcast has a play button in the cover's place; true draws it as pause.
    var playing: Bool? = nil
    /// "Look on the author's relays", when the link says who wrote it.
    var onAskAuthor: (() -> Void)? = nil
    var clean: (String) -> String = { $0 }
    let tint: Color
    let font: (CGFloat, Font.Weight) -> Font

    /// The card's two pieces of text for a state.
    static func words(_ state: MessageLinkLoader.State, names: [String: String] = [:]) -> (title: String, detail: String?) {
        switch state {
        case .idle: return ("Tap to load", nil)
        case .loading: return ("Loading…", nil)
        case .notFound: return ("Not on your relays", nil)
        case .notOnAuthorRelays: return ("Not on the author's relays", nil)
        case .deleted: return ("This post was deleted", nil)
        case .filled(let post): return (post.title(names: names), post.detail)
        }
    }

    var body: some View {
        let words = hidden.map { (title: $0, detail: String?.none) } ?? Self.words(state, names: names)
        let author = hidden == nil ? author : nil
        CardSpace(shape: .messageLink, font: font) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: CardShape.messageLink.spacing) {
                    Text(author.map { "\(label) · \(clean($0))" } ?? label)
                        .font(font(11, .semibold))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Text(clean(hidden ?? knownTitle ?? words.title))
                        .font(font(14, .semibold))
                        .foregroundColor(isPlain ? .primary : .secondary)
                        .lineLimit(2)
                    if let onAskAuthor, hidden == nil {
                        Button("Look on the author's relays", action: onAskAuthor)
                            .buttonStyle(.plain)
                            .font(font(12, .regular))
                            .foregroundColor(tint)
                            .lineLimit(1)
                            .contentShape(Rectangle().inset(by: -8))
                    } else if let detail = words.detail {
                        Text(clean(detail))
                            .font(font(12, .regular))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if let playing, hidden == nil {
                    MessagePlayGlyph(playing: playing, tint: tint).frame(width: 52, height: 52)
                } else if let cover, hidden == nil {
                    cover.resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private var isPlain: Bool {
        if hidden != nil { return false }
        if case .filled = state { return true }
        return state == .idle
    }
}
