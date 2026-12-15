import Foundation

/// Whether a joined group's voice room is live right now, from the relay's
/// signed 39004 (`GroupService.voiceParticipants`): live while it lists at
/// least one person, not live when it is empty or never came in. Drives the
/// Messages tab's Live badge (`GroupLiveBadge`) and the group row's
/// "Live · N" pill (`GroupLivePill`). Android twin: model/groups/GroupLive.kt.
enum GroupLive {
    /// People in the room, 0 when the relay sent no 39004.
    static func count(_ participants: [String]?) -> Int { participants?.count ?? 0 }

    /// The row's pill text, nil when the room is empty.
    static func pill(_ participants: [String]?) -> String? {
        let n = count(participants)
        return n > 0 ? "Live · \(n)" : nil
    }

    /// VoiceOver for the pill.
    static func spoken(_ count: Int) -> String {
        count == 1 ? "Voice room live, 1 person" : "Voice room live, \(count) people"
    }

    /// What VoiceOver reads after a tab's name: its unread dot and LIVE tag.
    static func tabValue(unread: Bool, live: Bool) -> String {
        [unread ? "New activity" : nil, live ? "Voice room live" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    /// Any of `joined` has someone in its room. Only joined groups count: a
    /// group open as a preview also gets its 39004.
    static func any<Ref: Hashable>(joined: [Ref], participants: [Ref: [String]]) -> Bool {
        joined.contains { count(participants[$0]) > 0 }
    }
}
