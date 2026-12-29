import Foundation

/// A pasted recipe list, one line each, without its bullets or numbers, so
/// the post doesn't print "- - 2 eggs" or "1. 1. Preheat".
enum RecipeLines {
    static func parse(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { clean($0.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty }
    }

    private static func clean(_ line: String) -> String {
        var l = Substring(line)
        if let first = l.first, "-*•".contains(first) { l = l.dropFirst() }
        if let dot = l.firstIndex(where: { $0 == "." || $0 == ")" }),
           !l[..<dot].isEmpty, l[..<dot].allSatisfy(\.isNumber) {
            let rest = l[l.index(after: dot)...]
            // "1.5 cups" is an amount, not item 1.
            if l[dot] == ")" || rest.first?.isNumber != true { l = rest }
        }
        return l.trimmingCharacters(in: .whitespaces)
    }
}
