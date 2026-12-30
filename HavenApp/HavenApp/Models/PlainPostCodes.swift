import Foundation

/// The posts named without `nostr:` in a text being written, and that text
/// once one of them is to be shown as the post (`PlainRefBar`). The codes
/// `PlainPostLinks` and `MessageLinks` draw as links, so the bar never offers
/// a frame for anything else. Web twin: `net/message-refs.js` (`plainPosts`,
/// `showPost`).
enum PlainPostCodes {
    /// As `QuoteReference.bareRegex`, for posts, in any case.
    private static let regex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_/:.=?&#%+~@-])@?((?:note|nevent|naddr)1[02-9ac-hj-np-z]+)(?![A-Za-z0-9])"#,
        options: .caseInsensitive)
    /// A group's code is its page, framed or not.
    private static let groupKind = 39000

    /// Each code once, in lower case, in the order written.
    static func codes(in text: String) -> [String] {
        var seen = Set<String>()
        return places(in: text).map(\.code).filter { seen.insert($0).inserted }
    }

    /// `text` with `nostr:` in front of `code` wherever it stands plain.
    static func showing(_ code: String, in text: String) -> String {
        let out = NSMutableString(string: text)
        for place in places(in: text).reversed() where place.code == code {
            out.replaceCharacters(in: place.range, with: "nostr:" + code)
        }
        return out as String
    }

    /// Where each plain `code` stands in `text`, in UTF-16 units, an `@` before it included.
    static func ranges(of code: String, in text: String) -> [NSRange] {
        places(in: text).filter { $0.code == code }.map(\.range)
    }

    /// The cursor or selection, kept at its place in the words, after `old`
    /// became `new` by showing one of its codes. Nil for any other change.
    static func selection(_ range: NSRange, after old: String, becomes new: String) -> NSRange? {
        guard new.utf16.count > old.utf16.count,
              let code = codes(in: old).first(where: { showing($0, in: old) == new }) else { return nil }
        return selection(range, showing: code, in: old)
    }

    static func selection(_ range: NSRange, showing code: String, in text: String) -> NSRange {
        let shown = ("nostr:" + code).utf16.count
        let places = ranges(of: code, in: text)
        func moved(_ offset: Int) -> Int {
            places.reduce(offset) { $1.location < offset ? $0 + shown - $1.length : $0 }
        }
        let start = moved(range.location)
        return NSRange(location: start, length: moved(range.location + range.length) - start)
    }

    private static func places(in text: String) -> [(range: NSRange, code: String)] {
        guard mayHoldCode(text) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let code = ns.substring(with: match.range(at: 1)).lowercased()
            switch QuoteReference.target(ofBech32: code) {
            case .note: return (match.range, code)
            case .address(let id):
                return QuoteReference.parseCoordinate(id)?.kind == groupKind ? nil : (match.range, code)
            default: return nil
            }
        }
    }

    /// Asked on every keystroke, and most texts name no post.
    private static func mayHoldCode(_ text: String) -> Bool {
        ["note1", "nevent1", "naddr1"].contains { text.range(of: $0, options: .caseInsensitive) != nil }
    }
}
