import Foundation

/// Opens one group relay's chats in Messages, from anywhere (the Groups
/// feed's Chats button). `relay` is a `GroupRef.relayURL`.
@MainActor
enum RelayChatsVisit {
    static func open(relay: String) {
        GroupPreviewInbox.shared.shown = nil
        // Once a sheet is on its way down, so the push lands on the inbox.
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .havenOpenDMInbox, object: nil)
            DMInboxRoute.shared.open(.relay(relay))
        }
    }
}
