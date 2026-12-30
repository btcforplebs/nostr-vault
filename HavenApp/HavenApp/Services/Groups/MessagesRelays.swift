import Combine
import Foundation

/// Stand-in until the new Messages is merged: take that branch's file (and
/// its `Models/Groups/MessagesRelay.swift`) over this one.
struct MessagesRelay: Equatable {
    let url: String
    let unread: Int
}

@MainActor
final class MessagesRelays: ObservableObject {
    static let shared = MessagesRelays()

    var rows: [MessagesRelay] {
        let groups = GroupService.shared, seen = GroupSeenStore.shared
        return GroupRelay.list(groups.entries.map(\.ref)).map { relay in
            MessagesRelay(url: relay.url, unread: groups.entries.filter {
                $0.ref.relayURL == relay.url && seen.isLoudUnread($0.ref, account: groups.account, groups: groups)
            }.count)
        }
    }
}
