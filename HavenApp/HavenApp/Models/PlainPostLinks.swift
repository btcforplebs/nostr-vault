import Foundation

/// A post named without `nostr:` (`nevent1…`, `note1…`, `naddr1…`) in the
/// running text: a short tappable link, never a frame, and nothing is fetched
/// to draw it (Logen 2026-12-30: "just the nevent is a reference that people
/// want not rendered"). A tap opens the post. Messages use the same words
/// (`MessageLinks`); web and Android twins too.
enum PlainPostLinks {
    /// `nevent1qq…x4f2`
    static func label(_ bech32: String) -> String {
        guard let one = bech32.firstIndex(of: "1") else { return bech32 }
        let head = bech32[..<(bech32.index(one, offsetBy: 3, limitedBy: bech32.endIndex) ?? bech32.endIndex)]
        return bech32.count > head.count + 5 ? "\(head)…\(bech32.suffix(4))" : bech32
    }

    static func url(_ bech32: String) -> URL? { URL(string: "nostr:" + bech32) }

    /// The code in a `nostr:` link to a post, or nil for any other link.
    static func code(in url: URL) -> String? {
        guard url.scheme?.lowercased() == "nostr" else { return nil }
        let code = url.absoluteString.dropFirst("nostr:".count).lowercased()
        return isPost(code) ? code : nil
    }

    /// `text` with every bare post code shown short and linked. Text that is
    /// a link already, or code, stays as it is; a link whose address is a
    /// bare code (`[label](nevent1…)` in an article) opens the post.
    static func linked(_ text: AttributedString) -> AttributedString {
        var out = text
        for run in text.runs {
            guard let link = run.link, link.scheme == nil, isPost(link.absoluteString.lowercased()) else { continue }
            out[run.range].link = url(link.absoluteString.lowercased())
        }
        let plain = String(out.characters)
        guard mayHoldCode(plain) else { return out }
        let ns = plain as NSString
        for match in QuoteReference.bareRegex.matches(in: plain, range: NSRange(location: 0, length: ns.length)).reversed() {
            let bech = ns.substring(with: match.range(at: 1))
            guard isPost(bech), let url = url(bech),
                  let range = Range<AttributedString.Index>(match.range, in: out),
                  !out[range].runs.contains(where: { $0.link != nil || $0.inlinePresentationIntent?.contains(.code) == true })
            else { continue }
            var short = AttributedString(label(bech))
            if let run = out[range].runs.first { short.mergeAttributes(run.attributes) }
            short.link = url
            out.replaceSubrange(range, with: short)
        }
        return out
    }

    private static func mayHoldCode(_ text: String) -> Bool {
        text.contains("note1") || text.contains("nevent1") || text.contains("naddr1")
    }

    private static func isPost(_ bech32: String) -> Bool {
        guard bech32.hasPrefix("note1") || bech32.hasPrefix("nevent1") || bech32.hasPrefix("naddr1") else { return false }
        return QuoteReference.target(ofBech32: bech32) != nil
    }
}
