import Foundation

/// Whose profiles a group chat reads so names show instead of `abcd1234…`
/// stubs: a message's sender and everyone its words @mention. A NIP-29 group
/// is not sealed, so unlike a DM (`MessageMentions`) it may fetch them.
enum GroupChatProfiles {
    static func wanted(_ m: GroupMessage) -> [String] {
        var out = m.isFromMe ? [] : [m.senderPubkey]
        for pubkey in MessageMentions.mentions(in: m.content).map(\.pubkey) where !out.contains(pubkey) {
            out.append(pubkey)
        }
        return out
    }
}
