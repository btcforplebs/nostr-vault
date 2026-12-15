import SwiftUI

/// A group's name, about, admins and members (groups rebuild A3), the
/// admins' Voice room switch (group audio G3) and admin tools
/// (`GroupAdminSection`), and Leave. Android twin:
/// ui/screens/groups/GroupInfoScreen.kt.
struct GroupInfoView: View {
    let ref: GroupRef
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingLeave = false
    @State private var leaving = false
    @State private var leaveFailure: String?
    /// The admin's open sheet or confirm (GroupAdminSection), and why the last admin action failed.
    @State private var adminAction: GroupAdminAction?
    @State private var adminFailure: String?

    private var state: GroupService.GroupState? { groups.states[ref] }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    GroupPicture(url: state?.info?.pictureURL, size: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(groups.displayName(ref))
                            .font(.appSystem(size: 18, weight: .semibold))
                        Text(ref.canonicalId)
                            .font(.appSystem(size: 12).monospaced())
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                }
                if let about = state?.info?.about, !about.isEmpty {
                    Text(about).font(.appSystem(size: 14))
                }
                if state?.info?.isPrivate == true || state?.info?.isClosed == true {
                    Text([state?.info?.isPrivate == true ? "Private: only members can read it." : nil,
                          state?.info?.isClosed == true ? "Closed: people join with an invite code." : nil]
                        .compactMap { $0 }.joined(separator: " "))
                        .font(.appSystem(size: 13))
                        .foregroundColor(.secondary)
                }
            }

            GroupNotificationsRow(ref: ref, account: groups.account)

            GroupShareSection(ref: ref)

            GroupVoiceRoomSwitch(ref: ref)

            GroupAdminSection(ref: ref, action: $adminAction, failure: $adminFailure)

            GroupRelayMembersSection(ref: ref, action: $adminAction)

            Section("Admins") {
                people(state?.admins, hidden: "The relay doesn't show this group's admins.")
            }
            Section("Members") {
                people(state?.members, hidden: "Members hidden by the relay.")
            }

            Section {
                Button(role: .destructive) { confirmingLeave = true } label: {
                    if leaving { ProgressView() } else { Text("Leave group") }
                }
                .disabled(leaving || !groups.canSign)
                if let leaveFailure {
                    Text(leaveFailure).foregroundColor(.red).font(.appSystem(size: 13))
                    Button("Remove from this list anyway", role: .destructive) {
                        groups.forget(ref)
                        dismiss()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { groups.watchRelayMembers(ref) }
        .onDisappear { groups.endRelayMembers(ref) }
        .groupAdminPresenter(ref: ref, action: $adminAction, failure: $adminFailure) { dismiss() }
        .navigationTitle("Group info")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .confirmationDialog("Leave \(groups.displayName(ref))?", isPresented: $confirmingLeave, titleVisibility: .visible) {
            Button("Leave group", role: .destructive, action: leave)
        } message: {
            Text("The group's relay is told you left, and it leaves your list.")
        }
    }

    @ViewBuilder
    private func people(_ list: [GroupMember]?, hidden: String) -> some View {
        if let list, !list.isEmpty {
            ForEach(list) { member in
                HStack(spacing: 10) {
                    AvatarView(url: nostrService.profiles[member.pubkey]?.pictureURL, pubkey: member.pubkey, size: 28)
                        .clipShape(Circle())
                    Text(groups.memberName(member.pubkey, profiles: nostrService.profiles))
                        .lineLimit(1)
                    Spacer()
                    if !member.roles.isEmpty {
                        Text(member.roles.joined(separator: ", "))
                            .font(.appSystem(size: 12))
                            .foregroundColor(.secondary)
                    }
                }
                .onAppear { nostrService.fetchMissingProfiles(for: [member.pubkey]) }
                .groupMemberRemoval(ref: ref, member: member.pubkey, action: $adminAction)
            }
        } else if state?.metadataLoaded == true {
            Text(list == nil ? hidden : "None").foregroundColor(.secondary)
        } else {
            ProgressView()
        }
    }

    private func leave() {
        leaving = true
        leaveFailure = nil
        Task {
            let result = await groups.leave(ref)
            leaving = false
            if case .failed(let why) = result {
                leaveFailure = why
            } else {
                dismiss()
            }
        }
    }
}
