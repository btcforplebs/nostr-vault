import Foundation

/// The custom emoji of a message (NIP-30), kept with it from its `emoji` tags.
/// A picture shows only when this device already has it, so a message can't
/// make it load one; until then, and past the hundredth, it reads `:name:`.
/// Android and web twins: the same limits.
enum MessageEmoji {
    static let maxPictures = 100

    /// Those `content` uses, as many as a post may draw; nil when there are none.
    static func of(_ content: String, tags: [[String]]) -> [CustomEmoji]? {
        guard content.contains(":"), tags.contains(where: { $0.first == "emoji" }) else { return nil }
        // Every piece with a ":" on both sides.
        var used = Set(content.split(separator: ":", omittingEmptySubsequences: false).dropFirst().dropLast()
            .filter { $0.utf8.count <= 100 }.map(String.init))
        var found: [CustomEmoji] = []
        // Stops at the last one it may draw: a message can carry thousands of tags.
        for tag in tags where tag.count > 1 && used.contains(tag[1]) {
            guard let emoji = CustomEmoji.from(tag: tag) else { continue }
            used.remove(emoji.shortcode)
            found.append(emoji)
            if found.count == CustomEmoji.maxDrawnPerEvent { break }
        }
        return found.isEmpty ? nil : found
    }

    enum Piece: Equatable {
        case text(AttributedString)
        case picture(CustomEmoji)
    }

    /// `text` cut where a picture goes. Only an emoji in `here`, by address,
    /// becomes one, and never inside a link or a person's name.
    static func pieces(_ text: AttributedString, emoji: [CustomEmoji], here: Set<String>) -> [Piece] {
        let shown = Dictionary(emoji.filter { here.contains($0.url) }.map { ($0.shortcode, $0) }, uniquingKeysWith: { first, _ in first })
        guard !shown.isEmpty else { return [.text(text)] }
        var out: [Piece] = []
        var plain = AttributedString()
        var left = maxPictures
        for run in text.runs {
            guard run.link == nil else { plain += AttributedString(text[run.range]); continue }
            for segment in CustomEmoji.segments(String(text[run.range].characters), emojis: shown) {
                switch segment {
                case .text(let words): plain += AttributedString(words, attributes: run.attributes)
                case .emoji(let emoji) where left > 0:
                    left -= 1
                    if !plain.characters.isEmpty { out.append(.text(plain)) }
                    plain = AttributedString()
                    out.append(.picture(emoji))
                case .emoji(let emoji): plain += AttributedString(emoji.content, attributes: run.attributes)
                }
            }
        }
        if !plain.characters.isEmpty { out.append(.text(plain)) }
        return out
    }
}
