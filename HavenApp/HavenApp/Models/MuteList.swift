import Foundation

/// What a NIP-51 kind 10000 mute list hides beyond the public `p` tags, which
/// stay in `blockedNpubsPerAccount` (this device publishes those). Other
/// clients also write muted words (`word`), hashtags (`t`) and threads (`e`),
/// and they can put any entry in the private part: the content, a JSON array
/// of tags encrypted to the user's own key (NIP-44, or NIP-04 from older
/// clients, told apart by its "?iv=").
///
/// `privatePubkeys` are kept apart from the public blocks so that a block or
/// unblock made here, which republishes the `p` tags, never makes a private
/// block public. The same rules as the web app (web-vault/src/net/blocks.js).
struct MuteList: Equatable, Codable {
    var privatePubkeys: Set<String> = []
    /// Lowercased; a note whose text has one as a whole word is hidden
    /// (`MutedWordMatch`).
    var words: [String] = []
    /// The words in the public tags, and in the encrypted part (Settings ›
    /// Muted words shows which). A word in both counts as public.
    var publicWords: Set<String> = []
    var privateWords: Set<String> = []
    /// Lowercased, without the "#".
    var hashtags: Set<String> = []
    /// Event ids: the note itself, and every reply under it.
    var threads: Set<String> = []
    /// The hashtags and threads in the encrypted part.
    var privateHashtags: Set<String> = []
    var privateThreads: Set<String> = []
    /// Why the private part was not read, or "" when it was (or there is none).
    var privateNote: String = ""

    static let empty = MuteList()

    var hidesNotes: Bool { !words.isEmpty || !hashtags.isEmpty || !threads.isEmpty }

    /// Words, hashtags and threads from public and private tags; people from
    /// the private tags only.
    init(publicTags: [[String]] = [], privateTags: [[String]] = [], privateNote: String = "") {
        let all = publicTags + privateTags
        func values(_ name: String, in all: [[String]]) -> [String] {
            var seen = Set<String>(), out: [String] = []
            for tag in all where tag.count >= 2 && tag[0] == name {
                let value = tag[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !value.isEmpty, seen.insert(value).inserted { out.append(value) }
            }
            return out
        }
        words = values("word", in: all)
        func wordSet(_ tags: [[String]]) -> Set<String> {
            Set(tags.compactMap { tag in
                guard tag.count >= 2, tag[0] == "word" else { return nil }
                let value = tag[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return value.isEmpty ? nil : value
            })
        }
        publicWords = wordSet(publicTags)
        privateWords = wordSet(privateTags)
        func hashtagSet(_ tags: [[String]]) -> Set<String> {
            Set(values("t", in: tags).map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 })
        }
        func threadSet(_ tags: [[String]]) -> Set<String> { Set(values("e", in: tags).filter(Self.isHex64)) }
        hashtags = hashtagSet(all)
        threads = threadSet(all)
        privateHashtags = hashtagSet(privateTags)
        privateThreads = threadSet(privateTags)
        privatePubkeys = Set(privateTags.compactMap { tag -> String? in
            guard tag.count >= 2, tag[0] == "p" else { return nil }
            let key = tag[1].lowercased()
            return Self.isHex64(key) ? key : nil
        })
        self.privateNote = privateNote
    }

    /// Whether a note is hidden by a muted word, hashtag or thread. People are
    /// checked by the block list the screens already use.
    func hides(id: String, content: String, tags: [[String]], parentId: String? = nil) -> Bool {
        guard hidesNotes else { return false }
        if hidesBeyondWords(id: id, tags: tags, parentId: parentId) { return true }
        if !words.isEmpty, MutedWordMemo.shared.containsAny(content, words: words, id: id) { return true }
        return false
    }

    /// Whether a muted thread or hashtag hides the note, leaving muted words
    /// aside. A note hidden by words alone can be shown on a tap
    /// (`MutedWordRows`); one hidden by a thread or hashtag cannot.
    func hidesBeyondWords(id: String, tags: [[String]], parentId: String? = nil) -> Bool {
        if !threads.isEmpty {
            if threads.contains(id.lowercased()) { return true }
            if let parentId, threads.contains(parentId.lowercased()) { return true }
            // NIP-10: the root (marked, or the first positional e tag) and the
            // reply target. Mention-marked e tags are quotes, not the thread.
            let refs = tags.filter { $0.count >= 2 && $0[0] == "e" && ($0.count < 4 || $0[3] != "mention") }
            if refs.contains(where: { threads.contains($0[1].lowercased()) }) { return true }
        }
        if !hashtags.isEmpty, tags.contains(where: { tag in
            guard tag.count >= 2, tag[0] == "t" else { return false }
            let value = tag[1].lowercased()
            return hashtags.contains(value.hasPrefix("#") ? String(value.dropFirst()) : value)
        }) { return true }
        return false
    }

    /// What applies while a new list's private part is still being opened
    /// (a remote signer can take up to its 90 s timeout): the new public part
    /// at once, plus everything the previous list hid privately, so a public
    /// word added on another device hides posts now and no private entry
    /// lapses in between. A brief over-hide at most; the opened list replaces it.
    static func publicFirst(publicTags: [[String]], previous: MuteList) -> MuteList {
        var list = MuteList(publicTags: publicTags)
        for word in previous.privateWords where !list.words.contains(word) { list.words.append(word) }
        list.privateWords = previous.privateWords.subtracting(list.publicWords)
        list.hashtags.formUnion(previous.hashtags)
        list.threads.formUnion(previous.threads)
        list.privateHashtags = previous.privateHashtags
        list.privateThreads = previous.privateThreads
        list.privatePubkeys = previous.privatePubkeys
        list.privateNote = previous.privateNote
        return list
    }

    /// This list as read, after `previous`. When the private part couldn't be
    /// opened, the people, words, hashtags and threads known to be private
    /// stay: a signer that is off doesn't unblock or show anything.
    func keepingPrivate(of previous: MuteList) -> MuteList {
        guard !privateNote.isEmpty else { return self }
        var list = self
        list.privatePubkeys = previous.privatePubkeys
        list.hashtags.formUnion(previous.privateHashtags)
        list.threads.formUnion(previous.privateThreads)
        list.privateHashtags = previous.privateHashtags
        list.privateThreads = previous.privateThreads
        for word in previous.privateWords.sorted() where !list.words.contains(word) { list.words.append(word) }
        list.privateWords = previous.privateWords.subtracting(list.publicWords)
        return list
    }

    /// Whether the own list is asked for again when the app comes back to the
    /// foreground: at most once per `interval`, so flicking between apps
    /// doesn't ask the relays every time. A word added on another device
    /// reached this one only at the next launch before.
    static func foregroundRefreshIsDue(lastAsked: Date?, now: Date, interval: TimeInterval = 300) -> Bool {
        guard let lastAsked else { return true }
        return now.timeIntervalSince(lastAsked) >= interval
    }

    // MARK: - Reading a kind 10000

    static func isNip04(_ ciphertext: String) -> Bool { ciphertext.contains("?iv=") }

    static func isHex64(_ s: String) -> Bool {
        s.count == 64 && s.allSatisfy { $0.isHexDigit }
    }

    enum PrivateError: LocalizedError {
        case notAList
        var errorDescription: String? { "the private part isn't a list" }
    }

    /// The decrypted private part: a JSON array of string arrays.
    static func privateTags(fromJSON plaintext: String) throws -> [[String]] {
        guard let data = plaintext.data(using: .utf8),
              let array = try JSONSerialization.jsonObject(with: data) as? [Any] else { throw PrivateError.notAList }
        return array.compactMap { ($0 as? [Any])?.compactMap { $0 as? String } }
    }

    /// The whole list from an event's tags and content. `decrypt44` and
    /// `decrypt04` open ciphertext encrypted to the user's own key; when the
    /// one needed throws, only the public part applies and `privateNote` says why.
    static func read(tags: [[String]], content: String,
                     decrypt44: (String) async throws -> String,
                     decrypt04: (String) async throws -> String) async -> MuteList {
        let ciphertext = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ciphertext.isEmpty else { return MuteList(publicTags: tags) }
        do {
            let plaintext = isNip04(ciphertext) ? try await decrypt04(ciphertext) : try await decrypt44(ciphertext)
            return MuteList(publicTags: tags, privateTags: try privateTags(fromJSON: plaintext))
        } catch {
            return MuteList(publicTags: tags, privateNote: error.localizedDescription)
        }
    }
}
