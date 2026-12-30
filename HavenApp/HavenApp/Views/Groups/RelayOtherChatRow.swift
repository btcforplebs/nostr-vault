import SwiftUI

/// A chat you aren't in, under a relay's own: who it is for, and Join. The tap
/// on Join is the consent, since a join publishes; the row itself opens the
/// group's page, where an invite code or a request goes.
struct RelayOtherChatRow: View {
    let group: RelayPageGroup
    let onJoined: (GroupRef) -> Void
    @State private var attempt: GroupJoinAttempt?
    @State private var failure: String?

    private var needsInvite: Bool { group.info.isClosed }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: openPage) {
                HStack(spacing: 14) {
                    GroupPicture(url: group.info.pictureURL, size: 52)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(CleanMode.shown(group.info.name))
                                .font(.appSystem(size: 15, weight: .semibold))
                                .foregroundColor(.primary)
                            GroupLivePill(participants: group.voice)
                        }
                        Text(failure ?? line)
                            .font(.appSystem(size: 13))
                            .foregroundColor(failure == nil ? .secondary : .red)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the group's page")
            if attempt != nil {
                ProgressView().controlSize(.small).frame(width: 58)
            } else {
                Button(needsInvite ? "Ask" : "Join") { if needsInvite { openPage() } else { join() } }
                    .font(.appSystem(size: 14, weight: .semibold))
                    .foregroundColor(.accentText)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 32)
                    .background(Capsule().fill(Color.havenPurple.opacity(0.14)))
                    // 44 to tap, 32 to look at.
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .buttonStyle(.plain)
                    .accessibilityLabel(needsInvite ? "Ask to join \(group.info.name)" : "Join \(group.info.name)")
            }
        }
        .padding(.horizontal, 16)
    }

    /// "41 members · Meteor showers"
    private var line: String {
        let size = needsInvite ? String(localized: "Invite only")
            : group.members.map { $0 == 1 ? String(localized: "1 member") : String(localized: "\($0) members") }
        let about = group.info.about.split(whereSeparator: \.isNewline).joined(separator: " ")
        return CleanMode.shown([size, about.isEmpty ? nil : about].compactMap { $0 }.joined(separator: " · "))
    }

    private func openPage() { GroupPreviewInbox.shared.open(GroupLink(ref: group.ref), fromList: true) }

    private func join() {
        let groups = GroupService.shared, ref = group.ref
        guard groups.canSign else { failure = GroupService.readOnly; return }
        failure = nil
        let attempt = GroupJoinAttempt()
        self.attempt = attempt
        Task {
            // Not taken back when the row scrolls away: the tap asked for it.
            let outcome = await attempt.run(claim: nil, join: { await groups.join(ref, code: nil) })
            self.attempt = nil
            switch outcome {
            case .answered(.joined): onJoined(ref)
            case .inviteRefused(let why), .answered(.failed(let why)): failure = why
            // It is a Requested row now.
            case .cancelled, .answered(.waiting), .answered(.asking), .answered(.requested): break
            }
        }
    }
}
