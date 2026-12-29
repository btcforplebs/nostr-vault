import Foundation

/// The relays a note is meant for, when it was started from the Relays feed
/// ("Posting only to…"), carried by its draft. Without it a draft of such a
/// note came back as an ordinary one and went to every relay.
enum DraftRelays {
    /// Among the draft's inner tags, which are sealed with its text
    /// (`DraftEnvelope`); never on the note itself.
    static let tagName = "nv-only-relays"

    static func tags(_ relays: [String]?) -> [[String]] {
        relays.map { [[tagName] + $0] } ?? []
    }

    /// nil: an ordinary draft. Empty: started with no relay picked, which is
    /// still never "everywhere" (`PostRoute`).
    static func read(_ tags: [[String]]) -> [String]? {
        tags.first { $0.first == tagName }.map { Array($0.dropFirst()) }
    }

    /// The newer of two copies wins, but a copy saved by an app that doesn't
    /// know about this never widens who the note is for.
    static func merged(newer: [String]?, older: [String]?) -> [String]? { newer ?? older }

    /// What a composer posts to: the loaded draft's relays, else its own. An
    /// ordinary draft picked in a Relays-feed composer stays on that
    /// composer's relays, as the line under the editor says.
    static func effective(draft: [String]?, composer: [String]?) -> [String]? { draft ?? composer }
}
