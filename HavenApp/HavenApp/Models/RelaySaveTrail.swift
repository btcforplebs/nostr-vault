import Foundation

/// What became of this page's own last Save (meshign#33, "it changed in
/// another app" when nothing had). Save takes its lists as published at once,
/// but they aren't until the signer signs them (a remote signer can take
/// minutes) and the relays send them back. A second Save in between found the
/// copy from before the first and blamed another app.
///
/// This never lets out a Save that `RelayDraft.saveCheck` refuses: it names
/// our own Save as the reason, and when the signer refused, it compares with
/// the list that is really out there. Free of app types for `MediaLogicTests`.
struct RelaySaveTrail: Equatable {
    enum List { case relayList, dmInbox }

    /// How often, and how far apart, Save asks again while the relays lag.
    static let lookAgain = 3
    static let lookAgainAfter: UInt64 = 2_000_000_000

    private struct Step: Equatable {
        /// Handed to the signer, no answer yet.
        var waiting = false
        /// The published lists before the Save now waiting, or before the one the signer refused.
        var before: RelayDraft.Published?
        /// created_at of the newest list this page had signed.
        var signedAt: Int64?
    }

    /// This run of the page on one account. A new one on every switch, so an
    /// answer from before it is told apart even back on the same account.
    private(set) var page = UUID()
    private var relayList = Step()
    private var dmInbox = Step()

    /// The page now edits another account: nothing of the last one's Saves counts here.
    mutating func switchedAccount() { self = RelaySaveTrail() }

    /// The page as it was when a lookup started: which run of it, on which account.
    struct Visit: Equatable {
        fileprivate let page: UUID
        fileprivate let account: String
    }

    func visit(_ account: String) -> Visit { Visit(page: page, account: account) }

    /// Whether the page is still on `visit`, now that `account` is the live
    /// one. A lookup that comes back after a switch is another account's
    /// answer: showing it, or saving on it, would mix the two accounts' lists.
    func isStill(_ visit: Visit, account: String) -> Bool { visit == self.visit(account) }

    /// The page wants to start again from `fresh` (Check again). False keeps
    /// the page as it is: its last Save is still at the signer, or `fresh` is
    /// older than the list it had signed, so the reload would drop that Save's
    /// edits. When true, a refused Save is over: the page now shows the list
    /// really out there, and the older one kept for it must not be compared again.
    mutating func reloads(from fresh: RelayDraft.Published) -> Bool {
        func behind(_ step: Step, _ freshAt: Int64?) -> Bool {
            step.waiting || step.signedAt.map { (freshAt ?? 0) < $0 } ?? false
        }
        if behind(relayList, fresh.relayListAt) || behind(dmInbox, fresh.dmListAt) { return false }
        relayList.before = nil
        dmInbox.before = nil
        return true
    }

    /// A Save goes to the signer: `opened` is what the page took as published
    /// until now. The answer comes back to `settled` with the `page` returned here.
    mutating func began(_ plan: RelayDraft.Plan, opened: RelayDraft.Published) -> UUID {
        let before = published(opened)
        if plan.relayListTags != nil { relayList.waiting = true; relayList.before = before }
        if plan.dmRelays != nil { dmInbox.waiting = true; dmInbox.before = before }
        return page
    }

    /// The signer's answer: the signed list's created_at, or nil when it
    /// didn't sign. One for a Save from before an account switch is ignored.
    mutating func settled(_ list: List, signedAt: Int64?, of savedOn: UUID) {
        guard savedOn == page else { return }
        func next(_ step: Step) -> Step {
            Step(before: signedAt == nil ? step.before : nil, signedAt: signedAt ?? step.signedAt)
        }
        switch list {
        case .relayList: relayList = next(relayList)
        case .dmInbox: dmInbox = next(dmInbox)
        }
    }

    /// `opened` with each list the signer refused put back to what it was: it never went out.
    private func published(_ opened: RelayDraft.Published) -> RelayDraft.Published {
        var p = opened
        if let was = relayList.before {
            p.read = was.read
            p.write = was.write
            p.kept = was.kept
            p.vaultRelays = was.vaultRelays
        }
        if let was = dmInbox.before {
            p.dms = was.dms
            p.vaultInboxes = was.vaultInboxes
        }
        return p
    }

    /// `RelaysPageLogic.checks`, with our own last Save told apart from
    /// another app's change. Only a copy older than the one we signed (or
    /// none at all) is lag; a newer one is still a change.
    func checks(opened: RelayDraft.Published, fresh: RelayDraft.Published, plan: RelayDraft.Plan)
        -> (relayList: RelayDraft.SaveCheck?, dmInbox: RelayDraft.SaveCheck?) {
        let found = RelaysPageLogic.checks(opened: published(opened), fresh: fresh, plan: plan)
        func own(_ check: RelayDraft.SaveCheck?, _ step: Step, _ freshAt: Int64?, _ signedHere: Bool) -> RelayDraft.SaveCheck? {
            guard let check else { return nil }
            if step.waiting { return .signing }
            if check == .changed, let mine = step.signedAt, (freshAt ?? 0) < mine { return .lagging }
            return check == .changed && signedHere ? .changedHere : check
        }
        return (own(found.relayList, relayList, fresh.relayListAt, fresh.relayListSignedHere),
                own(found.dmInbox, dmInbox, fresh.dmListAt, fresh.dmListSignedHere))
    }

    /// What `plan` publishes that an earlier Save still has at the signer
    /// (`.signing`), known without asking a relay; nil when nothing waits.
    func atSigner(_ plan: RelayDraft.Plan) -> (relayList: RelayDraft.SaveCheck?, dmInbox: RelayDraft.SaveCheck?)? {
        let relays: RelayDraft.SaveCheck? = plan.relayListTags == nil ? nil : relayList.waiting ? .signing : .ok
        let dms: RelayDraft.SaveCheck? = plan.dmRelays == nil ? nil : dmInbox.waiting ? .signing : .ok
        return relays == .signing || dms == .signing ? (relays, dms) : nil
    }

    /// Lag is all that stops the Save, so the relays may have caught up on another look.
    static func worthAnotherLook(_ checks: (relayList: RelayDraft.SaveCheck?, dmInbox: RelayDraft.SaveCheck?)) -> Bool {
        let both = [checks.relayList, checks.dmInbox].compactMap { $0 }
        return both.contains(.lagging) && both.allSatisfy { $0 == .lagging || $0 == .ok }
    }
}
