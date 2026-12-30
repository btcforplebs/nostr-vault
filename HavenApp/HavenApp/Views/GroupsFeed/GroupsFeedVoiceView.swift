import SwiftUI

/// The voice rooms of your groups on the chosen relay: who is talking and
/// Join, then the empty rooms.
struct GroupsFeedVoiceView: View {
    @ObservedObject private var store = GroupsFeedStore.shared
    @ObservedObject private var groups = GroupService.shared
    @ObservedObject private var voice = GroupVoiceService.shared
    @EnvironmentObject private var nostrService: NostrService
    @State private var shownRoom: Shown?
    @State private var showingProfile: IdentifiableString?

    private struct Shown: Identifiable { let id: GroupRef }

    var body: some View {
        let live = store.rooms.filter { !$0.people.isEmpty }
        let empty = store.rooms.filter(\.people.isEmpty)
        VStack(alignment: .leading, spacing: 14) {
            ForEach(live) { card($0) }
            if !empty.isEmpty {
                Text("Empty rooms")
                    .font(.appSystem(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 4)
                    .padding(.top, live.isEmpty ? 0 : 8)
                VStack(spacing: 0) {
                    ForEach(empty) { room in
                        if room.id != empty.first?.id { GroupPageDivider() }
                        emptyRow(room)
                    }
                }
                .groupPageCard()
            }
        }
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .onChange(of: live.flatMap(\.people), initial: true) { _, people in
            if !people.isEmpty { nostrService.fetchMissingProfiles(for: people) }
        }
        .sheet(item: $shownRoom) { room in
            NavigationStack { GroupVoiceRoomView(ref: room.id) }
                .environmentObject(nostrService)
                #if os(macOS)
                .frame(minWidth: 380, minHeight: 460)
                #endif
        }
        .groupProfileSheet($showingProfile)
    }

    private func isShown(_ ref: GroupRef) -> Binding<Bool> {
        Binding(get: { shownRoom?.id == ref }, set: { shownRoom = $0 ? Shown(id: ref) : nil })
    }

    private func card(_ room: GroupsFeedStore.Room) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                GroupPicture(url: room.picture, size: 32)
                Text(CleanMode.shown(room.name))
                    .font(.appSystem(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                GroupLivePill(participants: room.people)
                Spacer(minLength: 0)
                GroupVoiceJoinButton(ref: room.ref, showingRoom: isShown(room.ref))
                    .fixedSize()
            }
            .frame(minHeight: 34)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(room.people, id: \.self) { person($0) }
                }
            }
        }
        .padding(14)
        .groupPageCard()
    }

    private func person(_ pubkey: String) -> some View {
        let name = CleanMode.shown(groups.memberName(pubkey, profiles: nostrService.profiles))
        return Button { showingProfile = IdentifiableString(id: pubkey) } label: {
            VStack(spacing: 5) {
                GroupPageFace(pubkey: pubkey, size: 48)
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

    private func emptyRow(_ room: GroupsFeedStore.Room) -> some View {
        HStack(spacing: 12) {
            GroupPicture(url: room.picture, size: 34)
            Text(CleanMode.shown(room.name))
                .font(.appSystem(size: 15, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 0)
            Button {
                shownRoom = Shown(id: room.ref)
                if !voice.session.isIn(room.ref) { Task { await voice.join(room.ref) } }
            } label: {
                Text("Start talking")
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.accentText)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 30)
                    .background(Capsule().fill(Color.havenPurple.opacity(0.14)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(!groups.canSign)
            .accessibilityLabel("Start talking in \(CleanMode.shown(room.name))")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}
