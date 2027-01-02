import Foundation

/// Sending to a group: chat messages, joins and leaves. Each is signed as
/// the account the action started under, and refused if that account is
/// gone by the time the signer answers (the `DMChatAccountGuard` rule). Each
/// ends in a state you can see: sent, or failed with the relay's reason, no
/// connection, or no answer in time. Never a bubble that just stays there.
extension GroupService {
    static let readOnly = "This account can't sign, so it can only read groups."
    static let notSigned = "Not signed."

    var canSign: Bool { !account.isEmpty && !FeedService.activeAccountIsReadOnly }

    // MARK: - Chat

    /// Signs and sends a chat message (`extraTags`: a photo's `imeta`). nil when it went out (its bubble is
    /// in `outgoing`); otherwise why nothing was sent. `lock`: the account that tapped Send; both
    /// accounts may be in the group, so being a member isn't enough (ChatSendLock).
    @discardableResult
    func send(_ text: String, to ref: GroupRef, extraTags: [[String]] = [], lock: ChatSendLock) async -> String? {
        guard mayGo(lock) else { return ChatAccountChanged.message }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        guard canSign else { return Self.readOnly }
        guard entries.contains(where: { $0.ref == ref }) else { return "You're not in this group." }
        guard let (event, frame) = await sign(kind: GroupKinds.chat, content: body,
                                                 tags: GroupFrames.chatTags(ref, mentioning: body, me: account) + extraTags) else {
            guard mayGo(lock) else { return ChatAccountChanged.message }
            return Self.notSigned
        }
        outgoing[event.id] = Outgoing(id: event.id, ref: ref, text: body, createdAt: event.createdAt,
                                      tags: event.tags, frame: frame, state: .sending)
        keepUnsent()
        transmit(event.id)
        return nil
    }

    /// Sends a failed message again: the same signed event, so a relay that
    /// did get it the first time answers `duplicate:` and it shows as sent.
    func retry(_ id: String) {
        guard var item = outgoing[id], case .failed = item.state else { return }
        item.state = .sending
        outgoing[id] = item
        transmit(id)
    }

    /// Drops a failed message from the chat.
    func discard(_ id: String) {
        guard let item = outgoing[id], case .failed = item.state else { return }
        outgoing[id] = nil
        keepUnsent()
    }

    private func transmit(_ id: String) {
        guard let item = outgoing[id] else { return }
        let socket = socket(for: item.ref.relayURL)
        var machine = GroupSend(eventId: id)
        guard socket.publish(item.frame) else {
            settle(id, machine.disconnected())
            return
        }
        machines[id] = machine
        sendAttempts[id, default: 0] += 1
        let attempt = sendAttempts[id], gen = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(GroupSend.deadline * 1_000_000_000))
            // Only this attempt's deadline: a retry has its own.
            guard let self, gen == self.generation, self.sendAttempts[id] == attempt,
                  var m = self.machines[id], let next = m.expire() else { return }
            self.machines[id] = m
            self.settle(id, next)
        }
    }

    private func settle(_ id: String, _ state: GroupSend.State?) {
        guard let state, var item = outgoing[id] else { return }
        switch state {
        case .sent:
            let event = GroupWireEvent(id: id, pubkey: account, createdAt: item.createdAt, kind: GroupKinds.chat,
                                       tags: item.tags.isEmpty ? GroupFrames.chatTags(item.ref) : item.tags, content: item.text)
            // In the chat now, whether or not the relay echoes it back.
            if let message = GroupMessage(event: event, ref: item.ref, me: account) {
                states[item.ref]?.timeline.insert(message)
            }
            outgoing[id] = nil
            keepUnsent()
            machines[id] = nil
            sendAttempts[id] = nil
        case .failed:
            // Failed is final for this attempt: it must not go out later
            // (outbox, or a sign-in resend). Try again sends it anew.
            sockets[item.ref.relayURL]?.withdraw(item.frame, id: id)
            item.state = state
            outgoing[id] = item
            keepUnsent()
            machines[id] = nil
        case .sending:
            break
        }
    }

    // MARK: - Join

    /// Asks `ref`'s relay to let us in (kind 9021, with `code` if given), and
    /// waits until it both takes the request and adds us. Only then is the
    /// group added to the rows. A refusal returns the relay's reason and saves nothing.
    func join(_ ref: GroupRef, code: String?) async -> GroupJoin.State {
        guard canSign else { return .failed(Self.readOnly) }
        // Always ask, even for a row we have: the saved list can be ahead of
        // the relay (removed, or a reset relay). A member gets `duplicate:`.
        let gen = generation
        cancelledJoins.remove(ref)
        joiningRelays[ref.relayURL, default: 0] += 1
        updateRelayKeys()
        watch(ref, content: false)
        let watchId = subId("gj")
        subscriptions[watchId] = (ref, .joinWatch)
        socket(for: ref.relayURL).subscribe(watchId, filters: [
            GroupFrames.membershipFilter(ref, member: account, since: Int(Date().timeIntervalSince1970) - 30),
        ])

        let result: GroupJoin.State
        if let (event, frame) = await sign(kind: GroupKinds.joinRequest, content: "", tags: GroupFrames.joinTags(ref, code: code)),
           gen == generation, !cancelledJoins.contains(ref) {
            result = await withCheckedContinuation { continuation in
                pendingJoins[event.id] = PendingJoin(ref: ref, machine: GroupJoin(eventId: event.id), watch: watchId,
                                                     frame: frame, continuation: continuation)
                if !socket(for: ref.relayURL).publish(frame) {
                    finishJoin(event.id) { $0.disconnected() }
                    return
                }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(GroupJoin.deadline * 1_000_000_000))
                    guard let self, gen == self.generation else { return }
                    self.finishJoin(event.id) { $0.expire() }
                }
            }
        } else if gen == generation, cancelledJoins.contains(ref) {
            result = .failed(Self.joinCancelled)
        } else {
            result = gen == generation ? .failed(Self.notSigned) : .failed(Self.accountChanged)
        }
        guard gen == generation else { return result }
        cancelledJoins.remove(ref)
        if !pendingJoins.values.contains(where: { $0.ref == ref }) { heldPutUsers[ref] = nil }
        sockets[ref.relayURL]?.unsubscribe(watchId)
        subscriptions[watchId] = nil
        joiningRelays[ref.relayURL, default: 1] -= 1
        if joiningRelays[ref.relayURL] == 0 { joiningRelays[ref.relayURL] = nil }
        var store = GroupListStore.load(account: account)
        if result == .joined {
            store.joined(GroupList10009.Entry(ref: ref, name: states[ref]?.info?.name))
            GroupListStore.save(store, account: account)
            forgetRequestRecord(ref)
            reopen(ref)
            writeList()
        } else if result == .waiting {
            // A closed group took the request: a "Requested" row until an admin answers.
            addRequest(ref, name: states[ref]?.info?.name)
        }
        apply(store.shown)
        return result
    }

    static let joinCancelled = "You cancelled the join."

    /// The join screen closed: stop asking `ref`'s relay. The request is
    /// taken back if it hasn't gone out, and the relay drops out of the
    /// sign-in list (and its socket closes) unless a group we're in uses it.
    func cancelJoin(_ ref: GroupRef) {
        guard joiningRelays[ref.relayURL] != nil else { return }
        cancelledJoins.insert(ref)
        for (id, p) in pendingJoins where p.ref == ref {
            finishJoin(id) { _ in .failed(Self.joinCancelled) }
        }
    }

    /// The relay added us (a 9000 naming us, or a 39002 listing us).
    /// A 9000 counts only from the relay or an admin it lists
    /// (`GroupRouting.confirmsJoin`); one we can't trust yet is held and
    /// checked again when the 39001 or the relay's key comes in.
    func confirmJoins(_ event: GroupWireEvent, ref: GroupRef) {
        guard GroupFrames.confirmsMember(event, ref: ref, member: account),
              pendingJoins.values.contains(where: { $0.ref == ref }) else { return }
        let relayKey = sockets[ref.relayURL]?.relayKey ?? .unknown
        guard GroupRouting.confirmsJoin(event, ref: ref, member: account,
                                        admins: states[ref]?.admins, relayKey: relayKey) else {
            var held = heldPutUsers[ref, default: []]
            if held.count >= 20 { held.removeFirst() }
            if !held.contains(event) { held.append(event) }
            heldPutUsers[ref] = held
            return
        }
        for (id, p) in pendingJoins where p.ref == ref {
            finishJoin(id) { $0.memberConfirmed() }
        }
    }

    /// Feeds the join `id` one step; resumes its caller once it is decided.
    func finishJoin(_ id: String, _ step: (inout GroupJoin) -> GroupJoin.State?) {
        guard var p = pendingJoins[id] else { return }
        let next = step(&p.machine)
        pendingJoins[id] = p
        switch next {
        case .joined?, .waiting?, .failed?:
            pendingJoins[id] = nil
            // A failed join must not reach the relay later (it would add us).
            if case .failed? = next { sockets[p.ref.relayURL]?.withdraw(p.frame, id: id) }
            p.continuation.resume(returning: next!)
        default:
            break
        }
    }

    // MARK: - Leave

    /// Sends a kind 9022 and, once the relay takes it, removes the row.
    /// A refusal returns the reason and keeps the row (`forget` removes it anyway).
    func leave(_ ref: GroupRef) async -> GroupSend.State {
        let gen = generation
        let result = await publishAction(kind: GroupKinds.leaveRequest, tags: GroupFrames.leaveTags(ref), ref: ref)
        if gen == generation, result == .sent { forget(ref) }
        return result
    }

    /// Signs a moderation event (a leave, an admin's 9002) and waits for the
    /// relay's OK: sent, or failed with its reason, no connection, or no
    /// answer in time. A failed one is withdrawn so it can't go out later.
    /// `onAskSigner`: only a Create tap passes it (`GroupService+CreateSignIn`).
    func publishAction(kind: Int, tags: [[String]], ref: GroupRef, onAskSigner: (() -> Void)? = nil) async -> GroupSend.State {
        await publishAction(kind: kind, ref: ref, onAskSigner: onAskSigner) { tags }
    }

    /// The same, with the tags built only once it is this event's turn
    /// (after the one-per-second wait), so a 9002 starts from the newest
    /// 39000 (`GroupService+Admin.publishEdit`). nil tags: not sent.
    func publishAction(kind: Int, ref: GroupRef, onAskSigner: (() -> Void)? = nil,
                       tags build: () -> [[String]]?) async -> GroupSend.State {
        guard canSign else { return .failed(Self.readOnly) }
        let gen = generation
        let moderation = GroupAdmin.isModerationKind(kind)
        if moderation {
            // One per group per second: pyramid and relay29 stamp the 39000
            // with the change's created_at, and a tie keeps the first. The
            // second is taken before the wait, so two waiting calls get
            // different seconds (Tron, #3019).
            let now = Date().timeIntervalSince1970
            let slot = GroupAdmin.nextAdminSecond(now: now, lastAdminSecond: lastAdminSecond[ref])
            lastAdminSecond[ref] = slot
            let wait = TimeInterval(slot) - now
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64((wait + 0.05) * 1_000_000_000)) }
            guard gen == generation else { return .failed(Self.accountChanged) }
        }
        defer {
            if moderation, gen == generation {
                lastAdminSecond[ref] = max(lastAdminSecond[ref] ?? 0, Int(Date().timeIntervalSince1970))
            }
        }
        guard let tags = build() else { return .failed(Self.detailsNotLoaded) }
        guard let (event, frame) = await sign(kind: kind, content: "", tags: tags),
              gen == generation else {
            return .failed(gen == generation ? Self.notSigned : Self.accountChanged)
        }
        return await withCheckedContinuation { continuation in
            pendingLeaves[event.id] = PendingLeave(ref: ref, machine: GroupSend(eventId: event.id,
                                                                                duplicateIsSent: kind != GroupAdmin.createGroupKind),
                                                   frame: frame,
                                                   continuation: continuation,
                                                   signIn: onAskSigner == nil ? nil : GroupCreateSignIn(),
                                                   onAskSigner: onAskSigner)
            if !socket(for: ref.relayURL).publish(frame) {
                finishLeave(event.id) { $0.disconnected() }
                return
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(GroupSend.deadline * 1_000_000_000))
                guard let self, gen == self.generation else { return }
                // The signer was asked: `waitForSignIn` ends it instead.
                if self.pendingLeaves[event.id]?.signIn?.asked == true { return }
                self.finishLeave(event.id) { $0.expire() }
            }
        }
    }

    func finishLeave(_ id: String, _ step: (inout GroupSend) -> GroupSend.State?) {
        guard var p = pendingLeaves[id] else { return }
        guard let next = step(&p.machine) else { pendingLeaves[id] = p; return }
        pendingLeaves[id] = nil
        // A failed leave must not reach the relay later (it would take us out, row kept).
        if case .failed = next { sockets[p.ref.relayURL]?.withdraw(p.frame, id: id) }
        p.continuation.resume(returning: next)
    }

    /// Removes the row on this device without asking the relay.
    func forget(_ ref: GroupRef) {
        var store = GroupListStore.load(account: account)
        store.left(ref)
        GroupListStore.save(store, account: account)
        outgoing = outgoing.filter { $0.value.ref != ref }
        keepUnsent()
        apply(store.shown)
        writeList()
    }

    // MARK: - Answers and signing

    /// An OK for one of our sends, joins or leaves. `auth-required:` waits
    /// only while the socket is signing in to send it again.
    func answered(_ answer: GroupFrames.Answer, on socket: GroupSocket) {
        guard case let .ok(id, _, _) = answer else { return }
        // Only the relay the join, leave or message went to may answer it.
        let resend = socket.awaitsAuthRetry(id)
        if let p = pendingJoins[id] {
            guard GroupRouting.owns(p.ref, socket.url) else { return }
            finishJoin(id) { $0.record(answer, willResend: resend) }
        } else if let p = pendingLeaves[id] {
            guard GroupRouting.owns(p.ref, socket.url) else { return }
            if askSignerForCreate(id, answer: answer, willResend: resend, on: socket) { return }
            finishLeave(id) { $0.record(answer, willResend: resend) }
        } else if var m = machines[id], let item = outgoing[id], GroupRouting.owns(item.ref, socket.url) {
            let next = m.record(answer, willResend: resend)
            machines[id] = m
            settle(id, next)
        }
    }

    /// Signs as the account this action started under; nil if the signer
    /// declined or the account changed meanwhile. Returns the event and its EVENT frame.
    func sign(kind: Int, content: String, tags: [[String]]) async -> (GroupWireEvent, String)? {
        let me = account
        guard let signed = await NostrService.shared.signEventAsync(kind: kind, content: content, tags: tags),
              me == account, ConfigService.shared.activeAccountHexPubkey == me,
              signed.pubkey == me, signed.kind == kind, signed.tags == tags, signed.content == content else { return nil }
        let dict: [String: Any] = ["id": signed.id, "pubkey": signed.pubkey, "created_at": signed.created_at,
                                   "kind": signed.kind, "tags": signed.tags, "content": signed.content, "sig": signed.sig]
        guard NostrEventVerifier.isValid(dict), let frame = GroupSocket.frame(["EVENT", dict]) else { return nil }
        return (GroupWireEvent(id: signed.id, pubkey: signed.pubkey, createdAt: Int(signed.created_at),
                               kind: signed.kind, tags: signed.tags, content: signed.content), frame)
    }
}
