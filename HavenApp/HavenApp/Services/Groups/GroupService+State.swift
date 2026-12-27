import Foundation

/// What is known of each group, and our messages still on their way to one.
extension GroupService {
    struct GroupState: Equatable {
        var timeline = GroupTimeline()
        var info: GroupInfo?
        var admins: [GroupMember]?
        /// nil until the relay sends a 39002; a relay may hide it ("Members hidden by the relay").
        var members: [GroupMember]?
        /// The history REQ answered EOSE.
        var loaded = false
        /// What the relay may have above the oldest message (GroupService+Older).
        var older = ChatOlder.loading
        /// The metadata REQ answered EOSE.
        var metadataLoaded = false
        /// Why the relay won't show this group (its CLOSED reason), shown on the row.
        var problem: String?
        /// The request that CLOSED was for; the relay answering it ends `problem`.
        var problemRole: SubRole?
        /// The group's voice room from its 39000, and who is in it (39004)
        /// (`GroupService+Voice.swift`).
        var voice: GroupVoiceSupport?
        var voiceParticipants: [String]?
        /// The newest 39000's tags, resent whole by an admin's 9002 edit.
        var metadataTags: [[String]]?
        /// Kind 7 reactions to its messages, by message id.
        var reactions = MessageReactionSet()
        /// created_at of the 39000 shown: an older copy (a re-sent REQ
        /// returns the stored one) never replaces a newer one.
        var metadataAt = 0
        /// The same for `members`: an old list must not take you out, or put you back.
        var membersAt = 0
        var removals = GroupRemovals()
    }

    /// A message of ours that hasn't come back from the relay yet.
    struct Outgoing: Identifiable, Equatable {
        let id: String
        let ref: GroupRef
        let text: String
        let createdAt: Int
        /// The signed tags (imeta, q, p, h…), so the copy put in the
        /// timeline at OK is the event that went out, not a bare one.
        var tags: [[String]] = []
        let frame: String
        var state: GroupSend.State
    }
}
