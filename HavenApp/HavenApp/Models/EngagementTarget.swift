import Foundation

/// Which note a reaction, repost or zap receipt is for.
///
/// A relay answers `#e: [id]` with every event that names `id` in any `e`
/// tag, and the engine's thread answer carries the root's engagement along
/// with the opened note's. So an event from either must be checked before
/// it is counted on a note, or a reply shows its root's reactions.
enum EngagementTarget {
    /// The note `tags` point at for `kind`: for a reaction (7) the last `e`
    /// tag (NIP-25), for a repost (6) or zap receipt (9735) the first.
    static func noteId(kind: Int, tags: [[String]]) -> String? {
        let eTags = tags.filter { $0.count >= 2 && $0[0] == "e" }
        switch kind {
        case 7: return eTags.last?[1]
        case 6, 9735: return eTags.first?[1]
        default: return nil
        }
    }

    /// Whether this event counts on `noteId`.
    static func isFor(_ noteId: String, kind: Int, tags: [[String]]) -> Bool {
        self.noteId(kind: kind, tags: tags) == noteId
    }
}
