import SwiftUI

/// "In voice now" on a group's page: who is in the voice room, and Join for
/// members. Nothing while the room is empty. Faces of people outside your
/// web show the group's picture, as in the chat's strip.
struct GroupPageVoiceCard: View {
    let ref: GroupRef
    let isMember: Bool
    @Binding var showingRoom: Bool
    let onProfile: (String) -> Void
    @ObservedObject private var groups = GroupService.shared
    @ObservedObject private var voice = GroupVoiceService.shared
    @ObservedObject private var feed = FeedService.shared
    @EnvironmentObject var nostrService: NostrService

    var body: some View {
        let people = groups.inVoice(ref, session: voice.session)
        if !people.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text(voice.session.isIn(ref) ? "You're in voice" : "In voice now")
                        .font(.appSystem(size: 15, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    GroupLivePill(participants: people)
                    Spacer(minLength: 0)
                    if isMember { GroupVoiceJoinButton(ref: ref, showingRoom: $showingRoom) }
                }
                .frame(minHeight: 34)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(people, id: \.self) { person($0) }
                    }
                }
            }
            .padding(14)
            .groupPageCard()
            .onAppear { nostrService.fetchMissingProfiles(for: people) }
            .onChange(of: people) { _, list in nostrService.fetchMissingProfiles(for: list) }
        }
    }

    private func person(_ pubkey: String) -> some View {
        let name = CleanMode.shown(groups.memberName(pubkey, profiles: nostrService.profiles))
        return Button { onProfile(pubkey) } label: {
            VStack(spacing: 5) {
                Group {
                    if GroupVoiceSpeakerPick.showsFace(pubkey, in: feed.feedGate, me: groups.account) {
                        AvatarView(url: nostrService.profiles[pubkey]?.pictureURL, pubkey: pubkey, size: 48)
                    } else {
                        GroupPicture(url: groups.states[ref]?.info?.pictureURL, size: 48)
                    }
                }
                .clipShape(Circle())
                Text(name)
                    .font(.appSystem(size: 12))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 58)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(name)'s profile")
    }
}
