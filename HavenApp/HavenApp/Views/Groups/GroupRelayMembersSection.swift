import SwiftUI

/// Group info on a group whose relay keeps its own member list (NIP-43,
/// pyramid). Never says "relay" (Logen 12-15):
///
/// - "Invite a friend", for anyone the relay lists: one tap asks for one
///   invite and opens the share sheet. "You've used all your invites" when
///   the relay says so. No count (v1, option A).
/// - Who can invite, as a read-only tree of who invited whom
///   (`RelayMemberTree`, Logen 12-16). Flat when the relay doesn't say.
///   Nothing here adds anyone: the old "Not fully joined" tags and their
///   Join Group / Join all buttons are gone (they let people in under the
///   viewer by mistake, and group chat never needed them,
///   RESEARCH/NV_GANG_PYRAMID_ADJUST_2026_12_15.md §2).
///
/// Shows nothing on other relays. Android twin: none yet (Apple only).
struct GroupRelayMembersSection: View {
    let ref: GroupRef
    @Binding var action: GroupAdminAction?
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService
    @State private var minting = false
    /// The last result, shown under the rows for a few seconds.
    @State private var note: (text: String, failed: Bool)?
    /// Who invited whom; nil until the relay answered, or when it can't.
    @State private var inviters: [String: [String]]?
    @State private var loading = false

    /// More rows than this end with "and N more".
    static let rowCap = 100

    private var isRelayMember: Bool { groups.isRelayMember(ref) == true }
    private var members: Set<String> { groups.relayMembers[ref.relayURL] ?? [] }

    private var rows: [RelayMemberTree.Row] {
        let profiles = nostrService.profiles
        let order: (String, String) -> Bool = { a, b in
            let na = groups.memberName(a, profiles: profiles), nb = groups.memberName(b, profiles: profiles)
            let c = na.localizedCaseInsensitiveCompare(nb)
            return c == .orderedSame ? a < b : c == .orderedAscending
        }
        guard let inviters else { return RelayMemberTree.flatRows(members: members, order: order) }
        // The answer is read live; the 13534 can lag (pyramid keeps the first
        // of two lists signed in the same second), so both count.
        return RelayMemberTree.rows(members: members.union(inviters.keys), inviters: inviters, order: order)
    }

    /// Group info starts and ends the member-list read (`watchRelayMembers`):
    /// this section is empty until it answers, and an empty one never appears.
    var body: some View {
        if groups.isRelayMember(ref) != nil, !members.isEmpty {
            let shown = rows
            Section {
                if isRelayMember, groups.canSign { inviteButton }
                if loading, inviters == nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading who invited whom…").foregroundColor(.secondary)
                    }
                    .font(.appSystem(size: 13))
                } else {
                    ForEach(shown.prefix(Self.rowCap)) { row($0) }
                    if shown.count > Self.rowCap {
                        Text("and \(shown.count - Self.rowCap) more")
                            .font(.appSystem(size: 13))
                            .foregroundColor(.secondary)
                    }
                }
                if let note {
                    Text(note.text)
                        .font(.appSystem(size: 13))
                        .foregroundColor(note.failed ? .red : .secondary)
                }
            } header: {
                Text("Invites")
            } footer: {
                Text(inviters == nil
                     ? "Everyone who can invite people to this group."
                     : "Everyone who can invite people to this group, under the person who invited them.")
            }
            .task(id: members.count) { await loadTree() }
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

    private func row(_ row: RelayMemberTree.Row) -> some View {
        let name = groups.memberName(row.pubkey, profiles: nostrService.profiles)
        let inviterNames = row.invitedBy.map { groups.memberName($0, profiles: nostrService.profiles) }
        return HStack(spacing: 8) {
            if row.depth > 0 {
                Image(systemName: "arrow.turn.down.right")
                    .font(.appSystem(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                    .padding(.leading, CGFloat(row.depth - 1) * 18)
                    .accessibilityHidden(true)
            }
            AvatarView(url: nostrService.profiles[row.pubkey]?.pictureURL, pubkey: row.pubkey, size: 28)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(name).lineLimit(1)
                // The tree shows the first inviter; a second one is said.
                if inviterNames.count > 1 {
                    Text("Also invited by " + inviterNames.dropFirst().joined(separator: ", "))
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(inviterNames.isEmpty ? name : "\(name), invited by \(inviterNames.joined(separator: " and "))")
        .onAppear { nostrService.fetchMissingProfiles(for: [row.pubkey]) }
    }

    private func loadTree() async {
        guard groups.canSign else { return }
        loading = inviters == nil
        let answer = await RelayMemberTreeLoader.inviters(for: ref)
        loading = false
        if let answer { inviters = answer }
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

    private func show(_ text: String, failed: Bool) {
        note = (text, failed)
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if note?.text == text { note = nil }
        }
    }
}
