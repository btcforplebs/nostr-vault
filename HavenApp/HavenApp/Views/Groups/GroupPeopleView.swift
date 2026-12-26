import SwiftUI

/// Everyone in a group: admins, who you follow, then the rest. Admins remove
/// someone here (swipe on iPhone and iPad, right-click on the Mac).
struct GroupPeopleView: View {
    let ref: GroupRef
    @ObservedObject private var groups = GroupService.shared
    @ObservedObject private var feed = FeedService.shared
    @State private var adminAction: GroupAdminAction?
    @State private var adminFailure: String?
    @State private var showingProfile: IdentifiableString?

    private var state: GroupService.GroupState? { groups.states[ref] }

    var body: some View {
        let people = GroupPage.people(admins: state?.admins, members: state?.members, follows: feed.followedPubkeys)
        Form {
            if let adminFailure {
                Text(adminFailure).font(.appSystem(size: 13)).foregroundColor(.red)
            }
            section("Admins", people.admins) { GroupPagePeopleSection.role($0) }
            section("You follow", people.follows, note: Self.roles)
            section("Everyone else", people.others, note: Self.roles)
            if state?.members == nil, state?.metadataLoaded == true {
                Text("Members hidden by the relay.").foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("People")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear { groups.startPreview(ref) }
        .onDisappear { groups.endPreview(ref) }
        .groupAdminPresenter(ref: ref, action: $adminAction, failure: $adminFailure) {}
        .groupProfileSheet($showingProfile)
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, _ people: [GroupMember],
                         note: @escaping (GroupMember) -> String) -> some View {
        if !people.isEmpty {
            Section(title) {
                ForEach(people) { member in
                    Button { showingProfile = IdentifiableString(id: member.pubkey) } label: {
                        GroupPersonRow(pubkey: member.pubkey, note: note(member))
                    }
                    .buttonStyle(.plain)
                    .groupMemberRemoval(ref: ref, member: member.pubkey, action: $adminAction)
                }
            }
        }
    }

    private static func roles(_ member: GroupMember) -> String { member.roles.joined(separator: ", ") }
}
