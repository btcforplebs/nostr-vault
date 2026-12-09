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

    /// A timed mute ticks "Mute for 1 hour" while an hour or less is left,
    /// otherwise "Mute for 8 hours", as on web and Android. Either timed row
    /// picked again restarts the clock.
    private static func matches(_ choice: GroupMuteRule.Choice, _ setting: GroupMuteRule.Setting) -> Bool {
        let now = Int(Date().timeIntervalSince1970)
        switch (choice, GroupMuteRule.effective(setting, now: now)) {
        case (.on, .on), (.mentionsOnly, .mentionsOnly), (.forever, .forever): return true
        case (.hour, .until(let end)): return end - now <= 3600
        case (.eightHours, .until(let end)): return end - now > 3600
        default: return false
        }
    }
}
