import SwiftUI

/// One group, before you're in it (one-tap join part 1,
/// RESEARCH/NV_ONE_TAP_JOIN_2026_12_04.md): photo, name and about (39000),
/// members (39002) and who you follow among them, Open or Closed, and one
/// Join. Every route ends here: a `nostrvault://group` link, a `nostr:naddr`
/// of kind 39000, a Requested row, or a pasted invite.
///
/// - Open group: Join sends the 9021 at once (1 tap).
/// - Closed group: Join with code (the link's code filled in) or Request to
///   join (no code). A request the relay takes but no admin answers stays as
///   a "Requested" row (`GroupService+Requests`), with Cancel request here.
/// - Opening never joins: the tap is the consent, since a join publishes.
/// - Once in, the sheet turns into the chat.
/// Android twin: ui/screens/groups/GroupPreviewScreen.kt.
struct GroupPreviewView: View {
    let link: GroupLink
    /// Pushed inside another sheet (Join a group's "See the group first"): no stack or Done of its own.
    var embedded = false
    @ObservedObject private var groups = GroupService.shared
    @ObservedObject private var feed = FeedService.shared
    @EnvironmentObject var nostrService: NostrService
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var showingCode = false
    @State private var working = false
    /// The Join tap in progress; closing the preview cancels it.
    @State private var attempt: GroupJoinAttempt?
    @State private var failure: String?
    @State private var openChat = false
    /// The account the preview opened under: another account closes it.
    @State private var account = ""
    /// The link's relay invite (`rc`), claimed on the Join tap; nil once
    /// claimed or turned down, so the next tap only joins the group.
    @State private var relayCode: String?

    private var ref: GroupRef { link.ref }
    private var state: GroupService.GroupState? { groups.states[ref] }
    private var info: GroupInfo? { state?.info }
    private var isMember: Bool { groups.entries.contains { $0.ref == ref } }
    private var isRequested: Bool { groups.isRequested(ref) }
    private var isClosed: Bool { info?.isClosed == true }
    /// People you follow who are members, newest-follow order kept.
    private var follows: [String] {
        guard let members = state?.members else { return [] }
        let inGroup = Set(members.map(\.pubkey))
        return feed.followedPubkeys.filter { inGroup.contains($0) }
    }

    var body: some View {
        Group {
            if embedded {
                content
            } else {
                NavigationStack {
                    content.toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    }
                }
            }
        }
        .onAppear {
            account = groups.account
            code = link.code ?? ""
            relayCode = link.relayCode
            showingCode = link.code != nil
            groups.startPreview(ref)
        }
        .onDisappear {
            // Closing mid-join takes the request back if it hasn't gone out (GroupJoinSheet's rule).
            attempt?.cancel()
            if working, !isRequested { groups.cancelJoin(ref) }
            groups.endPreview(ref)
        }
        .onChange(of: groups.account) { _, next in
            if next != account { dismiss() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if openChat {
            GroupChatView(ref: ref)
        } else {
            preview
        }
    }

    private var preview: some View {
        Form {
            Section { header }
            Section { facts }
            if let problem = groups.problem(for: ref) {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundColor(.orange)
                }
            }
            Section { actions } footer: { actionFooter }
            if isMember { GroupShareSection(ref: ref) }
        }
        .formStyle(.grouped)
        .disabled(working)
        .navigationTitle(isMember ? "Group" : "Join group")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var header: some View {
        VStack(spacing: 10) {
            GroupPicture(url: info?.pictureURL, size: 88)
            Text(groups.displayName(ref))
                .font(.appSystem(size: 22, weight: .bold))
                .multilineTextAlignment(.center)
            Text(ref.canonicalId)
                .font(.appSystem(size: 12).monospaced())
                .foregroundColor(.secondary)
                .textSelection(.enabled)
            if let about = info?.about, !about.isEmpty {
                Text(about)
                    .font(.appSystem(size: 14))
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)
            }
            if info == nil, state?.metadataLoaded != true, groups.problem(for: ref) == nil {
                ProgressView().padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var facts: some View {
        if let info {
            Label(info.isClosed ? "Closed: join with an invite code" : "Open: anyone can join",
                  systemImage: info.isClosed ? "lock.fill" : "lock.open.fill")
            if info.isPrivate {
                Label("Private: only members can read it", systemImage: "eye.slash")
            }
        } else if state?.metadataLoaded == true {
            Text("The relay didn't send this group's details.").foregroundColor(.secondary)
        }
        if let members = state?.members {
            Label(members.count == 1 ? "1 member" : "\(members.count) members", systemImage: "person.2")
        }
        if !isMember {
            GroupMemberWebWarning(members: state?.members?.map(\.pubkey), loaded: state?.metadataLoaded == true)
        } else if state?.members == nil, state?.metadataLoaded == true {
            Label("Members hidden by the relay", systemImage: "person.2").foregroundColor(.secondary)
        }
        if !follows.isEmpty { followsRow }
    }

    private var followsRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: -8) {
                ForEach(follows.prefix(3), id: \.self) { pubkey in
                    AvatarView(url: nostrService.profiles[pubkey]?.pictureURL, pubkey: pubkey, size: 28)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.platformSecondaryGroupedBackground, lineWidth: 2))
                }
            }
            Text(Self.followsLine(follows.prefix(2).map { groups.memberName($0, profiles: nostrService.profiles) },
                                  total: follows.count))
                .font(.appSystem(size: 14))
                .lineLimit(2)
        }
        .onAppear { nostrService.fetchMissingProfiles(for: Array(follows.prefix(3))) }
    }

    /// "Ann is in it", "Ann and Bo are in it", "Ann, Bo and 3 others you follow are in it".
    static func followsLine(_ names: [String], total: Int) -> String {
        switch (names.count, total) {
        case (1, 1): return "\(names[0]), who you follow, is in it"
        case (2, 2): return "\(names[0]) and \(names[1]), who you follow, are in it"
        case (2, let n) where n > 2:
            return "\(names[0]), \(names[1]) and \(n - 2) more you follow are in it"
        default: return "\(total) people you follow are in it"
        }
    }

    @ViewBuilder
    private var actions: some View {
        if isMember {
            Button { openChat = true } label: { primaryLabel("Open chat") }
        } else if isRequested {
            Label("Requested · waiting for an admin", systemImage: "clock")
            Button("Cancel request", role: .destructive, action: cancelRequest)
            if failure != nil {
                Button("Remove from this list anyway", role: .destructive) {
                    groups.forgetRequestRecord(ref)
                    failure = nil
                }
            }
        } else if working {
            HStack { ProgressView(); Text("Joining…").foregroundColor(.secondary) }
        } else if isClosed {
            if showingCode {
                TextField("Invite code", text: $code)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                Button { join(code: code) } label: { primaryLabel("Join with code") }
                    .disabled(!groups.canSign || code.trimmingCharacters(in: .whitespaces).isEmpty)
            } else {
                Button { showingCode = true } label: { primaryLabel("Join with code") }
                    .disabled(!groups.canSign)
            }
            Button("Request to join") { join(code: nil) }
                .disabled(!groups.canSign)
        } else {
            Button { join(code: link.code) } label: { primaryLabel("Join") }
                .disabled(!groups.canSign)
        }
    }

    @ViewBuilder
    private var actionFooter: some View {
        if let failure {
            Text(failure).foregroundColor(.red)
        } else if !groups.canSign {
            Text(GroupService.readOnly)
        } else if isRequested {
            Text("The group's relay has your request. Nostr Vault can't approve requests yet, so ask an admin for an invite code.")
        } else if !isMember, isClosed {
            Text("Request to join asks the admins without a code.")
        }
    }

    private func primaryLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.appSystem(size: 16, weight: .semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
    }

    private func join(code: String?) {
        working = true
        failure = nil
        let relayInvite = relayCode
        relayCode = nil
        let attempt = GroupJoinAttempt()
        self.attempt = attempt
        Task {
            let outcome = await attempt.run(
                claim: relayInvite.map { rc in { await groups.claimRelayInviteForJoin(ref, code: rc) } },
                join: { await groups.join(ref, code: code) })
            working = false
            switch outcome {
            case .answered(.joined): openChat = true
            case .inviteRefused(let why), .answered(.failed(let why)): failure = why
            case .cancelled, .answered(.waiting), .answered(.asking), .answered(.requested): break
            }
        }
    }

    private func cancelRequest() {
        working = true
        failure = nil
        Task {
            let result = await groups.cancelRequest(ref)
            working = false
            if case .failed(let why) = result { failure = why }
        }
    }
}
