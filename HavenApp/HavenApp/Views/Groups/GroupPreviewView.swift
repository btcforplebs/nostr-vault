import SwiftUI

/// A group's page (`GroupInfoView`) as its own sheet. Every route to a group
/// ends here: a `nostrvault://group` link, a `nostr:naddr` of kind 39000, a
/// Requested row, a pasted invite, or a group's picture in the Groups list.
///
/// Opening never joins: the tap on Join is the consent, since a join
/// publishes. Once in, the sheet turns into the chat.
/// Android twin: ui/screens/groups/GroupPreviewScreen.kt.
struct GroupPreviewView: View {
    let link: GroupLink
    /// Pushed inside another sheet (Join a group's "See the group first"): no stack or Done of its own.
    var embedded = false
    /// Opened from the Groups list: Open chat closes this and opens the chat there.
    var fromList = false
    /// Closes the sheet it is pushed in.
    var onLeave: (() -> Void)?
    @ObservedObject private var groups = GroupService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var openChat = false
    /// The account the page opened under: another account closes it.
    @State private var account = ""

    var body: some View {
        Group {
            if embedded { content } else { NavigationStack { content } }
        }
        .onAppear { account = groups.account }
        .onChange(of: groups.account) { _, next in
            if next != account { dismiss() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if openChat {
            GroupChatView(ref: link.ref)
                .toolbar {
                    if !embedded {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    }
                }
        } else {
            GroupInfoView(link: link, showsDone: !embedded, onLeave: onLeave ?? { dismiss() }, onOpenChat: showChat)
        }
    }

    private func showChat() {
        guard fromList else { openChat = true; return }
        dismiss()
        // Once the sheet is on its way down, so the push lands on the list.
        let ref = link.ref
        DispatchQueue.main.async { DMInboxRoute.shared.open(.group(ref)) }
    }
}
