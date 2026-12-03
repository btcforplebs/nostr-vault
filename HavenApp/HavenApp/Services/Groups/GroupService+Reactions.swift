import Foundation

/// Reacting to a group message, and taking it back (spec §3.4): a kind 7
/// with the group's `h`, the message's `e`, its author's `p` and `k` 9,
/// signed and sent over the group's socket; a kind 5 naming the reaction
/// takes it back. Shown at once; the relay's copy coming back is the same
/// event, so it is not doubled.
extension GroupService {
    /// Reacts to `message` in `ref`. nil when it went out, else why not.
    @discardableResult
    func react(_ pick: ReactionPick, to message: GroupMessage, in ref: GroupRef) async -> String? {
        guard canSign else { return Self.readOnly }
        let custom = pick.custom
        let content = custom?.content ?? pick.content
        let tags = GroupFrames.reactionTags(ref, messageId: message.id, author: message.senderPubkey,
                                            emojiTag: custom?.tag, content: content)
        guard let (event, frame) = await sign(kind: GroupKinds.reaction, content: content, tags: tags) else {
            return Self.notSigned
        }
        if let reaction = MessageReaction(id: event.id, pubkey: event.pubkey, content: content, tags: tags,
                                          createdAt: Int64(event.createdAt)) {
            states[ref]?.reactions.insert(reaction)
        }
        socket(for: ref.relayURL).publish(frame)
        return nil
    }

    /// Takes back your reaction `reactionId` in `ref`.
    @discardableResult
    func removeReaction(_ reactionId: String, in ref: GroupRef) async -> String? {
        guard canSign else { return Self.readOnly }
        guard let (event, frame) = await sign(kind: GroupKinds.deletion, content: "",
                                              tags: GroupFrames.reactionDeleteTags(ref, reactionId: reactionId)) else {
            return Self.notSigned
        }
        states[ref]?.reactions.delete([reactionId], by: event.pubkey, at: Int64(event.createdAt))
        socket(for: ref.relayURL).publish(frame)
        return nil
    }

    /// Your own reactions on `messageId` (what Remove offers).
    func myReactions(on messageId: String, in ref: GroupRef) -> [MessageReaction] {
        states[ref]?.reactions.mine(on: messageId, me: account) ?? []
    }
}
