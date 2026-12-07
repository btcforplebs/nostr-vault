import SwiftUI

/// Group info's "Notifications" row: this group's setting on this device
/// (`GroupMuteStore`), picked from the same five choices as the row's
/// long-press. Android twin (to come): GroupInfoScreen.kt.
struct GroupNotificationsRow: View {
    let ref: GroupRef
    let account: String
    @ObservedObject private var store = GroupMuteStore.shared

    var body: some View {
        let current = store.current(ref, account: account)
        Section {
            Menu {
                GroupMuteMenuItems(ref: ref, account: account)
            } label: {
                HStack {
                    Label("Notifications", systemImage: GroupMuteRule.symbol(current, now: GroupMuteStore.now) ?? "bell")
                        .foregroundColor(.primary)
                    Spacer()
                    Text(GroupMuteStore.summary(current))
                        .foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .menuIndicator(.hidden)
            #endif
            .accessibilityIdentifier("group.info.notifications")
        } footer: {
            Text("Only on this device.")
        }
    }
}
