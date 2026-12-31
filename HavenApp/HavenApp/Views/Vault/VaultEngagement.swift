import SwiftUI

// MARK: - Reaction Emoji Display

/// Maps raw kind-7 reaction content to a displayable emoji.
/// "+"/empty is a standard like (heart), "-" a dislike; custom-emoji
/// shortcodes and plain text fall back to the heart.
func reactionDisplayEmoji(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    switch trimmed {
    case "", "+", "+1", "❤", "❤️": return "❤️"
    case "-", "-1": return "👎"
    default: break
    }
    if let emoji = trimmed.first(where: { $0.isEmojiRenderable }) {
        return String(emoji)
    }
    return "❤️"
}

/// Unique display emojis for a set of raw reaction contents, in first-seen
/// order. A `:shortcode:` whose image `customShortcodes` knows stays as
/// written, so the row can draw it.
func reactionEmojiSummary(_ emojis: [String], limit: Int, customShortcodes: Set<String> = []) -> String {
    var seen = Set<String>()
    var result: [String] = []
    for raw in emojis {
        let display = CustomEmoji.shownShortcode(raw, known: customShortcodes) ?? reactionDisplayEmoji(raw)
        if seen.insert(display).inserted {
            result.append(display)
            if result.count == limit { break }
        }
    }
    return result.isEmpty ? "❤️" : result.joined()
}

private extension Character {
    /// True when the character renders as an emoji glyph (excludes plain digits/text).
    var isEmojiRenderable: Bool {
        guard let first = unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation
            || unicodeScalars.contains { $0.properties.isEmojiModifierBase }
            || (first.properties.isEmoji && unicodeScalars.count > 1)
    }
}


// MARK: - ReactorsListView

struct ReactorsListView: View {
    let reactors: [(pubkey: String, emoji: String)]
    var onDismiss: (() -> Void)? = nil
    @EnvironmentObject var nostrService: NostrService

    var body: some View {
        PeopleListSheet(title: "Reactions", items: reactors, pubkey: { $0.pubkey }, onDismiss: onDismiss) { reactor in
            PeopleListPerson(pubkey: reactor.pubkey, profile: nostrService.profiles[reactor.pubkey]) {
                Text(reactionDisplayEmoji(reactor.emoji))
                    .font(.appSystem(size: 20))
            }
        }
    }
}

// MARK: - RepostersListView

struct RepostersListView: View {
    let pubkeys: [String]
    var onDismiss: (() -> Void)? = nil
    @EnvironmentObject var nostrService: NostrService

    var body: some View {
        PeopleList(title: "Reposted By", pubkeys: pubkeys, onDismiss: onDismiss)
    }
}

// MARK: - QuotersListView

struct QuotersListView: View {
    let pubkeys: [String]
    var onDismiss: (() -> Void)? = nil
    @EnvironmentObject var nostrService: NostrService

    var body: some View {
        PeopleList(title: "Quoted By", pubkeys: pubkeys, onDismiss: onDismiss)
    }
}

/// Reposts and quotes: only who, nothing at the end of the row.
private struct PeopleList: View {
    let title: String
    let pubkeys: [String]
    let onDismiss: (() -> Void)?
    @EnvironmentObject var nostrService: NostrService

    var body: some View {
        PeopleListSheet(title: title, items: pubkeys, pubkey: { $0 }, onDismiss: onDismiss) { pubkey in
            PeopleListPerson(pubkey: pubkey, profile: nostrService.profiles[pubkey]) { EmptyView() }
        }
    }
}
