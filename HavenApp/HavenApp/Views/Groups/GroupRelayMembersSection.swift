import SwiftUI

/// Group info on a group whose relay keeps its own member list (NIP-43,
/// pyramid; RESEARCH/NV_RELAY_INVITE_FLOW_2026_12_15.md §2 a+b). Never says
/// "relay" (Logen 12-15):
///
/// - "Invite a friend", for anyone the relay lists: one tap asks for one
///   invite and opens the share sheet. "You've used all your invites" when
///   the relay says so. No count (v1, option A).
/// - Group members the relay doesn't list yet, tagged "Not fully joined":
///   they're in the group but can't post. A viewer the relay lists gets
///   "Join Group" on each (NIP-86 `allowpubkey`, one of their invites) and
///   "Join all". Anyone else sees the tags only.
///
/// Shows nothing on other relays. Android twin: ui/screens/groups/GroupRelayMembersSection.kt.
struct GroupRelayMembersSection: View {
    let ref: GroupRef
    @Binding var action: GroupAdminAction?
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService
    @State private var minting = false
    @State private var adding = Set<String>()
    /// The last result, shown under the rows for a few seconds.
    @State private var note: (text: String, failed: Bool)?

    private var isRelayMember: Bool { groups.isRelayMember(ref) == true }
    private var waiting: [String] { groups.notFullyJoined(ref) ?? [] }

    /// Group info starts and ends the member-list read (`watchRelayMembers`):
    /// this section is empty until it answers, and an empty one never appears.
    var body: some View {
        if groups.isRelayMember(ref) != nil, isRelayMember || !waiting.isEmpty {
            Section {
                if isRelayMember, groups.canSign { inviteButton }
                ForEach(waiting, id: \.self) { row($0) }
                if isRelayMember, groups.canSign, waiting.count > 1 {
                    Button { addAll() } label: {
                        Label("Join all (\(waiting.count))", systemImage: "person.2.badge.plus")
                    }
                    .disabled(!adding.isEmpty)
                }
                if let note {
                    Text(note.text)
                        .font(.appSystem(size: 13))
                        .foregroundColor(note.failed ? .red : .secondary)
                }
            } header: {
                Text("Invites")
            } footer: {
                if !waiting.isEmpty {
                    Text(isRelayMember
                         ? "Not fully joined: they're in the group but can't post yet. Join Group lets them in and uses one of your invites."
                         : "Not fully joined: they're in the group but can't post yet. A fully joined member can let them in.")
                }
            }
        }
    }

    private var inviteButton: some View {
        Button(action: mint) {
            HStack {
                Label("Invite a friend", systemImage: "person.badge.plus")
                if minting { Spacer(); ProgressView().controlSize(.small) }
            }
        }
        .disabled(minting)
    }

    private func row(_ pubkey: String) -> some View {
        HStack(spacing: 10) {
            AvatarView(url: nostrService.profiles[pubkey]?.pictureURL, pubkey: pubkey, size: 28)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(groups.memberName(pubkey, profiles: nostrService.profiles))
                    .lineLimit(1)
                NotFullyJoinedTag()
            }
            Spacer(minLength: 8)
            if isRelayMember, groups.canSign {
                if adding.contains(pubkey) {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Join Group") { add([pubkey]) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!adding.isEmpty)
                        .accessibilityHint("Lets them post in the group. Uses one of your invites.")
                }
            }
        }
        .onAppear { nostrService.fetchMissingProfiles(for: [pubkey]) }
    }

    private func mint() {
        minting = true
        note = nil
        Task {
            switch await groups.mintRelayInvite(ref) {
            case .success(let invite): action = .friendInvite(invite)
            case .failure(let why): show(why.message, failed: true)
            }
            minting = false
        }
    }

    private func addAll() { add(waiting) }

    /// One at a time, so a quota stop ends the run with its reason.
    private func add(_ pubkeys: [String]) {
        adding = Set(pubkeys)
        note = nil
        Task {
            var done = 0
            for pubkey in pubkeys {
                let result = await groups.addToRelay(pubkey, ref: ref)
                adding.remove(pubkey)
                if case .failed(let why) = result {
                    adding = []
                    show(why, failed: true)
                    return
                }
                done += 1
            }
            let name = pubkeys.count == 1 ? groups.memberName(pubkeys[0], profiles: nostrService.profiles) : nil
            show(name.map { "\($0) is fully joined." } ?? "\(done) people are fully joined.", failed: false)
        }
    }

    private func show(_ text: String, failed: Bool) {
        note = (text, failed)
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if note?.text == text { note = nil }
        }
    }
}

/// The "Not fully joined" tag on a member's row.
struct NotFullyJoinedTag: View {
    var body: some View {
        Text("Not fully joined")
            .font(.appSystem(size: 11, weight: .medium))
            .foregroundColor(.orange)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.orange.opacity(0.15)))
            .accessibilityLabel("Not fully joined: can't post yet")
    }
}
