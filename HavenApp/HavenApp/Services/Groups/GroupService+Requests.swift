import Foundation

/// Previews of groups we're not in, and join requests waiting for an admin
/// (one-tap join part 1, RESEARCH/NV_ONE_TAP_JOIN_2026_12_04.md).
///
/// - A preview (the group's page, `GroupInfoView`) reads the group's
///   39000-39002 (and 39004), on the group's own socket, and its chat only
///   while the page is open and the group isn't private. Its relay is not added to the sign-in list: NIP-42 signs in
///   only after Join is tapped, never just for looking.
/// - A request the relay took but no admin answered within `GroupJoin.deadline`
///   stays as a "Requested" row (`GroupRequestStore`). Its metadata REQ and a
///   9000 watch stay open; when the relay adds us (a 39002 listing us, or a
///   9000 from the relay or an admin it lists) it becomes the group. Cancel
///   sends a 9022.
/// Android twin: service/groups/GroupService.kt (requests + preview).
extension GroupService {
    // MARK: - Preview

    /// A preview screen opened for `ref`: read its name, photo, admins and members.
    func startPreview(_ ref: GroupRef) {
        guard !account.isEmpty else { return }
        previewing[ref, default: 0] += 1
        watch(ref, content: false)
        followPageChat(ref)
    }

    /// The preview closed: stop reading `ref` unless something else still does.
    func endPreview(_ ref: GroupRef) {
        guard let count = previewing[ref] else { return }
        previewing[ref] = count > 1 ? count - 1 : nil
        followPageChat(ref)
        dropMetadataIfUnused(ref)
    }

    /// One of the account's groups (its rows).
    func isMember(_ ref: GroupRef) -> Bool { entries.contains { $0.ref == ref } }

    /// Starts or stops reading the chat of a group we're not in: read only
    /// while its page is open and its 39000 says it isn't private, and
    /// forgotten when either ends. A group we're in is `apply`'s.
    func followPageChat(_ ref: GroupRef) {
        guard !isMember(ref) else { return }
        if GroupPage.readsChat(isMember: false, isPrivate: states[ref]?.info?.isPrivate, open: previewing[ref] != nil) {
            watch(ref, content: true)
            return
        }
        let reading = subscriptions.filter { $0.value.ref == ref && $0.value.role == .content }.map(\.key)
        guard !reading.isEmpty else { return }
        for id in reading {
            sockets[ref.relayURL]?.unsubscribe(id)
            subscriptions[id] = nil
        }
        guard var state = states[ref] else { return }
        state.timeline = GroupTimeline()
        state.reactions = MessageReactionSet()
        state.removals = GroupRemovals()
        state.loaded = false
        state.older = .loading
        forgetHistory(ref)
        if state.problemRole == .content { state.problem = nil }
        states[ref] = state
    }

    /// Whether `ref`'s metadata REQ must stay open though it isn't a row.
    func keepsMetadata(_ ref: GroupRef) -> Bool {
        previewing[ref] != nil || requested.contains { $0.ref == ref }
    }

    /// The relay's own key for `ref`, once its NIP-11 answered (for Share group's naddr).
    func relayKeyHex(_ ref: GroupRef) -> String? {
        if case .known(let key)? = sockets[ref.relayURL]?.relayKey { return key }
        return nil
    }

    private func dropMetadataIfUnused(_ ref: GroupRef) {
        guard !keepsMetadata(ref), !entries.contains(where: { $0.ref == ref }),
              !pendingJoins.values.contains(where: { $0.ref == ref }) else { return }
        for (id, sub) in subscriptions where sub.ref == ref && sub.role == .metadata {
            sockets[ref.relayURL]?.unsubscribe(id)
            subscriptions[id] = nil
        }
        states[ref] = nil
        closeIdleSockets()
    }

    // MARK: - Requests

    func isRequested(_ ref: GroupRef) -> Bool { requested.contains { $0.ref == ref } }

    /// Opens each waiting request's metadata REQ and its membership watch.
    func watchRequests() {
        for request in requested {
            watch(request.ref, content: false)
            guard requestWatches[request.ref] == nil else { continue }
            let id = subId("gr")
            subscriptions[id] = (request.ref, .joinWatch)
            requestWatches[request.ref] = id
            socket(for: request.ref.relayURL).subscribe(id, filters: [
                GroupFrames.membershipFilter(request.ref, member: account, since: request.requestedAt - 30),
            ])
        }
    }

    /// Keeps `ref` as a "Requested" row.
    func addRequest(_ ref: GroupRef, name: String?) {
        guard !account.isEmpty else { return }
        var store = GroupRequestStore.load(account: account)
        store.add(ref, at: Int(Date().timeIntervalSince1970), name: name)
        GroupRequestStore.save(store, account: account)
        requested = store.requests
        updateRelayKeys()
        watchRequests()
    }

    /// Takes `ref`'s request off this device (the relay isn't told).
    func forgetRequestRecord(_ ref: GroupRef) {
        guard isRequested(ref) else { return }
        var store = GroupRequestStore.load(account: account)
        store.remove(ref)
        GroupRequestStore.save(store, account: account)
        requested = store.requests
        if let id = requestWatches.removeValue(forKey: ref) {
            sockets[ref.relayURL]?.unsubscribe(id)
            subscriptions[id] = nil
        }
        updateRelayKeys()
        dropMetadataIfUnused(ref)
    }

    /// Cancel request: a 9022 to the relay, then the row goes. A refusal
    /// keeps the row and returns the reason (`forgetRequestRecord` removes it anyway).
    func cancelRequest(_ ref: GroupRef) async -> GroupSend.State {
        let gen = generation
        let result = await publishAction(kind: GroupKinds.leaveRequest, tags: GroupFrames.leaveTags(ref), ref: ref)
        if gen == generation, result == .sent { forgetRequestRecord(ref) }
        return result
    }

    /// The relay added us to a group we asked to join: the row becomes the group.
    /// Same trust rule as a join (`GroupRouting.confirmsJoin`); an untrusted
    /// 9000 is ignored here, since the relay's 39002 follows it.
    func confirmRequest(_ event: GroupWireEvent, ref: GroupRef) {
        guard isRequested(ref), !pendingJoins.values.contains(where: { $0.ref == ref }),
              GroupRouting.confirmsJoin(event, ref: ref, member: account, admins: states[ref]?.admins,
                                        relayKey: sockets[ref.relayURL]?.relayKey ?? .unknown) else { return }
        let name = states[ref]?.info?.name ?? requested.first { $0.ref == ref }?.name
        var store = GroupListStore.load(account: account)
        store.joined(GroupList10009.Entry(ref: ref, name: name))
        GroupListStore.save(store, account: account)
        forgetRequestRecord(ref)
        apply(store.shown)
        reopen(ref)
        writeList()
    }
}
