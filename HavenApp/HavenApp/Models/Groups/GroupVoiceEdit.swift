import Foundation

/// Turning a group's voice room on or off (group audio G3): an admin's
/// kind 9002 edit-metadata with the `livekit` tag added or removed.
///
/// relay29/pyramid apply a 9002 as a whole replacement (nip29
/// moderation_actions.go EditMetadata): a field or flag the event leaves
/// out is cleared. So the edit carries every field of the group's current
/// relay-signed 39000 (name, picture, about, flags, supported_kinds…),
/// changing only `livekit`. Android twin (G4): data/model/groups/GroupVoiceEdit.kt.
enum GroupVoiceEdit {
    static let editMetadataKind = 9002

    /// Tags of a 39000 that are about the event, not the group: never copied.
    private static let notGroupFields: Set<String> = ["d", "h", "livekit", "-"]

    /// The 9002 tags for `ref` from its current 39000's tags, with the room
    /// `on` or off. nil when the 39000 isn't this group's (its `d` differs).
    static func tags(current: [[String]], ref: GroupRef, on: Bool) -> [[String]]? {
        guard current.first(where: { $0.first == "d" })?.dropFirst().first == ref.groupId else { return nil }
        var out: [[String]] = [["h", ref.groupId]]
        for tag in current {
            guard let name = tag.first, !notGroupFields.contains(name) else { continue }
            out.append(tag)
        }
        if on { out.append(["livekit"]) }
        return out
    }
}
