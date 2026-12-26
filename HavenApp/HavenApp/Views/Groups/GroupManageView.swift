import SwiftUI

/// Everything you can change about a group you're in, behind ⋯ on its page:
/// notifications, share, the admins' Voice room switch (group audio G3) and
/// tools (`GroupAdminSection`), who can invite, and Leave.
struct GroupManageView: View {
    let ref: GroupRef
    /// You left, or deleted it: the whole page closes.
    let onGone: () -> Void
    @ObservedObject private var groups = GroupService.shared
    @State private var confirmingLeave = false
    @State private var leaving = false
    @State private var leaveFailure: String?
    /// The admin's open sheet or confirm (GroupAdminSection), and why the last admin action failed.
    @State private var adminAction: GroupAdminAction?
    @State private var adminFailure: String?

    var body: some View {
        Form {
            GroupNotificationsRow(ref: ref, account: groups.account)

            GroupShareSection(ref: ref)

            GroupVoiceRoomSwitch(ref: ref)

            GroupAdminSection(ref: ref, action: $adminAction, failure: $adminFailure)

            GroupRelayMembersSection(ref: ref, action: $adminAction)

            Section {
                Button(role: .destructive) { confirmingLeave = true } label: {
                    if leaving { ProgressView() } else { Text("Leave group") }
                }
                .disabled(leaving || !groups.canSign)
                if let leaveFailure {
                    Text(leaveFailure).foregroundColor(.red).font(.appSystem(size: 13))
                    Button("Remove from this list anyway", role: .destructive) {
                        groups.forget(ref)
                        onGone()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            groups.startPreview(ref)
            groups.watchRelayMembers(ref)
        }
        .onDisappear {
            groups.endRelayMembers(ref)
            groups.endPreview(ref)
        }
        .groupAdminPresenter(ref: ref, action: $adminAction, failure: $adminFailure, onDeleted: onGone)
        .navigationTitle("Group settings")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .confirmationDialog("Leave \(groups.displayName(ref))?", isPresented: $confirmingLeave, titleVisibility: .visible) {
            Button("Leave group", role: .destructive, action: leave)
        } message: {
            Text("The group's relay is told you left, and it leaves your list.")
        }
    }

    private func leave() {
        leaving = true
        leaveFailure = nil
        Task {
            let result = await groups.leave(ref)
            leaving = false
            if case .failed(let why) = result { leaveFailure = why } else { onGone() }
        }
    }
}
