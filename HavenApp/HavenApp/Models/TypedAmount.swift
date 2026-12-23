import Foundation

/// Reads an amount someone typed, in any digits and any region's number
/// format. An amount it can't read for sure is nil, never a guess: the screen
/// turns Send off.
enum TypedAmount {
    /// Whole sats from 1 to `max`. Marks between groups of three are fine
    /// ("1,000", "1.000", "1 000"); a fraction of a sat isn't.
    static func sats(_ text: String, max: Int) -> Int? {
        guard let clean = normalized(text) else { return nil }
        let digits: String
        if clean.allSatisfy(\.isNumber) {
            digits = clean
        } else {
            guard let joined = ungrouped(clean) else { return nil }
            digits = joined
        }
        guard let sats = Int(digits), sats > 0, sats <= max else { return nil }
        return sats
    }

    /// `text` trimmed, with every digit as 0-9 and every space or apostrophe
    /// used between groups as "_". Nil when anything else but "." and "," is in it.
    static func normalized(_ text: String) -> String? {
        var out = ""
        for scalar in text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            if scalar.properties.numericType == .decimal, let value = scalar.properties.numericValue {
                out += String(Int(value))
                continue
            }
            switch scalar {
            case ".", ",": out.unicodeScalars.append(scalar)
            case "\u{066B}": out += "."  // Arabic decimal mark
            case "\u{066C}", " ", "\u{00A0}", "\u{202F}", "\u{2009}", "'", "\u{2019}": out += "_"
            default: return nil
            }
        }
        return out.isEmpty ? nil : out
    }

    /// The digits of a number whose marks can only be group marks: one kind of
    /// mark, three digits after the last one, two or three between marks
    /// (1,00,000 is one lakh). Nil otherwise.
    static func ungrouped(_ clean: String) -> String? {
        let marks = Set(clean.filter { !$0.isNumber })
        guard marks.count == 1, let mark = marks.first else { return nil }
        let groups = clean.split(separator: mark, omittingEmptySubsequences: false)
        guard let first = groups.first, (1...3).contains(first.count), !first.hasPrefix("0"), groups.last?.count == 3,
              groups.dropFirst().dropLast().allSatisfy({ (2...3).contains($0.count) }) else { return nil }
        return groups.joined()
    }
}
