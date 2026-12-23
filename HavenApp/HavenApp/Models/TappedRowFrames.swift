import CoreGraphics

/// Where each row of the thread page is drawn, for the one that is tapped. A
/// plain class, so writing it redraws nothing.
final class TappedRowFrames {
    /// The rows as they are now. A row on its way out still writes here, from
    /// the layout it is leaving for, so nothing starts from these.
    private var live: [String: CGRect] = [:]
    /// The tapped rows as they were under the finger.
    private(set) var starts: [String: CGRect] = [:]
    /// The last row tapped.
    private(set) var tappedId: String?

    /// Call when a row is tapped, before anything changes.
    func tapped(_ noteId: String) {
        starts[noteId] = live[noteId]
        tappedId = noteId
    }

    /// The note comes back without a tap on its row: it starts from nowhere.
    func forget(_ noteId: String) {
        starts[noteId] = nil
        tappedId = nil
    }

    func write(_ frame: CGRect, of noteId: String) { live[noteId] = frame }
}
