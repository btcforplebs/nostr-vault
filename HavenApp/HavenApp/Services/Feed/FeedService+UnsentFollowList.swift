import Foundation

/// A follow list signed here (a follow, restore, merge or nuclear unfollow)
/// until a relay takes it: remembered (UnsentFollowLists), built on by the
/// next edit, and sent again quietly. Before every send but the first, the
/// relays are asked for a newer list from another device; one found stops it.
extension FeedService {
    /// The loop sending each account's list: a new one ends the one before.
    @MainActor private static var sendTurns: [String: Int] = [:]
    /// When that loop started: a tap, Send again or launch.
    @MainActor private static var sendStarts: [String: Date] = [:]

    /// Remembers `event`, just signed on `base`, before it is first sent.
    /// `tap`: a follow or unfollow.
    @MainActor
    static func rememberContactList(_ event: NostrEvent, owner: String, on base: NostrEvent?, tap: Bool) {
        let unsent = UnsentFollowLists.shared
        unsent.save(UnsentList(event, on: base, was: unsent.last(for: owner), tap: tap), for: owner)
        lastSignedContactList[owner] = event
    }

    /// The newest follow list signed here that an edit may build on, given
    /// the newest one the relays sent (`seen`). Nil when another device's
    /// list replaced the unsent one: the edit goes onto theirs, with any
    /// unsent taps (`withUnsentTaps`). A restore, merge or nuclear is set
    /// aside, and so are taps a relay may have (UnsentList.inDoubt).
    @MainActor
    static func heldContactList(_ owner: String, seen: NostrEvent?) -> NostrEvent? {
        UnsentFollowLists.shared.seen(seen, for: owner)
        let unsent = UnsentFollowLists.shared.list(for: owner)
        if let unsent, unsent.isReplaced(by: seen) {
            if unsent.tappedFrom == nil || unsent.inDoubt { giveUp(unsent, owner: owner) }
            return nil
        }
        return lastSignedContactList[owner] ?? unsent?.event
    }

    /// Whether an edit should look again a little later: another device
    /// replaced taps whose relays haven't all answered yet, so whether those
    /// can go on top isn't known.
    @MainActor
    static func awaitsTapAnswer(_ owner: String, seen: NostrEvent?) -> Bool {
        guard let unsent = UnsentFollowLists.shared.list(for: owner) else { return false }
        return unsent.tappedFrom != nil && unsent.isReplaced(by: seen) && UnsentFollowLists.shared.awaitsAnswer(for: owner)
    }

    /// The tags an edit on `newest` starts from (`tags`, or its own), with the
    /// taps no relay took yet put on top when another device made `newest`.
    @MainActor
    static func withUnsentTaps(_ newest: NostrEvent?, tags: [[String]]? = nil, owner: String) -> [[String]] {
        let tags = tags ?? newest?.tags ?? []
        return UnsentFollowLists.shared.list(for: owner)?.puttingTaps(on: newest, tags: tags) ?? tags
    }

    /// The date an edit on `newest` must be later than: an unsent list it
    /// replaces is in the vault, which may still send it.
    @MainActor
    static func newestDate(_ newest: NostrEvent, owner: String) -> Int64 {
        let unsent = UnsentFollowLists.shared.last(for: owner)?.event.created_at ?? 0
        let usable = unsent < Int64(Date().timeIntervalSince1970) + ListMerge.maxSkew
        return max(newest.created_at, usable ? unsent : 0)
    }

    /// Sends a list the vault just took, from a restore, merge or nuclear
    /// unfollow, and waits for the relays. One that isn't sent yet goes on
    /// being sent again.
    @MainActor
    static func sendNewContactList(_ event: NostrEvent, on base: NostrEvent?) async -> UnsentList.State {
        rememberContactList(event, owner: event.pubkey, on: base, tap: false)
        _ = await sendAndWait(event)
        // Not the answer to this one send: a follow made meanwhile may have
        // carried it out, or found another device's newer list.
        let state = UnsentFollowLists.shared.state(of: event, for: event.pubkey)
        if case .replaced = state { await FeedService.shared.refreshContactList() }
        return state
    }

    /// The person's Send again.
    @MainActor
    static func sendContactListAgain(_ asked: UnsentList) async -> UnsentList.SendAgain {
        let owner = asked.event.pubkey
        let lists = UnsentFollowLists.shared
        guard NostrService.isActiveAccount(owner) else { return .otherAccount }
        // A follow made since was built on it: that one holds both.
        let list: UnsentList
        switch lists.state(of: asked.event, for: owner) {
        case .sent: return .sent
        case .replaced: return .replaced
        case .notSent(let now): list = now
        }
        let check = await NostrService.shared.checkUnsent(list)
        guard NostrService.isActiveAccount(owner) else { return .otherAccount }
        if lists.list(for: owner)?.event.id == list.event.id {
            switch check {
            case .replaced:
                setAside(list, owner: owner)
                return .replaced
            case .wait:
                // It starts fast again too.
                sendContactList(list.event, owner: owner, attempt: 1)
                return .unknown
            case .send: _ = await sendAndWait(list.event)
            }
        }
        switch lists.state(of: asked.event, for: owner) {
        case .sent: return .sent
        case .replaced: return .replaced
        case .notSent: return .notSent
        }
    }

    /// The account was taken off this device: added again, it starts from
    /// what its relays have.
    @MainActor
    static func forgetUnsentContactList(_ owner: String) {
        UnsentFollowLists.shared.forget(owner)
        lastSignedContactList[owner] = nil
        sendTurns[owner, default: 0] += 1
    }

    /// At launch: every account's unsent list is sent again by itself.
    @MainActor
    static func resumeUnsentContactLists() {
        for owner in ConfigService.shared.allAccountHexes {
            guard lastSignedContactList[owner] == nil,
                  let list = UnsentFollowLists.shared.list(for: owner) else { continue }
            lastSignedContactList[owner] = list.event
            sendContactList(list.event, owner: owner, attempt: 1)
        }
    }

    /// Sends a signed follow list until a relay takes it. Nobody confirming
    /// (slow relays, our own sockets timing out) never rolls it back: the
    /// local relay's blaster may well have delivered it. It is sent again
    /// quietly while it is still the newest list signed here
    /// (FollowSendRetry, Logen 2026-12-03 ee12548d) and no other device has
    /// changed the list since. `attempt` 0 is a first send, with no check.
    /// Without `turn` it is a new loop, at the first pace again.
    /// `onOutcome`: whether a relay took this send.
    @MainActor
    static func sendContactList(_ event: NostrEvent, owner: String, attempt: Int, turn: Int? = nil,
                                onOutcome: (@MainActor (Bool) -> Void)? = nil) {
        if turn == nil { sendStarts[owner] = Date() }
        let turn = turn ?? (sendTurns[owner] ?? 0) + 1
        if attempt > 0, let running = sendTurns[owner], turn < running { return }
        sendTurns[owner] = turn
        /// `checked`: enough relays answered to know what they have.
        let sendLater = { @MainActor (checked: Bool) -> Void in
            guard sendTurns[owner] == turn else { return }
            let next = attempt + 1
            let wait = FollowSendRetry.resendDelay(
                attempt: next, running: Date().timeIntervalSince(sendStarts[owner] ?? Date()), checked: checked,
                required: FeedGuideRequiredStore(store: UserDefaultsTutorialStore()).isRequired(account: owner))
            // Wall time: the other clock stands still while the phone sleeps.
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + wait) {
                MainActor.assumeIsolated { sendContactList(event, owner: owner, attempt: next, turn: turn) }
            }
        }
        let send = { @MainActor in
            let lists = UnsentFollowLists.shared
            lists.sending(event.id, for: owner)
            var answers = RelayAnswers()
            let reach = ProfileReachTracker { _ in }
            reach.onHeard = { answers.hear($0) }
            NostrService.shared.postEvent(event, onBroadcastOutcome: { outcome in
                // Once a relay took it the key has a follow list, and its load
                // must find it. Refused everywhere, it still has none: the pass
                // stays (FreshAccountKeys.settle). Other kinds keep their own.
                FreshAccountKeys.settle(owner, kind: 3, accepted: outcome == .accepted)
                MainActor.assumeIsolated {
                    if outcome == .accepted {
                        lists.taken(event, for: owner)
                    } else {
                        lists.refused(event.id, answers, for: owner)
                    }
                    onOutcome?(outcome == .accepted)
                    if outcome == .refused { sendLater(true) }
                }
            }, reach: reach)
        }
        guard attempt > 0 else { send(); return }
        /// Still the list to send: the newest signed here, not taken yet.
        let waiting = { @MainActor () -> UnsentList? in
            guard sendTurns[owner] == turn,
                  FollowSendRetry.resends(eventId: event.id, newestSigned: lastSignedContactList[owner]?.id) else { return nil }
            return UnsentFollowLists.shared.list(for: owner).flatMap { $0.event.id == event.id ? $0 : nil }
        }
        Task { @MainActor in
            guard let list = waiting() else { return }
            guard ConfigService.shared.allAccountHexes.contains(owner.lowercased()) else {
                forgetUnsentContactList(owner)
                return
            }
            let check = await NostrService.shared.checkUnsent(list)
            guard let list = waiting() else { return }
            switch check {
            case .send: send()
            case .wait: sendLater(false)
            case .replaced:
                // Signed, or given up with a word, only while it is the one open.
                guard NostrService.isActiveAccount(owner) else { sendLater(true); return }
                if list.tappedFrom != nil {
                    if UnsentFollowLists.shared.awaitsAnswer(for: owner) { sendLater(false); return }
                    if !list.inDoubt { putTapsOnNewerList(owner: owner, orLater: sendLater); return }
                }
                giveUp(list, owner: owner)
                await FeedService.shared.refreshContactList()
            }
        }
    }

    /// Another device changed the list: the taps no relay took go on top of
    /// theirs and out as one new list, through the follow's own publish with
    /// nothing new tapped. Signed only for the active account.
    @MainActor
    private static func putTapsOnNewerList(owner: String, orLater later: @escaping @MainActor (_ checked: Bool) -> Void) {
        let feed = FeedService.shared
        guard feed.hasAttemptedContactLoad, !feed.isLoadingContacts else {
            // Popular and other feeds never load the follow list by themselves.
            feed.ensureContactListLoading()
            later(false)
            return
        }
        let screen = (pTags: feed.contactListPTags, pubkeys: feed.followedPubkeys)
        feed.publishContactList(rollback: screen) { reason in
            // A signer that said no isn't asked again and again: the taps stay
            // remembered for the next follow or launch.
            guard reason == .notSigned || reason == .wrongSigner else { later(true); return }
            ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill",
                                           message: "Your last follow change isn't on your relays yet: your signer didn't sign it. It goes out with your next one.",
                                           tone: .warning)
        }
    }

    /// Another device's newer list stands: says so for the account that is open.
    @MainActor
    private static func giveUp(_ list: UnsentList, owner: String) {
        setAside(list, owner: owner)
        guard NostrService.isActiveAccount(owner) else { return }
        ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill",
                                       message: list.tappedFrom == nil ? UnsentList.message(.replaced, kind: 3) : UnsentList.tapsDroppedMessage,
                                       tone: .warning)
    }

    @MainActor
    private static func setAside(_ list: UnsentList, owner: String) {
        UnsentFollowLists.shared.setAside(list, for: owner)
        if lastSignedContactList[owner]?.id == list.event.id { lastSignedContactList[owner] = nil }
    }

    /// One send and its answer; it goes on being sent when refused. No
    /// answer at all by `patience` counts as not taken yet.
    @MainActor
    private static func sendAndWait(_ event: NostrEvent, patience: TimeInterval = 60) async -> Bool {
        await withCheckedContinuation { (answer: CheckedContinuation<Bool, Never>) in
            var answered = false
            let finish: @MainActor (Bool) -> Void = { taken in
                guard !answered else { return }
                answered = true
                answer.resume(returning: taken)
            }
            sendContactList(event, owner: event.pubkey, attempt: 0, onOutcome: finish)
            DispatchQueue.main.asyncAfter(deadline: .now() + patience) { MainActor.assumeIsolated { finish(false) } }
        }
    }
}
