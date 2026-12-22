import Foundation

/// Save for later: a shared web link as a NIP-51 bookmark (kind 10003, `r`
/// tag), public in the tags or private in the content (a JSON array of tags,
/// NIP-44 encrypted to the account itself). Pure and fixture-tested; Android's
/// BookmarkShareTags.kt does the same. It only edits the list the Bookmarks
/// store fetched (BookmarkShareHandler.save): every other tag, and every
/// other private entry, goes back as it was.
enum BookmarkShareTags {
    static let kind = 10003

    enum Change: Equatable {
        /// Already on the list: nothing to sign.
        case alreadyPublic
        case alreadyPrivate
        /// The new public tags, or the new private tags (to encrypt).
        case publicTags([[String]])
        case privateTags([[String]])
    }

    /// The link a share saves: the page's http(s) address, trimmed; nil when
    /// the share named none.
    static func url(_ raw: String?) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        let lower = s.lowercased()
        guard (lower.hasPrefix("https://") || lower.hasPrefix("http://")) && s.count > 8 else { return nil }
        return s
    }

    static func has(_ tags: [[String]], _ url: String) -> Bool {
        tags.contains { $0.count >= 2 && $0[0] == "r" && $0[1].trimmingCharacters(in: .whitespacesAndNewlines) == url }
    }

    /// Adds `url` publicly or privately. A link already saved either way is
    /// left alone: saving it publicly would show a private bookmark to everyone.
    static func adding(_ url: String, publicTags: [[String]], privateTags: [[String]], privately: Bool) -> Change {
        if has(privateTags, url) { return .alreadyPrivate }
        if has(publicTags, url) { return .alreadyPublic }
        return privately ? .privateTags(privateTags + [["r", url]]) : .publicTags(publicTags + [["r", url]])
    }

    /// The private part's tags: nil when it isn't a JSON array of string
    /// arrays, so a part this device can't read is never written over.
    /// Blank is nil too, not "no entries" (that is "[]"): a signer can answer
    /// with nothing, and taking that for an empty list would write over every
    /// private entry.
    static func privateTags(plaintext: String) -> [[String]]? {
        if plaintext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        guard let data = plaintext.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return nil }
        var out: [[String]] = []
        for entry in array {
            guard let tag = entry as? [Any] else { return nil }
            let strings = tag.compactMap { $0 as? String }
            guard strings.count == tag.count else { return nil }
            out.append(strings)
        }
        return out
    }

    /// The private part of `content`: [] when there is none, nil when it can't
    /// be opened. `decrypt` takes the text and whether it is NIP-04.
    static func openPrivate(_ content: String, decrypt: (String, Bool) async throws -> String) async -> [[String]]? {
        guard !content.isEmpty else { return [] }
        guard let plain = try? await decrypt(content, content.contains("?iv=")) else { return nil }
        return privateTags(plaintext: plain)
    }

    enum Saved: Equatable {
        case list(tags: [[String]], content: String)
        case alreadyPublic
        case alreadyPrivate
        /// The private part couldn't be opened.
        case cannotOpen
        /// The new private part couldn't be encrypted.
        case cannotSeal
    }

    /// `url` added to the newest list's `tags` and encrypted `content`.
    /// Anything but `.list` means nothing may be published. `decrypt` and
    /// `encrypt` take the text and whether it is NIP-04.
    static func saving(_ url: String, tags: [[String]], content: String, privately: Bool,
                       decrypt: (String, Bool) async throws -> String,
                       encrypt: (String, Bool) async throws -> String) async -> Saved {
        guard let held = await openPrivate(content, decrypt: decrypt) else { return .cannotOpen }
        switch adding(url, publicTags: tags, privateTags: held, privately: privately) {
        case .alreadyPublic: return .alreadyPublic
        case .alreadyPrivate: return .alreadyPrivate
        case .publicTags(let next): return .list(tags: next, content: content)
        case .privateTags(let next):
            // To self, in the scheme the part already uses (NIP-44 for a new one), as the mute list path.
            // A blank answer is no ciphertext: publishing it would drop the private part.
            guard let sealed = try? await encrypt(json(next), sealsAsNip04(existingContent: content)),
                  !sealed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .cannotSeal }
            return .list(tags: tags, content: sealed)
        }
    }

    /// Whether a private part is sealed again with NIP-04: when the list's
    /// part already is (an `?iv=` in it), as the mute list path keeps it, so
    /// an app that only reads NIP-04 still sees it. Otherwise NIP-44.
    static func sealsAsNip04(existingContent: String) -> Bool { existingContent.contains("?iv=") }

    static func json(_ tags: [[String]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: tags, options: [.withoutEscapingSlashes]) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}
