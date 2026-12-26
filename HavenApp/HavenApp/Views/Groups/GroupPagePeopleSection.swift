import SwiftUI

/// "People" on a group's page: its admins, then members you follow, and See all.
struct GroupPagePeopleSection: View {
    let ref: GroupRef
    let onProfile: (String) -> Void
    @ObservedObject private var groups = GroupService.shared
    @ObservedObject private var feed = FeedService.shared

    private var state: GroupService.GroupState? { groups.states[ref] }

    var body: some View {
        let people = GroupPage.people(admins: state?.admins, members: state?.members, follows: feed.followedPubkeys)
        let follows = people.follows.prefix(GroupPage.followRows)
        GroupPageSection(title: "People") {
            if people.count > 0 {
                NavigationLink("See all \(people.count)") { GroupPeopleView(ref: ref) }
            }
        } content: {
            VStack(spacing: 0) {
                ForEach(people.admins) { row($0, first: people.admins.first?.id, note: Self.role($0)) }
                ForEach(follows) { row($0, first: people.admins.isEmpty ? follows.first?.id : nil, note: "you follow") }
                if people.admins.isEmpty, follows.isEmpty { empty(people) }
            }
            .groupPageCard()
        }
    }

    @ViewBuilder
    private func row(_ member: GroupMember, first: String?, note: String) -> some View {
        if member.id != first { GroupPageDivider() }
        Button { onProfile(member.pubkey) } label: {
            GroupPersonRow(pubkey: member.pubkey, note: note)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
    }

    private func empty(_ people: GroupPage.People) -> some View {
        Group {
            if state?.metadataLoaded != true {
                ProgressView().controlSize(.small)
            } else if state?.members == nil {
                Text("The relay doesn't show who is in this group.")
            } else {
                Text(people.count == 0 ? "Nobody yet" : "Nobody you follow is in it yet.")
            }
        }
        .font(.appSystem(size: 14))
        .foregroundColor(.secondary)
        .frame(maxWidth: .infinity)
        .padding(18)
    }

    static func role(_ member: GroupMember) -> String {
        member.roles.isEmpty ? "admin" : member.roles.joined(separator: ", ")
    }
}

/// One person: face, name, and why they are listed.
struct GroupPersonRow: View {
    let pubkey: String
    let note: String
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService

    var body: some View {
        HStack(spacing: 12) {
            GroupPageFace(pubkey: pubkey, size: 34)
            Text(CleanMode.shown(groups.memberName(pubkey, profiles: nostrService.profiles)))
                .font(.appSystem(size: 15, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(note)
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .onAppear { nostrService.fetchMissingProfiles(for: [pubkey]) }
    }
}
