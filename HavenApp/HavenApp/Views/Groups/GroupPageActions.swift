import SwiftUI

/// The buttons under a group's name. In it: Open chat, notifications and
/// share. Not in it: one Join (the tap is the consent, since a join
/// publishes), or for an invite-only group Join with code and Request to
/// join. A request no admin has answered can be cancelled here.
struct GroupPageActions: View {
    let link: GroupLink
    let isMember: Bool
    /// A join or a cancel is under way: the page waits with it.
    @Binding var working: Bool
    let onOpenChat: () -> Void
    @ObservedObject private var groups = GroupService.shared
    @ObservedObject private var seen = GroupSeenStore.shared
    @ObservedObject private var mutes = GroupMuteStore.shared
    @State private var code: String
    @State private var showingCode: Bool
    /// The link's relay invite (`rc`), claimed on the Join tap; nil once
    /// claimed or turned down, so the next tap only joins the group.
    @State private var relayCode: String?
    /// The Join tap in progress; closing the page cancels it.
    @State private var attempt: GroupJoinAttempt?
    @State private var failure: String?

    init(link: GroupLink, isMember: Bool, working: Binding<Bool>, onOpenChat: @escaping () -> Void) {
        self.link = link
        self.isMember = isMember
        _working = working
        self.onOpenChat = onOpenChat
        _code = State(initialValue: link.code ?? "")
        _showingCode = State(initialValue: link.code != nil)
        _relayCode = State(initialValue: link.relayCode)
    }

    private var ref: GroupRef { link.ref }
    private var info: GroupInfo? { groups.states[ref]?.info }
    private var isRequested: Bool { groups.isRequested(ref) }
    private var typedCode: String { code.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            buttons
            footer
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onDisappear {
            // Closing mid-join takes the request back if it hasn't gone out (GroupJoinSheet's rule).
            attempt?.cancel()
            if working, !isRequested { groups.cancelJoin(ref) }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        if isMember {
            HStack(spacing: 10) {
                Button(action: onOpenChat) { openChatLabel }
                    .buttonStyle(GroupPageButtonStyle(kind: .filled))
                notifications
                share
            }
        } else if working {
            HStack(spacing: 8) { ProgressView(); Text("One moment…").foregroundColor(.secondary) }
                .frame(maxWidth: .infinity, minHeight: GroupPageButtonStyle.height)
        } else if isRequested {
            Label("Requested · waiting for an admin", systemImage: "clock")
                .font(.appSystem(size: 15, weight: .semibold))
            Button("Cancel request", role: .destructive, action: cancelRequest)
                .buttonStyle(GroupPageButtonStyle(kind: .tinted))
                .disabled(!groups.canSign)
            if failure != nil {
                Button("Remove from this list anyway", role: .destructive) {
                    groups.forgetRequestRecord(ref)
                    failure = nil
                }
            }
        } else if info?.isClosed == true {
            if showingCode {
                TextField("Invite code", text: $code)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .padding(.horizontal, 14)
                    .frame(height: GroupPageButtonStyle.height)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.platformSecondaryGroupedBackground))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.borderStrong, lineWidth: 1))
            }
            HStack(spacing: 10) {
                Button {
                    if showingCode { join(code: typedCode) } else { showingCode = true }
                } label: { Label("Join with code", systemImage: "key.fill") }
                    .buttonStyle(GroupPageButtonStyle(kind: .filled))
                    .disabled(!groups.canSign || (showingCode && typedCode.isEmpty))
                Button("Request to join") { join(code: nil) }
                    .buttonStyle(GroupPageButtonStyle(kind: .tinted))
                    .disabled(!groups.canSign)
            }
        } else {
            HStack(spacing: 10) {
                Button("Join") { join(code: link.code) }
                    .buttonStyle(GroupPageButtonStyle(kind: .filled))
                    .disabled(!groups.canSign)
                share
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let failure {
            Text(failure).foregroundColor(.red)
        } else if !groups.canSign, !isMember {
            Text(GroupService.readOnly)
        } else if isRequested, !isMember {
            Text("The group's relay has your request. Nostr Vault can't approve requests yet, so ask an admin for an invite code.")
        } else if !isMember, info?.isClosed == true {
            Text("Request to join asks the admins without a code.")
        }
    }

    private var openChatLabel: some View {
        let new = GroupUnreadRule.newCount(groups.states[ref]?.timeline.messages ?? [],
                                           seen: seen.seen(ref, account: groups.account))
        return HStack(spacing: 7) {
            Image(systemName: "bubble.left.fill")
            Text("Open chat")
            if new > 0 {
                Text("\(new) new")
                    .font(.appSystem(size: 12, weight: .bold))
                    .foregroundColor(.havenPurpleDark)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.white))
            }
        }
    }

    private var notifications: some View {
        let current = mutes.current(ref, account: groups.account)
        return Menu {
            GroupMuteMenuItems(ref: ref, account: groups.account)
        } label: {
            GroupPageRoundLabel(systemImage: GroupMuteRule.symbol(current, now: GroupMuteStore.now) ?? "bell")
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .menuIndicator(.hidden)
        .fixedSize()
        #endif
        .accessibilityLabel("Notifications")
        .accessibilityValue(GroupMuteStore.summary(current))
    }

    private var share: some View {
        ShareLink(item: GroupShareSection.text(ref)) { GroupPageRoundLabel(systemImage: "square.and.arrow.up") }
            .buttonStyle(.plain)
            .accessibilityLabel("Share group")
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
            case .answered(.joined): onOpenChat()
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

/// The page's wide buttons.
struct GroupPageButtonStyle: ButtonStyle {
    enum Kind { case filled, tinted }
    static let height: CGFloat = 46
    let kind: Kind
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.appSystem(size: 16, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: Self.height)
            .foregroundColor(configuration.role == .destructive ? .red : kind == .filled ? .onAccent : .accentText)
            .background(Capsule().fill(kind == .filled ? Color.havenPurple : Color.havenPurple.opacity(0.14)))
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

/// A round button's face, beside Open chat.
private struct GroupPageRoundLabel: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.appSystem(size: 17, weight: .medium))
            .foregroundColor(.primary)
            .frame(width: GroupPageButtonStyle.height, height: GroupPageButtonStyle.height)
            .background(Circle().fill(Color.platformTertiaryGroupedBackground))
            .contentShape(Circle())
    }
}
