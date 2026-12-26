import Foundation

/// The one order every box that finds a person uses (search plan §1a,
/// Logen go 5d1ce4cb): the Search tab, the WoT globe's Find someone, the
/// Vault's People, mentions and the message pickers. Pure, so
/// MediaLogicTests compiles this same file. Android twin:
/// `data/model/PeopleSearchRank.kt`; web: `net/people-rank.js`.
///
/// Sort key, lowest first:
/// 1. **Closeness:** -1 in this thread (mentions only) · 0 you · 1 follows ·
///    2 your web · 3 further out (3+ steps, from the Haven's rank copy) ·
///    4 outside. 3+ steps counts as inside your web (Logen 5d1ce4cb #6).
/// 2. **Name match:** exact > starts with > a word starts with > contains >
///    about only, on the display name, name and NIP-05, case and accents
///    folded.
/// 3. **Trust score** from the rank copy, high first.
/// 4. Shorter name, then pubkey, so the order holds while results stream in.
///
/// Blocked people are always dropped. No follower or engagement counts: they
/// are cheap to fake.
enum PeopleSearchRank {

    /// Who is how close to you.
    struct Circle {
        var own: Set<String>
        var follows: Set<String>
        /// Your web: follows of follows and the relay's WoT graph.
        var web: Set<String>
        /// The Haven's rank copy: hops 2+ and trust scores. nil without a Haven.
        var copy: TrustRankCopy?
        /// The people in the thread being replied to; only mentions set it.
        var thread: Set<String> = []

        init(own: Set<String>, follows: Set<String>, web: Set<String>,
             copy: TrustRankCopy? = nil, thread: Set<String> = []) {
            self.own = Set(own.map { $0.lowercased() })
            self.follows = follows
            self.web = web
            self.copy = copy
            self.thread = thread
        }

        func score(_ pubkey: String) -> Double { copy?[pubkey]?.score ?? 0 }
    }

    enum Tier {
        static let thread = -1
        static let you = 0
        static let follow = 1
        static let web = 2
        static let further = 3
        static let outside = 4
    }

    /// Someone a box found: their key and what they go by.
    struct Person: Equatable {
        let pubkey: String
        var displayName: String?
        var name: String?
        var nip05: String?
        var about: String?

        init(pubkey: String, displayName: String? = nil, name: String? = nil,
             nip05: String? = nil, about: String? = nil) {
            self.pubkey = pubkey
            self.displayName = displayName
            self.name = name
            self.nip05 = nip05
            self.about = about
        }

        /// The names a match is judged on; NIP-05 also by its part before the
        /// `@` (none for `_@`, which stands for the domain).
        var names: [String] {
            var out = [displayName, name].compactMap { $0 }.filter { !$0.isEmpty }
            if let nip05, !nip05.isEmpty {
                out.append(nip05)
                if let at = nip05.firstIndex(of: "@") {
                    let local = String(nip05[..<at])
                    if !local.isEmpty, local != "_" { out.append(local) }
                }
            }
            return out
        }
    }

    /// A cached profile as the ranker sees it.
    static func person(_ profile: FeedProfile) -> Person {
        Person(pubkey: profile.pubkey, displayName: profile.displayName, name: profile.name,
               nip05: profile.nip05, about: profile.about)
    }

    static func tier(_ pubkey: String, in circle: Circle) -> Int {
        let key = pubkey.lowercased()
        if circle.thread.contains(pubkey) || circle.thread.contains(key) { return Tier.thread }
        if circle.own.contains(key) { return Tier.you }
        if circle.follows.contains(pubkey) || circle.follows.contains(key) { return Tier.follow }
        if circle.web.contains(pubkey) || circle.web.contains(key) { return Tier.web }
        if let hop = circle.copy?[key]?.hop {
            return hop <= 2 ? Tier.web : Tier.further
        }
        return Tier.outside
    }

    /// Inside your web: you, follows, your web and people 3+ steps away.
    /// The rest folds under "N from outside your web" — even an exact name
    /// (Logen 5d1ce4cb #1).
    static func isInside(_ pubkey: String, in circle: Circle) -> Bool {
        tier(pubkey, in: circle) < Tier.outside
    }

    // MARK: Name match

    enum Match {
        static let exact = 0
        static let prefix = 1
        static let wordPrefix = 2
        static let contains = 3
        static let aboutOnly = 4
        /// A source matched on something we cannot see (a search relay's
        /// own index); kept last when the box keeps every answer.
        static let unseen = 5
    }

    /// Case-, accent- and width-folded, trimmed. "Zoë" and "zoe" are the same.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A name folded once, with its words. Boxes re-rank every cached
    /// profile on each keystroke and while relay answers stream in, and
    /// `String.folding` is the slow part (Tron, #2681: 114-174 ms a pass on
    /// 20k profiles), so each raw name is folded once per run.
    /// The query as `match` compares it: folded UTF-8, precomposed.
    static func queryBytes(_ folded: String) -> [UInt8] {
        Array(folded.precomposedStringWithCanonicalMapping.utf8)
    }

    /// One person's names and about, folded, packed into two arrays so the
    /// memo stays small (Tron, #2697: an array per name and per word cost
    /// ~1.6 KB a person). Matching runs on the bytes, which skips the
    /// per-Character work of String's `hasPrefix`/`contains`.
    struct Folded {
        /// Every name's folded UTF-8, then the about's.
        let bytes: [UInt8]
        /// Per name: start, end, word count, then each word's start and end,
        /// all byte offsets into `bytes`.
        let spans: [Int32]
        /// Where the about starts in `bytes`; -1 without one.
        let aboutStart: Int32

        init(names: [String], about: String?) {
            var bytes: [UInt8] = [], spans: [Int32] = []
            for raw in names {
                let text = PeopleSearchRank.fold(raw).precomposedStringWithCanonicalMapping
                let utf8 = text.utf8
                let start = Int32(bytes.count)
                bytes.append(contentsOf: utf8)
                spans.append(start)
                spans.append(Int32(bytes.count))
                let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                spans.append(Int32(words.count))
                for word in words {
                    let offset = start + Int32(utf8.distance(from: utf8.startIndex, to: word.utf8.startIndex))
                    spans.append(offset)
                    spans.append(offset + Int32(word.utf8.count))
                }
            }
            if let about, !about.isEmpty {
                aboutStart = Int32(bytes.count)
                bytes.append(contentsOf: PeopleSearchRank.queryBytes(PeopleSearchRank.fold(about)))
            } else {
                aboutStart = -1
            }
            // Exact-size copies: the built arrays carry growth slack.
            self.bytes = Self.exact(bytes)
            self.spans = Self.exact(spans)
        }

        private static func exact<T>(_ array: [T]) -> [T] {
            [T](unsafeUninitializedCapacity: array.count) { buffer, count in
                _ = buffer.initialize(from: array)
                count = array.count
            }
        }
    }

    /// A person's folded text and the raw fields it was folded from. Kept per
    /// pubkey and reused while those are the same (the same strings from the
    /// profile cache compare by storage, so the check is cheap; hashing them
    /// is not).
    private struct Entry {
        let displayName: String?
        let name: String?
        let nip05: String?
        let about: String?
        let folded: Folded

        func holds(_ person: Person) -> Bool {
            displayName == person.displayName && name == person.name
                && nip05 == person.nip05 && about == person.about
        }
    }

    private final class FoldMemo: @unchecked Sendable {
        private var people: [String: Entry] = [:]
        private let lock = NSLock()
        /// Past this many people the memo starts over, so it stays bounded.
        private let cap = 25_000

        func reset() {
            lock.lock(); defer { lock.unlock() }
            people.removeAll()
        }

        func folded(_ person: Person) -> Folded {
            lock.lock()
            if let hit = people[person.pubkey], hit.holds(person) {
                lock.unlock()
                return hit.folded
            }
            lock.unlock()
            let folded = Folded(names: person.names, about: person.about)
            lock.lock()
            if people.count >= cap { people.removeAll(keepingCapacity: true) }
            people[person.pubkey] = Entry(displayName: person.displayName, name: person.name,
                                          nip05: person.nip05, about: person.about, folded: folded)
            lock.unlock()
            return folded
        }
    }

    private static let memo = FoldMemo()

    /// Forgets every folded name: Leave Nostr and an account switch call it.
    static func resetMemo() { memo.reset() }

    /// How well `person` matches the folded query; nil for no match at all.
    static func match(_ folded: String, _ person: Person) -> Int? {
        match(bytes: queryBytes(folded), person)
    }

    /// `match` with the query already in bytes, for loops over many people.
    static func match(bytes query: [UInt8], _ person: Person) -> Int? {
        guard !query.isEmpty else { return nil }
        let folded = memo.folded(person)
        return folded.bytes.withUnsafeBufferPointer { text in
            query.withUnsafeBufferPointer { q in
                folded.spans.withUnsafeBufferPointer { spans in
                    var best: Int?
                    var i = 0
                    while i < spans.count {
                        let start = Int(spans[i]), end = Int(spans[i + 1]), words = Int(spans[i + 2])
                        let wordsAt = i + 3
                        i = wordsAt + 2 * words
                        let m: Int?
                        if end - start == q.count, hasPrefix(text, start, end, q) {
                            m = Match.exact
                        } else if hasPrefix(text, start, end, q) {
                            m = Match.prefix
                        } else if (0..<words).contains(where: {
                            hasPrefix(text, Int(spans[wordsAt + 2 * $0]), Int(spans[wordsAt + 2 * $0 + 1]), q)
                        }) {
                            m = Match.wordPrefix
                        } else if contains(text, start, end, q) {
                            m = Match.contains
                        } else {
                            m = nil
                        }
                        if let m, m < (best ?? Int.max) { best = m }
                        if best == Match.exact { break }
                    }
                    if best == nil, folded.aboutStart >= 0,
                       contains(text, Int(folded.aboutStart), text.count, q) { best = Match.aboutOnly }
                    return best
                }
            }
        }
    }

    private static func hasPrefix(_ text: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int,
                                  _ prefix: UnsafeBufferPointer<UInt8>) -> Bool {
        end - start >= prefix.count && memcmp(text.baseAddress! + start, prefix.baseAddress!, prefix.count) == 0
    }

    private static func contains(_ text: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int,
                                 _ needle: UnsafeBufferPointer<UInt8>) -> Bool {
        let n = needle.count, last = end - n
        guard n > 0, last >= start else { return false }
        let first = needle[0]
        var i = start
        while i <= last {
            if text[i] == first, memcmp(text.baseAddress! + i, needle.baseAddress!, n) == 0 { return true }
            i += 1
        }
        return false
    }

    /// The shortest name, for the tie-break; people with no name sort after.
    private static func length(_ person: Person) -> Int {
        person.names.map(\.count).min() ?? Int.max
    }

    /// Whether every word of `query` is in this person's name, display name
    /// or name@site, in any order, or it is the start of their key. False
    /// for someone only their bio (or a search relay's own index) matched.
    static func nameMatches(_ query: String, _ person: Person) -> Bool {
        let folded = fold(query)
        guard !folded.isEmpty else { return false }
        if let m = match(folded, person), m < Match.aboutOnly { return true }
        if folded.count >= 8, person.pubkey.lowercased().hasPrefix(folded) { return true }
        let words = folded.split(whereSeparator: \.isWhitespace).map { queryBytes(String($0)) }
        guard words.count > 1 else { return false }
        let held = memo.folded(person)
        return held.bytes.withUnsafeBufferPointer { text in
            words.allSatisfy { word in
                word.withUnsafeBufferPointer { needle in
                    var i = 0
                    while i < held.spans.count {
                        if contains(text, Int(held.spans[i]), Int(held.spans[i + 1]), needle) { return true }
                        i += 3 + 2 * Int(held.spans[i + 2])
                    }
                    return false
                }
            }
        }
    }

    /// `items` split into people found by name and the rest, whom a page
    /// lists below its notes (Logen 2026-12-25). Order holds on both sides.
    static func byName<T>(_ items: [T], query: String, person: (T) -> Person) -> (named: [T], others: [T]) {
        var named: [T] = [], others: [T] = []
        for item in items {
            if nameMatches(query, person(item)) { named.append(item) } else { others.append(item) }
        }
        return (named, others)
    }

    // MARK: Ranking

    /// `items` in rank order, blocked people dropped, each pubkey once.
    /// - keepUnmatched: keep people the query does not match in any field
    ///   we hold (a search relay matched them on its own index), last in
    ///   their tier. Boxes that match locally leave it off and drop them.
    static func rank<T>(_ items: [T], query: String, circle: Circle,
                        blocked: Set<String> = [], keepUnmatched: Bool = false,
                        limit: Int? = nil, person: (T) -> Person) -> [T] {
        let folded = queryBytes(fold(query))
        var seen = Set<String>()
        var keyed: [(item: T, tier: Int, match: Int, score: Double, length: Int, key: String)] = []
        for item in items {
            let p = person(item)
            let key = p.pubkey.lowercased()
            guard !blocked.contains(p.pubkey), !blocked.contains(key), seen.insert(key).inserted else { continue }
            let found = match(bytes: folded, p)
            guard found != nil || keepUnmatched else { continue }
            keyed.append((item, tier(p.pubkey, in: circle), found ?? Match.unseen,
                          circle.score(key), length(p), key))
        }
        keyed.sort { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            if a.match != b.match { return a.match < b.match }
            if a.score != b.score { return a.score > b.score }
            if a.length != b.length { return a.length < b.length }
            return a.key < b.key
        }
        let ranked = keyed.map(\.item)
        return limit.map { Array(ranked.prefix($0)) } ?? ranked
    }

    /// Ranked, then split by your web: inside first, the rest for the fold.
    /// Order holds on both sides.
    static func split<T>(_ items: [T], query: String, circle: Circle,
                         blocked: Set<String> = [], keepUnmatched: Bool = false,
                         person: (T) -> Person) -> (inside: [T], outside: [T]) {
        var inside: [T] = [], outside: [T] = []
        for item in rank(items, query: query, circle: circle, blocked: blocked,
                         keepUnmatched: keepUnmatched, person: person) {
            if isInside(person(item).pubkey, in: circle) { inside.append(item) } else { outside.append(item) }
        }
        return (inside, outside)
    }

    /// The fold may open by itself when the only exact name match is in it
    /// (Logen 5d1ce4cb #1): it is who you were looking for.
    static func outsideHoldsTheOnlyExactMatch<T>(inside: [T], outside: [T], query: String,
                                                 person: (T) -> Person) -> Bool {
        let folded = fold(query)
        return !inside.contains(where: { match(folded, person($0)) == Match.exact })
            && outside.contains(where: { match(folded, person($0)) == Match.exact })
    }
}
