import Foundation

/// Which group a relay's frame may touch (Tron on Android #2946). Every
/// group relay gets its own socket, but subscription ids and event ids are
/// ours, not the relay's: a relay that sends a frame under another relay's
/// sub id (or an OK for another relay's send) must not reach that group.
/// So a frame counts only from the relay its sub, send or join went to, and
/// a group's own state (39000-39002) only when the relay's own key signed it.
/// Pure, so `MediaLogicTests` compiles it. Android twin: service/groups/GroupService.kt.
enum GroupSubRole: Equatable {
    case content, metadata, joinWatch
    /// One page of older messages, and the reactions to it (GroupService+Older).
    case older, olderReactions

    /// Whether a relay's answer to `answered` ends the warning its refusal of
    /// `refused` put up. Only the same request counts: a private group's
    /// details can load while its messages are still refused.
    static func recovers(refused: GroupSubRole?, answered: GroupSubRole) -> Bool { refused == answered }
}

/// Which 9001s and 9008s are new. What the relay had stored when the group was
/// opened may be from an earlier stay, and it comes again after every
/// reconnect. It is remembered before anyone asks who signed it: that early,
/// the relay's key and the admin list usually aren't in yet.
struct GroupRemovals: Equatable {
    private var seen = Set<String>()

    /// Whether this one takes you out now. `loaded`: the stored events are all in.
    mutating func counts(_ id: String, loaded: Bool, endsMembership: Bool) -> Bool {
        guard loaded else { seen.insert(id); return false }
        return endsMembership && seen.insert(id).inserted
    }
}

enum GroupRouting {
    /// The group and role of sub `id`, if `relayURL` (the socket the frame
    /// came in on) is the relay that sub was sent to; nil otherwise.
    static func route(_ id: String, from relayURL: String,
                      in subscriptions: [String: (ref: GroupRef, role: GroupSubRole)]) -> (ref: GroupRef, role: GroupSubRole)? {
        guard let sub = subscriptions[id], owns(sub.ref, relayURL) else { return nil }
        return sub
    }

    /// An OK (or anything else) about `ref` counts only from `ref`'s own relay.
    static func owns(_ ref: GroupRef, _ relayURL: String) -> Bool {
        ref.relayURL == relayURL
    }

    /// The relay's own key, from its NIP-11 `pubkey`.
    enum RelayKey: Equatable {
        /// Not asked yet, or the answer is on its way.
        case unknown
        case known(String)
        /// The relay didn't answer or names no valid key: its 39000-39002 are never trusted.
        case none
    }

    enum Verdict: Equatable { case accept, wait, drop }

    /// Group metadata, admins, members and voice participants (39000-39002, 39004) are the relay's
    /// word, so they count only when the relay's key signed them; a 39002
    /// signed by anyone else could fake a "Joined". Other kinds pass.
    static func verdict(for event: GroupWireEvent, relayKey: RelayKey) -> Verdict {
        guard isRelayState(event.kind) else { return .accept }
        switch relayKey {
        case .unknown: return .wait
        case .none: return .drop
        case .known(let key): return event.pubkey == key ? .accept : .drop
        }
    }

    /// Whether `event` tells us `member` is in `ref`'s group. A 39002 is
    /// the relay's own list (`verdict` already checked its key). A 9000 is
    /// one person adding another, so it counts only when the relay signed
    /// it or an admin the relay itself lists (its 39001) did; anyone else's
    /// 9000 leaves the join pending. `admins` nil: no 39001 yet.
    static func confirmsJoin(_ event: GroupWireEvent, ref: GroupRef, member: String,
                             admins: [GroupMember]?, relayKey: RelayKey) -> Bool {
        guard GroupFrames.confirmsMember(event, ref: ref, member: member) else { return false }
        guard event.kind == GroupKinds.putUser else { return true }
        if case .known(let key) = relayKey, event.pubkey == key { return true }
        return admins?.contains { $0.pubkey == event.pubkey } == true
    }

    /// Whether `event` ends `member`'s place in `ref`'s group: a 9001 naming
    /// them or a 9008 deleting the group, from the relay or an admin it lists.
    static func endsMembership(_ event: GroupWireEvent, ref: GroupRef, member: String,
                               admins: [GroupMember]?, relayKey: RelayKey) -> Bool {
        guard event.firstTagValue("h") == ref.groupId else { return false }
        switch event.kind {
        case GroupKinds.removeUser:
            guard event.tags.contains(where: { $0.count >= 2 && $0[0] == "p" && $0[1].lowercased() == member.lowercased() })
            else { return false }
        case GroupAdmin.deleteGroupKind: break
        default: return false
        }
        if case .known(let key) = relayKey, event.pubkey == key { return true }
        return admins?.contains { $0.pubkey == event.pubkey } == true
    }

    /// Whether the relay's new member list drops `member`, who was on the one
    /// before. A list that never named them says nothing: some relays leave people out.
    static func dropsMember(_ member: String, before: [GroupMember]?, after: [GroupMember]) -> Bool {
        let me = member.lowercased()
        return before?.contains { $0.pubkey == me } == true && !after.contains { $0.pubkey == me }
    }

    /// 39004 (who is live in the voice room) is the relay's word too: a
    /// stranger's 39004 could show faces in a room they aren't in.
    static func isRelayState(_ kind: Int) -> Bool {
        kind == GroupKinds.metadata || kind == GroupKinds.admins || kind == GroupKinds.members
            || kind == GroupKinds.livekitParticipants
    }

    /// The relay's key from a NIP-11 document: `self` (the NIP-29 signing key) first, then `pubkey`.
    /// Lowercased; the first field that is 64 hex wins (same rule as Android's GroupRelayIdentity.keyOf).
    static func relayKey(fromInfo data: Data?) -> RelayKey {
        guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .none }
        for field in ["self", "pubkey"] {
            if let key = (obj[field] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               GroupWireEvent.isHex64(key) { return .known(key) }
        }
        return .none
    }
}
