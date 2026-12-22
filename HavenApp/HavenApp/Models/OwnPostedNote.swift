import Foundation

/// A note you just posted joins your open profile at once, the way it joins
/// the feed, instead of after a refresh (meshign#33).
enum OwnPostedNote {
    /// Whether the note by `author` goes on the profile of `profilePubkey`:
    /// only that person's own, and only once.
    static func belongs<S: Sequence>(author: String, id: String, onProfileOf profilePubkey: String,
                                     have: S) -> Bool where S.Element == String {
        !profilePubkey.isEmpty && author.lowercased() == profilePubkey.lowercased() && !have.contains(id)
    }
}
