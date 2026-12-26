import SwiftUI

/// "Recent activity" on a group's page: the newest messages, and one Reveal
/// row for newer ones from outside your web. A tap opens the chat; in a group
/// you haven't joined the rows are only to read.
struct GroupPageActivitySection: View {
    let ref: GroupRef
    let page: GroupPageContent
    let isMember: Bool
    let onOpenChat: () -> Void
    let onReveal: ([GroupMessage]) -> Void
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService

    private var state: GroupService.GroupState? { groups.states[ref] }

    var body: some View {
        GroupPageSection(title: "Recent activity") {
            if isMember { Button("Open chat", action: onOpenChat) }
        } content: {
            VStack(spacing: 0) {
                ForEach(page.activity.rows) { m in
                    if m.id != page.activity.rows.first?.id { GroupPageDivider() }
                    if isMember {
                        Button(action: onOpenChat) { row(m) }.buttonStyle(.plain)
                    } else {
                        row(m)
                    }
                }
                if !page.activity.held.isEmpty {
                    if !page.activity.rows.isEmpty { Divider() }
                    held
                }
                if page.activity.rows.isEmpty, page.activity.held.isEmpty { empty }
            }
            .groupPageCard()
        }
    }

    private func row(_ m: GroupMessage) -> some View {
        HStack(alignment: .top, spacing: 12) {
            GroupPageFace(pubkey: m.senderPubkey, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(CleanMode.shown(groups.memberName(m.senderPubkey, profiles: nostrService.profiles)))
                        .fontWeight(.semibold)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(m.timestamp.formatted(.relative(presentation: .numeric)))
                }
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
                Text(CleanMode.shown(GroupRow.preview(m, profiles: nostrService.profiles)))
                    .font(.appSystem(size: 14))
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            if let photo = page.parts(m).images.first {
                GroupPageTile(media: .init(url: photo, isVideo: false, sender: m.senderPubkey))
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .onAppear { nostrService.fetchMissingProfiles(for: GroupChatProfiles.wanted(m)) }
    }

    private var held: some View {
        let label = GroupPage.heldLabel(page.activity.held, parts: page.parts)
        return Button { onReveal(Array(page.activity.held.prefix(GroupPage.activityRows))) } label: {
            HStack(spacing: 8) {
                Image(systemName: "eye.slash")
                Text(label).fontWeight(.semibold).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Text("Reveal").fontWeight(.bold).foregroundColor(.accentText)
            }
            .font(.appSystem(size: 13))
            .foregroundColor(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label). Reveal")
    }

    @ViewBuilder
    private var empty: some View {
        Group {
            if state?.loaded == true {
                Text("No messages yet")
            } else if state?.problem != nil {
                Text(isMember ? "The chat didn't load." : "Join to see the chat.")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .font(.appSystem(size: 14))
        .foregroundColor(.secondary)
        .frame(maxWidth: .infinity)
        .padding(18)
    }
}
