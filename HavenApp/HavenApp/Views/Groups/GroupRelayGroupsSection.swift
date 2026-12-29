import SwiftUI

/// The groups on a relay's page: yours first, then the others it lists. A
/// tap opens the group's own page. "Last active" shows for open groups only.
struct GroupRelayGroupsSection: View {
    let mine: [GroupRef]
    let others: [RelayPageGroup]
    /// The relay's list is in.
    let listed: Bool
    let unreachable: Bool
    let onLeave: () -> Void
    @ObservedObject private var groups = GroupService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if !mine.isEmpty {
                GroupPageSection(title: "Your groups") {
                    VStack(spacing: 10) {
                        ForEach(mine, id: \.self) { ref in card(ref, own(ref), joined: true) }
                    }
                }
            }
            if !others.isEmpty {
                GroupPageSection(title: mine.isEmpty ? "Groups here" : "More groups here") {
                    LazyVStack(spacing: 10) {
                        ForEach(others) { group in card(group.ref, group, joined: false) }
                    }
                }
            }
            if unreachable {
                note("Couldn't reach this relay.")
            } else if !listed {
                ProgressView().frame(maxWidth: .infinity)
            } else if mine.isEmpty && others.isEmpty {
                note("This relay doesn't list any groups.")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.appSystem(size: 14))
            .foregroundColor(.secondary)
            .padding(.horizontal, 4)
    }

    /// One of yours, from its own chat, which the app reads anyway.
    private func own(_ ref: GroupRef) -> RelayPageGroup? {
        guard let state = groups.states[ref], let info = state.info else { return nil }
        return RelayPageGroup(ref: ref, info: info, members: state.members?.count, voice: state.voiceParticipants,
                              lastAt: RelayPageGroup.isOpen(info) ? state.timeline.messages.last?.createdAt : nil)
    }

    private func card(_ ref: GroupRef, _ group: RelayPageGroup?, joined: Bool) -> some View {
        NavigationLink {
            GroupInfoView(link: GroupLink(ref: ref), showsDone: false, fromRelay: true, onLeave: onLeave) {
                onLeave()
                GroupChatRoute.show(ref)
            }
        } label: {
            GroupRelayGroupCard(name: group?.info.name ?? groups.displayName(ref), group: group, joined: joined)
        }
        .buttonStyle(.plain)
    }
}

private struct GroupRelayGroupCard: View {
    let name: String
    /// nil until the group's details are in.
    let group: RelayPageGroup?
    let joined: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 14) {
                GroupPicture(url: group?.info.pictureURL, size: 48)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(CleanMode.shown(name))
                            .font(.appSystem(size: 15, weight: .semibold))
                        GroupLivePill(participants: group?.voice)
                        Spacer(minLength: 0)
                        if joined {
                            Text("Joined")
                                .font(.appSystem(size: 12, weight: .semibold))
                                .foregroundColor(.accentText)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.havenPurple.opacity(0.14)))
                                .fixedSize()
                        }
                    }
                    if let about = group?.info.about, !about.isEmpty {
                        Text(CleanMode.shown(about.split(whereSeparator: \.isNewline).joined(separator: " ")))
                            .font(.appSystem(size: 13))
                            .foregroundColor(.secondary)
                    }
                }
                .lineLimit(1)
            }
            if let group {
                Divider()
                HStack(spacing: 14) {
                    if let members = group.members {
                        GroupPageFact(text: members == 1 ? "1 member" : "\(members) members", systemImage: "person.2.fill")
                    } else {
                        GroupPageFact(text: "Members hidden", systemImage: "person.2.fill")
                    }
                    GroupPageFact(text: group.info.isClosed ? "Invite only" : "Open",
                                  systemImage: group.info.isClosed ? "lock.fill" : "lock.open.fill")
                    if group.info.isPrivate { GroupPageFact(text: "Private", systemImage: "eye.slash") }
                    Spacer(minLength: 0)
                    if let at = group.lastAt {
                        GroupPageFact(text: Date(timeIntervalSince1970: TimeInterval(at)).formatted(.relative(presentation: .numeric)),
                                      systemImage: "clock")
                            .accessibilityLabel("Last active \(Date(timeIntervalSince1970: TimeInterval(at)).formatted(.relative(presentation: .numeric)))")
                    }
                }
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
            }
        }
        .padding(14)
        .contentShape(Rectangle())
        .groupPageCard()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
