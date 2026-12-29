import Foundation

/// Global search's instant pass: what this device already holds in memory
/// (the profile cache and the feed's notes), matched on every keystroke,
/// before the 300 ms pause and the sockets. The streamed answer from the
/// device's store, the Mac relay and the search relays then merges over it.
///
/// Pure and generic so it runs off the main thread and tests without the app.
/// Matching is Global search's own: every term, in any field
/// (`SearchTermMatcher`, as `LocalSearchMatcher(allTermsOf:)`).
enum SearchInstantLocal {
    /// Most notes the instant pass hands over; the streamed answer has the same cap.
    static let maxNotes = 200
    /// Most profiles the app keeps from the instant pass, after ranking them
    /// off the main thread.
    static let maxProfiles = 200

    /// The cached profiles and notes that match. Profiles come back in pubkey
    /// order so the list is stable while typing (the ranker re-orders them);
    /// notes newest first. `isCancelled` is polled so a superseded keystroke
    /// stops early.
    static func match<N, P>(matcher: SearchTermMatcher,
                            profiles: [String: P],
                            notes: [N],
                            profileFields: (P) -> [String?],
                            noteContent: (N) -> String,
                            noteTags: (N) -> [[String]],
                            createdAt: (N) -> Date,
                            maxNotes: Int = SearchInstantLocal.maxNotes,
                            isCancelled: () -> Bool = { false }) -> (profiles: [P], notes: [N]) {
        var foundProfiles: [(key: String, value: P)] = []
        var checked = 0
        for (pubkey, profile) in profiles {
            checked += 1
            if checked % 512 == 0, isCancelled() { return ([], []) }
            if matcher.matches(fields: profileFields(profile) + [pubkey]) {
                foundProfiles.append((pubkey, profile))
            }
        }
        foundProfiles.sort { $0.key < $1.key }

        var foundNotes: [N] = []
        for (i, note) in notes.enumerated() {
            if i % 512 == 511, isCancelled() { return ([], []) }
            if matcher.matchesNote(content: noteContent(note), tags: noteTags(note)) {
                foundNotes.append(note)
            }
        }
        foundNotes.sort { createdAt($0) > createdAt($1) }
        return (foundProfiles.map(\.value), Array(foundNotes.prefix(maxNotes)))
    }

    /// `primary` in its own order, then the items of `extra` it does not
    /// already hold. The streamed answer is primary: its profiles may be
    /// newer kind 0s than the cache's.
    static func union<T>(_ primary: [T], _ extra: [T], key: (T) -> String) -> [T] {
        guard !extra.isEmpty else { return primary }
        var seen = Set(primary.map(key))
        var out = primary
        for item in extra where seen.insert(key(item)).inserted {
            out.append(item)
        }
        return out
    }
}
