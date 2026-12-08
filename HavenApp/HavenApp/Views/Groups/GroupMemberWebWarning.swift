import SwiftUI

/// The join screen's warning about who is in a group (`GroupMemberWebCheck`):
/// "12 members are outside your web · 2 people you blocked or muted are here",
/// "Checking members against your web…" until the web, the mute list and the
/// 39002 are in, or that the relay hides the list. Nothing when every member
/// is inside your web, or when signed out. Never blocks Join.
/// Android twin: ui/screens/groups/GroupMemberWebWarning.kt; web: GroupMemberWebWarning.jsx.
struct GroupMemberWebWarning: View {
    /// The 39002 member pubkeys, or nil when the relay sent none.
    let members: [String]?
    /// True once the relay has answered, so a missing list means hidden, not loading.
    let loaded: Bool
    @ObservedObject private var feed = FeedService.shared
    @ObservedObject private var groups = GroupService.shared
    @State private var mutesSettled = false

    var body: some View {
        content
            .onAppear(perform: refreshMutes)
            .onReceive(NotificationCenter.default.publisher(for: MuteListStore.settled)) { _ in refreshMutes() }
            .onChange(of: groups.account) { _, _ in refreshMutes() }
    }

    @ViewBuilder
    private var content: some View {
        let me = groups.account
        let ready = GroupMemberWebCheck.webReady(followsKnown: feed.accountWebScope.followsKnown,
                                                 follows: feed.followedPubkeys.count,
                                                 savedGraph: feed.wotPubkeys.count,
                                                 linksReady: feed.trustedWebMemo.linksReady(for: me))
        switch GroupMemberWebCheck.show(signedIn: !me.isEmpty, members: members, membersLoaded: loaded,
                                        ready: ready, blocksLoaded: mutesSettled, in: feed.feedGate, me: me) {
        case .nothing:
            EmptyView()
        case .checking:
            Label(GroupMemberWebCheck.checkingLine, systemImage: "person.2").foregroundColor(.secondary)
        case .hidden:
            Label(GroupMemberWebCheck.hiddenLine, systemImage: "person.2").foregroundColor(.secondary)
        case .counts(let line):
            Label(line, systemImage: "exclamationmark.triangle.fill").foregroundColor(.orange)
        }
    }

    private func refreshMutes() {
        let me = groups.account
        mutesSettled = !me.isEmpty && MuteListStore.shared.isSettled(hex: me)
    }
}
