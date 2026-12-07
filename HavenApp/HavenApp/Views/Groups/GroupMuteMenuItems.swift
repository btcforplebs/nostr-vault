import SwiftUI

/// The five choices as menu buttons, for the row's long-press and Group info.
struct GroupMuteMenuItems: View {
    let ref: GroupRef
    let account: String
    @ObservedObject private var store = GroupMuteStore.shared

    var body: some View {
        let current = store.current(ref, account: account)
        ForEach(GroupMuteRule.Choice.allCases) { choice in
            Button { store.set(choice, for: ref, account: account) } label: {
                if Self.matches(choice, current) {
                    Label(choice.title, systemImage: "checkmark")
                } else {
                    Label(choice.title, systemImage: choice.symbol)
                }
            }
        }
    }

    /// The timed choices tick only while that kind of mute is on; either
    /// timed row picked again restarts the clock.
    private static func matches(_ choice: GroupMuteRule.Choice, _ setting: GroupMuteRule.Setting) -> Bool {
        switch (choice, setting) {
        case (.on, .on), (.mentionsOnly, .mentionsOnly), (.forever, .forever): return true
        default: return false
        }
    }
}
