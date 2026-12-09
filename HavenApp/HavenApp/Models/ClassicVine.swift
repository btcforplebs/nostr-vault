import Foundation

/// A classic vine: an original 2013–17 Vine that diVine re-published from its
/// archive as a NIP-71 short video (kind 34236).
///
/// diVine marks them `["l", "vine-archive", "archive.divine.video"]` and
/// `["platform", "vine"]`, keeps the original post date as `created_at`, and
/// carries the Vine's own `title`, `author` (the Vine user name), `loops`,
/// `vine_id` and `r` (the vine.co link).
///
/// relay.divine.video cannot filter on `#l`: asking for it hangs the query
/// until the relay closes it ("could not complete query"). Every archived
/// vine is dated before 2018, so the page asks for `until` 2018-01-01 instead
/// (measured 100 of 100 archive vines) and checks the tags here as well.
/// NIP-50 `search` alone returns new diVines; with the same `until` it
/// returns only vines.
///
/// The archive also holds `["l", "user-submitted"]` uploads: phone files
/// people sent in (no `loops`, no `vine_id`), the newest 63 of the first 200
/// browse events, many of them 3GP/H.263 that AVPlayer cannot play although
/// imeta says video/mp4. Classic shows the real Vine posts only.
/// Same rules on Android and web.
struct ClassicVine: Equatable {
    static let relay = "wss://relay.divine.video"
    static let kind = 34236
    static let label = "vine-archive"
    /// 2018-01-01 UTC. Vine closed in January 2017; diVine's own videos are newer.
    static let archiveEnd: Int64 = 1_514_764_800
    /// A NIP-50 search took 5–15 s to its first event (measured 2026-12-09),
    /// so it gets longer than the 10 s a browse page waits.
    static let searchTimeout: TimeInterval = 30

    let title: String?
    /// The Vine user name, not the Nostr profile that published the archive.
    let author: String?
    let loops: Int?
    /// Year it was first posted on Vine (UTC).
    let year: Int
    let vineId: String?
    let vineURL: URL?

    static let userSubmittedLabel = "user-submitted"

    /// Tagged as an archived vine by either marker.
    static func isClassic(tags: [[String]]) -> Bool {
        tags.contains { tag in
            guard tag.count >= 2 else { return false }
            return (tag[0] == "l" && tag[1] == label) || (tag[0] == "platform" && tag[1].lowercased() == "vine")
        }
    }

    /// What the Classic page shows: an archived vine that is not a
    /// user-submitted upload.
    static func belongsOnClassicPage(tags: [[String]]) -> Bool {
        isClassic(tags: tags)
            && !tags.contains { $0.count >= 2 && $0[0] == "l" && $0[1] == userSubmittedLabel }
    }

    init?(tags: [[String]], createdAt: Int64) {
        guard Self.isClassic(tags: tags) else { return nil }
        func value(_ name: String) -> String? {
            let raw = tags.first { $0.count >= 2 && $0[0] == name }?[1]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (raw?.isEmpty ?? true) ? nil : raw
        }
        title = value("title")
        author = value("author")
        loops = value("loops").flatMap { Int($0.replacingOccurrences(of: ",", with: "")) }
        vineId = value("vine_id")
        vineURL = tags
            .filter { $0.count >= 2 && $0[0] == "r" }
            .compactMap { URL(string: $0[1]) }
            .first { $0.host?.lowercased().hasSuffix("vine.co") == true }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        year = calendar.component(.year, from: Date(timeIntervalSince1970: TimeInterval(createdAt)))
    }

    /// `1234567` → "1.2M loops", `1` → "1 loop".
    static func loopsText(_ loops: Int) -> String {
        let number: String
        switch loops {
        case 1_000_000_000...: number = compact(Double(loops) / 1_000_000_000) + "B"
        case 1_000_000...: number = compact(Double(loops) / 1_000_000) + "M"
        case 10_000...: number = compact(Double(loops) / 1_000) + "K"
        default: number = String(loops)
        }
        return number + (loops == 1 ? " loop" : " loops")
    }

    private static func compact(_ value: Double) -> String {
        let rounded = (value * 10).rounded(.down) / 10
        return rounded == rounded.rounded(.down) || rounded >= 100
            ? String(Int(rounded)) : String(format: "%.1f", rounded)
    }

    /// The one line under the title: "@author · 1.2M loops · 2014".
    var byline: String {
        var parts: [String] = []
        if let author { parts.append(author) }
        if let loops { parts.append(Self.loopsText(loops)) }
        parts.append(String(year))
        return parts.joined(separator: " · ")
    }

    /// The archive copies the Vine's text into both `title` and the note,
    /// sometimes cut short with "…", so the caption usually says the title
    /// again. True when one is the start of the other.
    func repeatsTitle(_ caption: String) -> Bool {
        guard let title else { return false }
        func clean(_ text: String) -> String {
            var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            while text.hasSuffix("…") || text.hasSuffix(".") { text.removeLast() }
            return text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let a = clean(caption), b = clean(title)
        guard !a.isEmpty, !b.isEmpty else { return a == b }
        return a.hasPrefix(b) || b.hasPrefix(a)
    }

    /// REQ filter for the Classic page; with `search` it is a NIP-50 search.
    /// No `#l` (see above): `until` keeps it to the archive years.
    static func filter(search: String?, until: Int64?, limit: Int = 100) -> [String: Any] {
        var filter: [String: Any] = [
            "kinds": [kind],
            "until": min(until ?? archiveEnd, archiveEnd),
            "limit": limit,
        ]
        if let query = normalizedQuery(search) { filter["search"] = query }
        return filter
    }

    /// Trimmed search text, or nil when there is nothing to search for.
    static func normalizedQuery(_ text: String?) -> String? {
        let query = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return query.isEmpty ? nil : query
    }
}
