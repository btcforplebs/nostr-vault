import Foundation

/// Finding locked file links (`DMFile.link`) in what someone typed. The app
/// keeps a received file as a link on its own, but a pasted one can sit in
/// brackets, after a tab or against a full stop.
extension DMFile {
    /// `text` with each file link a word of its own, without the brackets or
    /// punctuation around it, so whoever reads it word by word finds it. One
    /// that doesn't read becomes "File": it can still hold a key.
    static func separated(_ text: String) -> String {
        guard text.contains(marker) else { return text }
        var out = ""
        var cursor = text.startIndex
        while cursor < text.endIndex {
            let start = text[cursor...].firstIndex { !$0.isWhitespace } ?? text.endIndex
            out += text[cursor..<start]
            let end = text[start...].firstIndex(where: \.isWhitespace) ?? text.endIndex
            let word = text[start..<end]
            cursor = end
            guard let words = linkWords(in: word) else { out += word; continue }
            if let last = out.last, last != " ", last != "\n" { out += " " }
            out += words.joined(separator: " ")
            if end < text.endIndex, text[end] != " ", text[end] != "\n" { out += " " }
        }
        return out
    }

    /// The words `word` comes apart into, or nil when it holds no file link.
    private static func linkWords(in word: Substring) -> [String]? {
        var out: [String] = []
        var rest = word
        var plain = ""
        var found = false
        func keep(_ text: String, before: Bool) {
            var text = Substring(text)
            if found { text = text.drop { closing.contains($0) } }
            if before { while let last = text.last, opening.contains(last) { text.removeLast() } }
            if !text.isEmpty { out.append(String(text)) }
        }
        while let mark = rest.range(of: marker) {
            let tail = rest[mark.upperBound...].prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
            guard !tail.isEmpty else {
                plain += rest[..<mark.upperBound]
                rest = rest[mark.upperBound...]
                continue
            }
            // The nearest one before the key: another address can be typed against it.
            let scheme = rest[..<mark.lowerBound].range(of: "https://", options: [.caseInsensitive, .backwards])
            let start = scheme?.lowerBound ?? rest.startIndex
            keep(plain + rest[..<start], before: true)
            plain = ""
            found = true
            let link = (scheme == nil ? "" : "https://") + rest[(scheme?.upperBound ?? start)..<tail.endIndex]
            guard parseLink(link) != nil else {
                out.append(String(localized: "File"))
                return out
            }
            out.append(link)
            rest = rest[tail.endIndex...]
        }
        guard found else { return nil }
        keep(plain + rest, before: false)
        return out
    }

    private static let opening: Set<Character> = ["<", "(", "[", "{", "\"", "'", "“", "‘"]
    private static let closing: Set<Character> = [">", ")", "]", "}", "\"", "'", "”", "’", ",", ".", "!", "?", ";", ":"]
}
