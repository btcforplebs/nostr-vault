import Foundation

/// What was typed in a profile save no relay took, for the next Edit Profile.
struct ProfileDraft: Equatable {
    /// The fields the person changed; nil when nothing is unsaved.
    private(set) var unsaved: [String: String]?
    /// Counts saves. A refusal only counts for the newest one: an older one's
    /// would put back an older profile.
    private(set) var saves = 0

    /// A save was signed and sent: it holds what the form showed, so an older
    /// draft has nothing left to add.
    mutating func saved() {
        saves += 1
        unsaved = nil
    }

    /// The person chose Discard: the next Edit Profile opens with the profile.
    mutating func discarded() { unsaved = nil }

    /// Every relay refused save number `save`. `shown`: the profile's fields
    /// before it; only what differs from them is kept, so the draft never
    /// brings back a field changed somewhere else since. False when a newer
    /// save replaced it.
    mutating func refused(save: Int, shown: [String: String], edited: [String: String]) -> Bool {
        guard save == saves else { return false }
        unsaved = edited.filter { key, value in value != shown[key] ?? "" }
        return true
    }
}
