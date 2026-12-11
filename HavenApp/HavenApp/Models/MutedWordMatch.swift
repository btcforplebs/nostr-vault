import Foundation

/// Whole-word matching for muted words (and clean mode): a word or phrase
/// matches only where it is not part of a longer word, in any case. "ass"
/// hides "Ass!" but not "class". Letters and digits of any script count as
/// part of a word. A word that starts or ends with another character
/// ("c++", "#tag") needs no boundary on that side. Runs of white space in the
/// text count as one space, so a muted phrase still matches across a line
/// break. Same rule as web `muted-words.js` and Android `MutedWordMatch.kt`.
enum MutedWordMatch {
    static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    /// Whether `text` holds `word` (already lowercased, as MuteList keeps
    /// them) as a whole word.
    static func contains(_ text: String, word: String) -> Bool {
        guard !word.isEmpty, !text.isEmpty else { return false }
        let haystack = word.contains(" ") ? collapsedSpaces(text) : text
        let needsStart = word.first.map(isWordCharacter) ?? false
        let needsEnd = word.last.map(isWordCharacter) ?? false
        var from = haystack.startIndex
        while from < haystack.endIndex,
              let r = haystack.range(of: word, options: [.caseInsensitive], range: from..<haystack.endIndex) {
            let startOK = !needsStart || r.lowerBound == haystack.startIndex
                || !isWordCharacter(haystack[haystack.index(before: r.lowerBound)])
            let endOK = !needsEnd || r.upperBound == haystack.endIndex || !isWordCharacter(haystack[r.upperBound])
            if startOK && endOK { return true }
            from = haystack.index(after: r.lowerBound)
        }
        return false
    }

    static func containsAny(_ text: String, words: [String]) -> Bool {
        guard !text.isEmpty else { return false }
        return words.contains { contains(text, word: $0) }
    }

    private static func collapsedSpaces(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
    }
}

/// Remembers `MutedWordMatch.containsAny` answers for one word list, so a
/// feed filtered again and again matches each note's text once. Every pass
/// ran every word over every held note: about 110 ms a pass on 10,000 notes,
/// 80% of the filter (RESEARCH/NV_RELAY_CARD_SLOWDOWN_2026_12_11.md).
///
/// Kept per note id, with the text the answer is for: a bare repost is asked
/// about under one id with no text first and its original's text later.
/// Keyed by the text itself it saved nothing, since hashing a note's text
/// (a bridged string) cost as much as matching it. A different word list
/// starts it over. Called from the main thread and from the thread regroup,
/// hence the lock.
final class MutedWordMemo: @unchecked Sendable {
    static let shared = MutedWordMemo()
    /// Past this many notes it starts over rather than grow without end.
    static let maxEntries = 30_000

    private let lock = NSLock()
    private var words: [String] = []
    private var answers: [String: (text: String, hit: Bool)] = [:]

    /// `id` empty (nothing to keep it under) asks the matcher every time.
    func containsAny(_ text: String, words: [String], id: String) -> Bool {
        guard !text.isEmpty, !words.isEmpty else { return false }
        guard !id.isEmpty else { return MutedWordMatch.containsAny(text, words: words) }
        lock.lock()
        if words != self.words {
            self.words = words
            answers.removeAll(keepingCapacity: true)
        }
        let known = answers[id]
        lock.unlock()
        if let known, known.text == text { return known.hit }

        let hit = MutedWordMatch.containsAny(text, words: words)
        lock.lock()
        // Only if the list is still the one this answer is for.
        if words == self.words {
            if answers.count >= Self.maxEntries { answers.removeAll(keepingCapacity: true) }
            answers[id] = (text, hit)
        }
        lock.unlock()
        return hit
    }
}
