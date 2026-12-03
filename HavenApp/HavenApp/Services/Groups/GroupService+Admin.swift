import Foundation

/// Creating a group and the admin tools (Logen 2026-12-03 "do it all in
/// vault"). Each action is signed as the active account and waits for the
/// relay's OK (`publishAction`): nil when the relay took it, otherwise the
/// relay's own reason (a non-creator sees "Only this relay's admins can
/// create groups"). The screen changes once the relay's next 39000-39002
/// say so; deletes also leave the chat at once. Events: `GroupAdmin`.
/// Android twin: service/groups/GroupService+Admin.kt.
extension GroupService {
    /// What a create ended in.
    enum CreateResult: Equatable {
        case created(GroupRef)
        /// The relay made the group (9007) but refused its details (9002):
        /// it is in the list, named by its id until an admin edits it.
        case createdWithoutDetails(GroupRef, String)
        case failed(String)
    }

    /// Makes a group on `relay`: a 9007, then a full 9002 with `details`.
    /// The group joins the account's list only once the relay took the 9007.
    func createGroup(relay: String, details: GroupAdmin.Details) async -> CreateResult {
        guard canSign else { return .failed(Self.readOnly) }
        let ref: GroupRef
        switch GroupRef.make(relay: relay, groupId: GroupAdmin.newGroupId(), allowLoopbackWS: Self.allowLoopback) {
        case .success(let made): ref = made
        case .failure(let error): return .failed(GroupJoinSheet.explain(error))
        }
        let gen = generation
        // Signed in to like a join in progress, so a relay that asks for
        // AUTH before writes gets it.
        joiningRelays[ref.relayURL, default: 0] += 1
        updateRelayKeys()
        defer {
            if gen == generation {
                joiningRelays[ref.relayURL, default: 1] -= 1
                if joiningRelays[ref.relayURL] == 0 { joiningRelays[ref.relayURL] = nil }
                updateRelayKeys()
                closeIdleSockets()
            }
        }
        let made = await publishAction(kind: GroupAdmin.createGroupKind, tags: GroupAdmin.createTags(ref), ref: ref)
        guard gen == generation else { return .failed(Self.accountChanged) }
        guard made == .sent else { return .failed(Self.why(made)) }

        var store = GroupListStore.load(account: account)
        store.joined(GroupList10009.Entry(ref: ref, name: details.name.isEmpty ? nil : details.name))
        GroupListStore.save(store, account: account)
        apply(store.shown)
        writeList()

        let tags = GroupAdmin.editTags(ref, details: details, current: nil) ?? []
        let edited = await publishAction(kind: GroupAdmin.editMetadataKind, tags: tags, ref: ref)
        guard gen == generation else { return .failed(Self.accountChanged) }
        // Asked again now the relay has the group and lists us.
        reopen(ref)
        return edited == .sent ? .created(ref) : .createdWithoutDetails(ref, Self.why(edited))
    }

    /// Name, about, photo and open/closed in one full 9002 on top of the
    /// group's current 39000.
    func editGroup(_ ref: GroupRef, details: GroupAdmin.Details) async -> String? {
        guard let current = states[ref]?.metadataTags,
              let tags = GroupAdmin.editTags(ref, details: details, current: current) else {
            return "The group's details haven't loaded yet."
        }
        return Self.outcome(await publishAction(kind: GroupAdmin.editMetadataKind, tags: tags, ref: ref))
    }

    /// Invite only on or off: the same full 9002 with only `closed` changed.
    func setInviteOnly(_ ref: GroupRef, _ on: Bool) async -> String? {
        var details = GroupAdmin.details(from: states[ref]?.info, ref: ref)
        details.closed = on
        return await editGroup(ref, details: details)
    }

    func removeMember(_ member: String, from ref: GroupRef) async -> String? {
        Self.outcome(await publishAction(kind: GroupKinds.removeUser,
                                         tags: GroupAdmin.removeMemberTags(ref, member: member), ref: ref))
    }

    /// Deletes a message for everyone (9005); it leaves the chat once the relay takes it.
    func deleteMessage(_ messageId: String, in ref: GroupRef) async -> String? {
        let result = Self.outcome(await publishAction(kind: GroupAdmin.deleteEventKind,
                                                      tags: GroupAdmin.deleteMessageTags(ref, messageId: messageId), ref: ref))
        if result == nil { states[ref]?.timeline.remove([messageId]) }
        return result
    }

    /// Makes an invite code (9009). Returns the code, or why not.
    func makeInvite(_ ref: GroupRef) async -> Result<String, InviteFailure> {
        let code = GroupAdmin.newInviteCode()
        if let why = Self.outcome(await publishAction(kind: GroupAdmin.createInviteKind,
                                                      tags: GroupAdmin.inviteTags(ref, code: code), ref: ref)) {
            return .failure(InviteFailure(reason: why))
        }
        return .success(code)
    }

    struct InviteFailure: Error, Equatable { let reason: String }

    /// Deletes the group on its relay (9008); once taken, it leaves the list.
    func deleteGroup(_ ref: GroupRef) async -> String? {
        let gen = generation
        let result = Self.outcome(await publishAction(kind: GroupAdmin.deleteGroupKind,
                                                      tags: GroupAdmin.deleteGroupTags(ref), ref: ref))
        if result == nil, gen == generation { forget(ref) }
        return result
    }

    /// A 9005 in the chat REQ: messages the relay or an admin deleted leave the chat.
    func receiveModeration(_ event: GroupWireEvent, ref: GroupRef) {
        let ids = GroupAdmin.deletedIds(by: event, ref: ref, admins: states[ref]?.admins,
                                        relayKey: sockets[ref.relayURL]?.relayKey ?? .unknown)
        states[ref]?.timeline.remove(ids)
    }

    private static func outcome(_ state: GroupSend.State) -> String? {
        state == .sent ? nil : why(state)
    }

    private static func why(_ state: GroupSend.State) -> String {
        if case .failed(let reason) = state { return reason }
        return notSigned
    }
}
