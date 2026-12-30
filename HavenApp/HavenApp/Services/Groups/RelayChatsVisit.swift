import Foundation

/// Stand-in until the new Messages is merged: take that branch's file over
/// this one. Opens Messages on its groups.
@MainActor
enum RelayChatsVisit {
    static func open(relay: String) {
        UserDefaults.standard.set("groups", forKey: "messages.tab")
        #if os(iOS)
        NotificationCenter.default.post(name: .havenOpenDMInbox, object: nil)
        #else
        MacWindow.show(tab: .messages)
        #endif
    }
}
