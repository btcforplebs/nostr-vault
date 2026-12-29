import SwiftUI

/// What an admin asked for in Group info that needs a sheet or a confirm.
enum GroupAdminAction: Identifiable, Equatable {
    case edit
    case invite(code: String)
    /// Invite a friend (any relay member): a relay invite for the link's `rc`.
    case friendInvite(RelayMembership.Invite)
    case removeMember(String)
    case deleteGroup

    var id: String {
        switch self {
        case .edit: return "edit"
        case .invite(let code): return "invite:" + code
        case .friendInvite(let invite): return "friend:" + invite.code
        case .removeMember(let pubkey): return "remove:" + pubkey
        case .deleteGroup: return "delete"
        }
    }
}

/// Group info's admin tools, shown only when the relay-signed 39001 lists
/// the account (`GroupService.isAdmin`): edit name/about/photo, invite
/// only, make and share an invite code, and delete the group. Removing a
/// member is on the member's row (`groupMemberRemoval`). Sheets and
/// confirms hang off the Form (`groupAdminPresenter`), never this Section,
/// which would give one to every row. Android twin: ui/screens/groups/GroupAdminSection.kt.
struct GroupAdminSection: View {
    let ref: GroupRef
    @Binding var action: GroupAdminAction?
    @Binding var failure: String?
    @ObservedObject private var groups = GroupService.shared
    @State private var switching = false
    @State private var inviting = false

    private var info: GroupInfo? { groups.states[ref]?.info }

    var body: some View {
        if groups.isAdmin(ref), groups.canSign {
            Section {
                Button { action = .edit } label: {
                    Label("Edit name, about and photo", systemImage: "pencil")
                }
                .disabled(info == nil)
                Toggle(isOn: Binding(get: { info?.isClosed == true }, set: setInviteOnly)) {
                    HStack {
                        Label("Invite only", systemImage: "lock")
                        if switching { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(switching || info == nil)
                // Only for invite-only groups: pyramid refuses a 9009 on an open one.
                if info?.isClosed == true {
                    Button(action: makeInvite) {
                        HStack {
                            Label("Make an invite code", systemImage: "ticket")
                            if inviting { Spacer(); ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(inviting)
                }
                if let failure {
                    Text(failure).font(.appSystem(size: 13)).foregroundColor(.red)
                }
                Button(role: .destructive) { action = .deleteGroup } label: {
                    Label("Delete group", systemImage: "trash")
                }
            } header: {
                Text("Admin")
            } footer: {
                #if os(iOS)
                Text("To remove someone, swipe their row in People, See all.")
                #else
                Text("To remove someone, right-click their row in People, See all.")
                #endif
            }
        }
    }

    private func setInviteOnly(_ on: Bool) {
        switching = true
        failure = nil
        Task {
            failure = await groups.setInviteOnly(ref, on)
            switching = false
        }
    }

    private func makeInvite() {
        inviting = true
        failure = nil
        Task {
            switch await groups.makeInvite(ref) {
            case .success(let code): action = .invite(code: code)
            case .failure(let why): failure = why.reason
            }
            inviting = false
        }
    }
}

/// The admin's sheets and confirms, on Group info's Form.
private struct GroupAdminPresenter: ViewModifier {
    let ref: GroupRef
    @Binding var action: GroupAdminAction?
    @Binding var failure: String?
    let onDeleted: () -> Void
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService

    private var sheet: Binding<GroupAdminAction?> {
        Binding(get: {
            switch action { case .edit?, .invite?, .friendInvite?: return action; default: return nil }
        }, set: { action = $0 })
    }

    private var confirming: Binding<Bool> {
        Binding(get: {
            switch action { case .removeMember?, .deleteGroup?: return true; default: return false }
        }, set: { if !$0 { action = nil } })
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: sheet) { item in
                switch item {
                case .edit:
                    GroupEditSheet(ref: ref)
                        #if os(macOS)
                        .frame(minWidth: 420, minHeight: 420)
                        #endif
                case .invite(let code):
                    GroupInviteSheet(ref: ref, name: groups.displayName(ref), code: code)
                        #if os(macOS)
                        .frame(minWidth: 380, minHeight: 300)
                        #endif
                case .friendInvite(let invite):
                    GroupInviteSheet(ref: ref, name: groups.displayName(ref), relayCode: invite.code,
                                     expiresAt: invite.expiresAt)
                        #if os(macOS)
                        .frame(minWidth: 380, minHeight: 300)
                        #endif
                default:
                    EmptyView()
                }
            }
            .confirmationDialog(title, isPresented: confirming, titleVisibility: .visible, presenting: action) { item in
                switch item {
                case .removeMember(let pubkey):
                    Button("Remove from group", role: .destructive) { remove(pubkey) }
                case .deleteGroup:
                    Button("Delete group", role: .destructive, action: deleteGroup)
                default:
                    EmptyView()
                }
            } message: { item in
                if case .deleteGroup = item {
                    Text("The relay deletes the group for everyone. This can't be undone.")
                } else {
                    Text("They're taken out of the group. On most relays they can't join again by themselves.")
                }
            }
    }

    private var title: String {
        switch action {
        case .removeMember(let pubkey)?:
            return "Remove \(groups.memberName(pubkey, profiles: nostrService.profiles))?"
        case .deleteGroup?:
            return "Delete \(groups.displayName(ref))?"
        default:
            return ""
        }
    }

    private func remove(_ pubkey: String) {
        failure = nil
        Task { failure = await groups.removeMember(pubkey, from: ref) }
    }

    private func deleteGroup() {
        failure = nil
        Task {
            if let why = await groups.deleteGroup(ref) { failure = why } else { onDeleted() }
        }
    }
}

/// Swipe (iOS) or right-click a member's row to remove them, for admins.
private struct GroupMemberRemoval: ViewModifier {
    let ref: GroupRef
    let member: String
    @Binding var action: GroupAdminAction?
    @ObservedObject private var groups = GroupService.shared

    private var allowed: Bool { groups.isAdmin(ref) && groups.canSign && member != groups.account }

    func body(content: Content) -> some View {
        if allowed {
            content
                #if os(iOS)
                .swipeActions(edge: .trailing) {
                    Button("Remove", role: .destructive) { action = .removeMember(member) }
                }
                #endif
                .contextMenu {
                    Button(role: .destructive) { action = .removeMember(member) } label: {
                        Label("Remove from group", systemImage: "person.badge.minus")
                    }
                }
        } else {
            content
        }
    }
}

extension View {
    func groupAdminPresenter(ref: GroupRef, action: Binding<GroupAdminAction?>, failure: Binding<String?>,
                             onDeleted: @escaping () -> Void) -> some View {
        modifier(GroupAdminPresenter(ref: ref, action: action, failure: failure, onDeleted: onDeleted))
    }

    func groupMemberRemoval(ref: GroupRef, member: String, action: Binding<GroupAdminAction?>) -> some View {
        modifier(GroupMemberRemoval(ref: ref, member: member, action: action))
    }
}
