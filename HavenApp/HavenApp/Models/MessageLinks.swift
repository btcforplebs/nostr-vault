import Foundation

/// The Nostr links in a message (DM, private group or group chat): which ones
/// become cards, which read as `@Name`, and the words left between them.
///
/// Reading only: nothing here looks anything up. A relay named inside a link
/// is never read, because whoever wrote the message picked it.
///
/// Sending, notifying and muting read a message with
/// `MessageMentions.mentions(in:)`, which does not see a bare `npub1…`; this
/// does, for display alone. Android and web twins use the same labels.
enum MessageLinks {
    /// A post, article, stream… a message links to.
    struct Ref: Hashable, Identifiable {
        /// 64-hex event id, or `naddr:<kind>:<pubkey>:<d>`.
        let id: String
        var kind: Int?
        var author: String?
        /// As written, lowercased, without `nostr:`.
        let bech32: String
        var label: String { MessageLinks.label(kind: kind) }
    }

    enum Target: Equatable {
        case card(Ref)
        /// The same code without `nostr:`: a link in the words, not a card.
        case link(Ref)
        case person(bech32: String, pubkey: String)
        /// A Lightning invoice, as the feed reads one.
        case invoice(NoteInvoices.Match)
        /// A Cashu token, as written, without `cashu:`.
        case cashu(String)
        /// A link to an audio file, as written.
        case audio(String)

        /// The post a card or a link names.
        var post: Ref? {
            switch self {
            case .card(let ref), .link(let ref): return ref
            default: return nil
            }
        }
    }

    /// The post a tapped link in a message's words names.
    static func post(from url: URL) -> Ref? {
        PlainPostLinks.code(in: url).flatMap { target(of: $0)?.post }
    }

    /// What goes under a message's words, a row each.
    enum Item: Identifiable, Equatable {
        case card(Ref)
        case invoice(NoteInvoices.Match)
        case cashu(String)
        case audio(String)

        init?(_ target: Target) {
            switch target {
            case .card(let ref): self = .card(ref)
            case .invoice(let match): self = .invoice(match)
            case .cashu(let token): self = .cashu(token)
            case .audio(let url): self = .audio(url)
            case .link, .person: return nil
            }
        }

        /// The same link twice is one row.
        var id: String {
            switch self {
            case .card(let ref): return ref.id
            case .invoice(let match): return match.invoice
            case .cashu(let token): return token
            case .audio(let url): return url
            }
        }

        /// What it is called in one line of text, and in the words past `maxCards`.
        var label: String {
            switch self {
            case .card(let ref): return ref.label
            case .invoice: return "Lightning invoice"
            case .cashu: return "Cashu token"
            case .audio: return "Audio"
            }
        }
    }

    /// A message as its bubble draws it.
    struct Parsed {
        let text: String
        let items: [Item]
        /// The posts among them.
        var cards: [Ref] { items.compactMap { if case .card(let ref) = $0 { return ref } else { return nil } } }
    }

    struct Token {
        let range: Range<String.Index>
        let target: Target
    }

    /// Cards and rows drawn under one message; further ones show as their label.
    static let maxCards = 10
    /// Links and names in one message that open something; the rest are the same words.
    static let maxTappable = 200

    /// What a link is called. A `note1…` or an `nevent1…` that names no kind is a post.
    static func label(kind: Int?) -> String {
        guard let kind else { return "Post" }
        switch kind {
        case 30023, 30024: return "Article"
        case 30311: return "Live stream"
        case 36787, 31337: return "Song"
        case 30054: return "Podcast"
        case 30000...30007, 30015, 30030, 34139, 39089, 39092: return "List"
        case 30018, 30020, 30402, 30403: return "Listing"
        case 39000: return "Group"
        case 1, 6, 16, 20, 21, 22, 1068, 1111, 1222, 9802, 34235, 34236: return "Post"
        default: return "Nostr link"
        }
    }

    // MARK: - Finding

    private static let bech = #"((?:npub|nprofile|note|nevent|naddr)1[02-9ac-hj-np-z]+)(?![A-Za-z0-9])"#
    /// `nostrvault.app/p/…` and `/thread/…`, a query or fragment included.
    private static let shareRegex = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}_/=.-])(?:https?://(?:www\.)?nostrvault\.app|nostrvault:/)/(?:p|thread)/"# + bech
            + #"/?(?:[?#][^\s<>"]*[^\s<>".,;:!?)\]])?"#,
        options: .caseInsensitive)
    private static let codeRegex = try! NSRegularExpression(
        pattern: #"(?:(?<![A-Za-z0-9_/=])@?nostr:(?://)?|(?<![A-Za-z0-9_/:.=?&#%+~@-])@?)"# + bech,
        options: .caseInsensitive)

    /// A whole Cashu token (`cashuA…` or `cashuB…`), with or without `cashu:`.
    private static let cashuRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])(?:cashu:(?://)?)?((?-i:cashu[AB])[A-Za-z0-9+/_-]{40,}={0,2})"#, options: .caseInsensitive)

    /// Every link found, in order. One inside another site's address stays part of it.
    static func tokens(in text: String) -> [Token] {
        guard mayHoldCode(text) else { return [] }
        let whole = NSRange(text.startIndex..., in: text)
        var found = MessageMentions.mentions(in: text).map {
            Token(range: $0.range, target: .person(bech32: $0.bech32, pubkey: $0.pubkey))
        }
        func add(_ range: Range<String.Index>, _ target: Target?) {
            guard let target, !found.contains(where: { $0.range.overlaps(range) }) else { return }
            found.append(Token(range: range, target: target))
        }
        for match in shareRegex.matches(in: text, range: whole) {
            guard let range = Range(match.range, in: text), let id = Range(match.range(at: 1), in: text) else { continue }
            let path = text[range.lowerBound..<id.lowerBound].lowercased()
            // `/p/` is a person's page and `/thread/` a post's; any other pairing stays a plain link.
            switch target(of: String(text[id])) {
            case .person? where path.hasSuffix("/p/"), .card? where path.hasSuffix("/thread/"): add(range, target(of: String(text[id])))
            default: break
            }
        }
        let links = ProfileBioLinks.links(in: text)
        let pages = links.map(\.range)
        for link in links where isAudio(link.url) {
            let url = String(text[link.range])
            // A bare host has no scheme; a locked file is DMAttachment's to take out.
            if url.lowercased().hasPrefix("http"), !DMFile.isLink(url) { add(link.range, .audio(url)) }
        }
        for match in codeRegex.matches(in: text, range: whole) {
            guard let range = Range(match.range, in: text), let id = Range(match.range(at: 1), in: text),
                  !pages.contains(where: { $0.overlaps(range) }), !isHostOrAddress(after: id, in: text) else { continue }
            let target = target(of: String(text[id]))
            let isQuote = text[range.lowerBound..<id.lowerBound].lowercased().contains("nostr:")
            add(range, isQuote ? target : target?.post.map(Target.link) ?? target)
        }
        for (range, match) in NoteInvoices.located(in: text) where !pages.contains(where: { $0.overlaps(range) }) {
            add(range, .invoice(match))
        }
        for match in cashuRegex.matches(in: text, range: whole) {
            guard let range = Range(match.range, in: text), let token = Range(match.range(at: 1), in: text),
                  !pages.contains(where: { $0.overlaps(range) }) else { continue }
            add(range, .cashu(String(text[token])))
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// Whether a web link is to an audio file, by the end of its path. Android and web twins: the same five.
    static func isAudio(_ url: URL) -> Bool {
        ["mp3", "m4a", "ogg", "wav", "flac"].contains(url.pathExtension.lowercased())
    }

    /// Whether a code could be in `text`: one pass over its bytes for the end
    /// of `npub1`, `nprofile1`, `note1`, `nevent1` or `naddr1`, an invoice's
    /// `lnbc` / `lntb`, `cashu`, or an audio file's ending. Most messages stop here, so search can read thousands of them.
    static func mayHoldCode(_ text: String) -> Bool {
        // The last eight bytes, in lower case.
        var last: UInt64 = 0
        for byte in text.utf8 {
            last = last << 8 | UInt64(byte | 0x20)
            switch last & 0xFFFF {
            case 0x6231, 0x6531, 0x7431, 0x7231: return true // b1, e1, t1, r1
            case 0x6263, 0x7462: // bc, tb
                if [0x6C6E_6263, 0x6C6E_7462].contains(last & 0xFFFF_FFFF) { return true }
            case 0x6875: // hu
                if last & 0xFF_FFFF_FFFF == 0x63_6173_6875 { return true }
            case 0x7033, 0x3461, 0x6767, 0x6176: // .mp3, .m4a, .ogg, .wav
                if [0x2E6D_7033, 0x2E6D_3461, 0x2E6F_6767, 0x2E77_6176].contains(last & 0xFFFF_FFFF) { return true }
            case 0x6163: // .flac
                if last & 0xFF_FFFF_FFFF == 0x2E_666C_6163 { return true }
            default: break
            }
        }
        return false
    }

    /// `npub1….fips` is a host and `npub1…@npub.cash` an address, not a mention.
    private static func isHostOrAddress(after id: Range<String.Index>, in text: String) -> Bool {
        guard text[id].lowercased().hasPrefix("np") else { return false }
        let rest = text[id.upperBound...]
        if rest.first == "@" { return true }
        return rest.first == "." && rest.dropFirst().first.map { $0.isLetter || $0.isNumber } == true
    }

    private static func target(of raw: String) -> Target? {
        let bech32 = raw.lowercased()
        switch QuoteReference.target(ofBech32: bech32) {
        case .profile(let pubkey): return .person(bech32: bech32, pubkey: pubkey)
        case .address(let id):
            guard let parts = QuoteReference.parseCoordinate(id) else { return nil }
            return .card(Ref(id: id, kind: parts.kind, author: parts.pubkey, bech32: bech32))
        case .note(let id):
            var ref = Ref(id: id, bech32: bech32)
            if bech32.hasPrefix("nevent1"), let data = Bech32.decode(bech32)?.data {
                ref.author = QuoteReference.eventPointer(fromNeventTLV: data)?.author
                ref.kind = QuoteReference.tlvEntries(data).first { $0.type == 3 && $0.value.count == 4 }
                    .map { Int($0.value.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }) }
            }
            return .card(ref)
        case nil: return nil
        }
    }

    // MARK: - Showing

    /// The words with the carded links and invoices taken out, each with a `.` or `,` right
    /// after it, and the cards that go under them: each post once, `maxCards` at most.
    static func split(_ text: String) -> Parsed {
        let found = tokens(in: text)
        var items: [Item] = []
        for item in found.compactMap({ Item($0.target) }) {
            guard let i = items.firstIndex(where: { $0.id == item.id }) else {
                if items.count < maxCards { items.append(item) }
                continue
            }
            // The same post linked twice: keep what either link says about it.
            if case .card(var first) = items[i], case .card(let ref) = item {
                first.kind = first.kind ?? ref.kind
                first.author = first.author ?? ref.author
                items[i] = .card(first)
            }
        }
        guard !items.isEmpty else { return Parsed(text: text, items: []) }
        let gone = "\u{E000}"
        var out = ""
        var cursor = text.startIndex
        for token in found {
            guard let item = Item(token.target) else { continue }
            out += text[cursor..<token.range.lowerBound]
            cursor = token.range.upperBound
            guard items.contains(where: { $0.id == item.id }) else {
                // An audio link past the last row stays a link.
                if case .audio(let url) = item { out += url } else { out += item.label }
                continue
            }
            out += gone
            if cursor < text.endIndex, ".,".contains(text[cursor]) { cursor = text.index(after: cursor) }
        }
        out += text[cursor...]
        let lines = out.components(separatedBy: "\n").compactMap { line -> String? in
            guard line.contains(gone) else { return line }
            // A card's place between two words leaves one space.
            var rest = ""
            for (i, piece) in line.components(separatedBy: gone).enumerated() {
                let spaced = i > 0 && rest.last.map { $0 == " " || $0 == "\t" } == true
                if spaced {
                    while let last = rest.last, last == " " || last == "\t" { rest.removeLast() }
                    rest += " "
                }
                rest += spaced ? piece.drop { $0 == " " || $0 == "\t" } : piece[...]
            }
            rest = rest.trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? nil : rest
        }
        return Parsed(text: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), items: items)
    }

    /// The text with every link as words: a post's label, or `@Name`.
    static func readable(_ text: String, names: [String: String]) -> String {
        guard mayHoldCode(text) else { return text }
        return pieces(text, names: names).map(\.words).joined()
    }

    /// The text for a bubble: people as `@Name` linked to their profile, web
    /// links marked as in a bio, a post named without `nostr:` as a short link.
    static func attributed(_ text: String, names: [String: String]) -> AttributedString {
        var out = AttributedString()
        for piece in pieces(text, names: names) {
            switch piece.target {
            case nil: out += ProfileBioLinks.attributed(piece.words)
            case .card, .invoice, .cashu: out += AttributedString(piece.words)
            case .audio(let url): out += ProfileBioLinks.attributed(url)
            case .link(let ref):
                var link = AttributedString(PlainPostLinks.label(ref.bech32))
                link.link = PlainPostLinks.url(ref.bech32)
                out += link
            case .person(let bech32, _):
                var name = AttributedString(piece.words)
                name.link = URL(string: "nostr:" + bech32)
                name.inlinePresentationIntent = .stronglyEmphasized
                out += name
            }
        }
        for run in out.runs.filter({ $0.link != nil }).dropFirst(maxTappable) { out[run.range].link = nil }
        return out
    }

    /// The names already known for the people the text mentions and the authors its links name.
    static func names(in text: String, lookup: (String) -> String?) -> [String: String] {
        var out: [String: String] = [:]
        for token in tokens(in: text) {
            let pubkey: String?
            switch token.target {
            case .card(let ref): pubkey = ref.author
            case .person(_, let key): pubkey = key
            case .link, .invoice, .cashu, .audio: pubkey = nil
            }
            if let pubkey, out[pubkey] == nil, let name = lookup(pubkey), !name.isEmpty { out[pubkey] = name }
        }
        return out
    }

    /// A reply from another app can open with its parent's code
    /// (`nostr:nevent1…`, NIP-C7). The quote already shows that message, so the
    /// code goes; it stays when the reply is nothing else.
    static func withoutParentCode(_ text: String, replyTo parent: String?) -> String {
        guard let parent, let first = tokens(in: text).first, let ref = first.target.post,
              ref.id == parent.lowercased(),
              text[..<first.range.lowerBound].allSatisfy(\.isWhitespace) else { return text }
        let rest = text[first.range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? text : rest
    }

    /// The text in order, each link as its words.
    private static func pieces(_ text: String, names: [String: String]) -> [(words: String, target: Target?)] {
        var out: [(words: String, target: Target?)] = []
        var cursor = text.startIndex
        for token in tokens(in: text) {
            out.append((String(text[cursor..<token.range.lowerBound]), nil))
            switch token.target {
            case .link(let ref): out.append((ref.label, token.target))
            case .card, .invoice, .cashu, .audio: out.append((Item(token.target)?.label ?? "", token.target))
            case .person(let bech32, let pubkey):
                out.append((names[pubkey].map { "@" + $0 } ?? "@" + bech32.prefix(12) + "…", token.target))
            }
            cursor = token.range.upperBound
        }
        out.append((String(text[cursor...]), nil))
        return out
    }
}
