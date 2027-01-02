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
    /// `onAskSigner`: the relay wants a sign-in and the signer app is being
    /// asked for it (`GroupService+CreateSignIn`); the sheet says so.
    func createGroup(relay: String, details: GroupAdmin.Details, onAskSigner: (() -> Void)? = nil) async -> CreateResult {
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
        let made = await publishAction(kind: GroupAdmin.createGroupKind, tags: GroupAdmin.createTags(ref), ref: ref,
                                       onAskSigner: onAskSigner ?? {})
        guard gen == generation else { return .failed(Self.accountChanged) }
        guard made == .sent else { return .failed(Self.why(made)) }

        var store = GroupListStore.load(account: account)
        store.joined(GroupList10009.Entry(ref: ref, name: details.name.isEmpty ? nil : details.name))
        GroupListStore.save(store, account: account)
        apply(store.shown)
        if details.closed { createdClosed.insert(ref) }
        writeList()

        let tags = GroupAdmin.editTags(ref, details: details, current: nil) ?? []
        let edited = await publishAction(kind: GroupAdmin.editMetadataKind, tags: tags, ref: ref)
        guard gen == generation else { return .failed(Self.accountChanged) }
        // Asked again now the relay has the group and lists us.
        reopen(ref)
        return edited == .sent ? .created(ref) : .createdWithoutDetails(ref, Self.why(edited))
    }

    static let detailsNotLoaded = "The group's details haven't loaded yet."

    /// Name, about, photo and open/closed in one full 9002 on top of the
    /// group's current 39000.
    func editGroup(_ ref: GroupRef, details: GroupAdmin.Details) async -> String? {
        await publishEdit(ref) { current in GroupAdmin.editTags(ref, details: details, current: current) }
    }

    /// Invite only on or off: the same full 9002 with only `closed` changed,
    /// built from the group's fields as they are when it goes out.
    func setInviteOnly(_ ref: GroupRef, _ on: Bool) async -> String? {
        await publishEdit(ref) { [weak self] current in
            var details = GroupAdmin.details(from: self?.states[ref]?.info, ref: ref)
            details.closed = on
            return GroupAdmin.editTags(ref, details: details, current: current)
        }
    }

    /// Sends a 9002 built by `build` from the group's newest 39000 tags.
    /// One edit per group at a time: the next is built only after the last
    /// one's new 39000 came back (or 3 s passed), because the relay replaces
    /// the whole 39000 and an edit built from an older copy would undo the
    /// one before it (Tron, #3019). Also used by the voice room switch.
    func publishEdit(_ ref: GroupRef, build: @escaping ([[String]]) -> [[String]]?) async -> String? {
        let previous = editTails[ref]
        let gen = generation
        // Returns why it failed (nil when sent) and the second it was built
        // in: a 39000 stamped at or after it is this edit's or newer.
        let mine = Task { @MainActor [weak self] () -> (String?, Int) in
            await previous?.value
            guard let self, gen == self.generation else { return (Self.accountChanged, 0) }
            var builtAt = 0
            let result = await self.publishAction(kind: GroupAdmin.editMetadataKind, ref: ref) { [weak self] in
                builtAt = Int(Date().timeIntervalSince1970)
                guard let current = self?.states[ref]?.metadataTags else { return nil }
                return build(current)
            }
            return (result == .sent ? nil : Self.why(result), builtAt)
        }
        // The next edit waits for this one, then for the relay's new 39000.
        editTails[ref] = Task { @MainActor [weak self] in
            let (failure, builtAt) = await mine.value
            guard failure == nil else { return }
            for _ in 0..<30 {
                guard let self, gen == self.generation, (self.states[ref]?.metadataAt ?? 0) < builtAt else { return }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        return await mine.value.0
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

    /// The relay's member list; one that drops this account means it was taken out.
    func receiveMembers(_ list: [GroupMember], at createdAt: Int, ref: GroupRef) {
        guard let state = states[ref], createdAt >= state.membersAt else { return }
        states[ref]?.members = list
        states[ref]?.membersAt = createdAt
        if GroupRouting.dropsMember(account, before: state.members, after: list) { removedFrom.send(ref) }
    }

    /// A 9001 or 9008. Only a new one counts (`GroupRemovals`).
    func receiveRemoval(_ event: GroupWireEvent, ref: GroupRef) {
        guard let state = states[ref] else { return }
        let ends = GroupRouting.endsMembership(event, ref: ref, member: account, admins: state.admins,
                                               relayKey: sockets[ref.relayURL]?.relayKey ?? .unknown)
        if states[ref]?.removals.counts(event.id, loaded: state.loaded, endsMembership: ends) == true { removedFrom.send(ref) }
    }

    private static func outcome(_ state: GroupSend.State) -> String? {
        state == .sent ? nil : why(state)
    }

    private static func why(_ state: GroupSend.State) -> String {
        if case .failed(let reason) = state { return reason }
        return notSigned
    }
}
