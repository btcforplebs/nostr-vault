import Foundation

// MARK: - Local Snapshots (Automatic Backup)

/// A point-in-time capture of the user's contact list, saved locally.
struct FollowingSnapshot: Codable, Identifiable {
    let id: UUID
    let capturedAt: Date
    let pubkeys: [String]
    let pTags: [[String]]
    let contactListContent: String
    /// `created_at` of the kind-3 event this snapshot represents. Optional so
    /// legacy snapshots (written before this field existed) still decode rather
    /// than wiping the durable backup. Used to refuse older relay copies that
    /// would clobber a newer local edit.
    var contactListCreatedAt: Int64?
    var followCount: Int { pubkeys.count }
}

/// Container for all snapshots belonging to one account.
struct FollowingSnapshotStore: Codable {
    var snapshots: [FollowingSnapshot]
    static let maxSnapshots = 50
}
