import Combine
import Foundation

/// My Relays' draft and its Save (`RelayMatrixView`): looks the published
/// lists up, and writes and publishes a draft through `RelayDraft.plan`.
/// Moved out of the page so another screen can call the same Save: there is
/// no second way to write or sign a relay list.
@MainActor
final class RelayListSaver: ObservableObject {
    typealias L = RelaysPageLogic

    /// Nil until the published lists have been looked up.
    @Published var draft: RelayDraft.State?
    /// The draft is from this device's lists and the cached copies while
    /// the published lists are looked up: shown at once, edited after.
    @Published var checking = true
    @Published var searchRelays: [String] = SearchRelaySettings.relays
    /// The account's last Save, whichever screen made it.
    private let last = RelayLastSave.shared
    private var trail: RelaySaveTrail {
        get { last.trail(for: account) }
        set { last.keep(newValue, for: account) }
    }

    private var configService: ConfigService { .shared }

    /// The account this page edits: the active one (#3939: it was always
    /// the owner, whichever account was active).
    var account: String { configService.config.activeRelayAccount }

    /// The owner's page: their relay and Haven inbox are pinned. Another
    /// account has neither (the owner's inbox only takes the owner's DMs).
    var isOwner: Bool { configService.config.otherActiveRelayAccount == nil }

    /// This device's saved lists for `account`.
    var savedLists: RelayMatrix.Lists {
        let mine = configService.config.relayLists(for: account)
        return RelayMatrix.Lists(
            read: mine.read,
            write: mine.write,
            dms: mine.dms,
            search: searchRelays,
            importing: configService.config.importSeedRelays)
    }

    /// Every desktop Vault address is pinned: Vault entries are their
    /// switches' (Desktop Vaults P4), shown read only, never rows.
    var pinned: [String] {
        [ownRelay] + ownInboxes + configService.config.desktopVaultWssURLs
    }

    /// The owner's own relay: the Mac relay on iPhone, this relay's public
    /// address on a Mac. Empty when there is none others can reach.
    var ownRelay: String {
        guard isOwner else { return "" }
        return configService.config.ownPublicRelays.first { !$0.isEmpty } ?? ""
    }

    var ownInboxes: [String] {
        isOwner ? configService.config.ownHavenDMInboxURLs.filter { !$0.isEmpty } : []
    }

    var ownInbox: String { ownInboxes.first ?? "" }

    /// `loaded`: the published lists are in the draft. `done`: the lookup is
    /// over, also when the draft is the last Save's; never after an account switch.
    func lookUp(loaded: @escaping (RelayDraft.State) -> Void = { _ in }, done: @escaping () -> Void = {}) {
        let account = account
        let visit = trail.visit(account)
        Task {
            let published = await NostrService.shared.lookupRelayLists(for: account)
            // Another account's page by now: its own lookup fills it.
            guard trail.isStill(visit, account: self.account) else { return }
            // Edits made meanwhile stay: only an untouched draft starts again.
            if let current = draft, RelayDraft.changeCount(current) > 0, !checking { return }
            guard trail.reloads(from: published) else {
                // The last Save is still on its way: a page opened since
                // starts from it, as the page that saved it goes on from it.
                if let saved = last.saved { draft = saved }
                checking = false
                done()
                return
            }
            last.saved = nil
            let state = RelayDraft.start(savedLists, published: published, pinned: pinned)
            draft = state
            checking = false
            loaded(state)
            done()
        }
    }

    func plan(for state: RelayDraft.State, confirmedNoList: Bool = false) -> RelayDraft.Plan {
        // On a phone the Vault entries go out as published (Published
        // .vaultRelays/.vaultInboxes), not from this device's own copy.
        #if os(iOS)
        RelayDraft.plan(state, ownRelays: [], ownInbox: "", confirmedNoList: confirmedNoList)
        #else
        RelayDraft.plan(state, ownRelays: isOwner ? configService.config.ownPublicRelays : [],
                        ownInbox: ownInbox, confirmedNoList: confirmedNoList)
        #endif
    }

    /// The one place the relay lists are written and published. A Save that
    /// publishes first reads the published lists again: if another app
    /// changed one since this page opened, or the relays can't say, nothing
    /// is saved or published, and the words name the list (Tron #3508 1).
    /// `confirmedNoList`: the user said Publish to "No relay list found
    /// anywhere" (`RelaySaveSheet.publishAnyway`).
    /// `answer`: nil once saved, or why nothing was; without it a toast says why.
    func save(confirmedNoList: Bool = false, answer: ((String?) -> Void)? = nil) {
        guard let state = draft else { return }
        func refuse(_ why: String, seconds: Double) {
            if let answer { return answer(why) }
            ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill", message: why, tone: .error, seconds: seconds)
        }
        let plan = plan(for: state, confirmedNoList: confirmedNoList)
        guard plan.publishes else {
            commit(state, plan: plan)
            answer?(nil)
            return
        }
        // The last Save has its turn until the signer answers: say so now.
        if let waiting = trail.atSigner(plan), let refused = RelaysPageLogic.refusal(relayList: waiting.relayList, dmInbox: waiting.dmInbox) {
            refuse(refused, seconds: 8)
            return
        }
        let account = account
        let visit = trail.visit(account)
        // Checked and signed in one turn with the Vault switches: two that
        // overlapped built on the same list, and the last one signed won.
        DesktopVaultListEdit.inTurn { [self] in
            var fresh = await NostrService.shared.lookupRelayLists(for: account)
            var checks = trail.checks(opened: state.published, fresh: fresh, plan: plan)
            // Relays still sending the copy from before our own last Save
            // are asked again; nothing goes out until they catch up.
            for _ in 0..<RelaySaveTrail.lookAgain where RelaySaveTrail.worthAnotherLook(checks) && draft == state
                && trail.isStill(visit, account: self.account) {
                try? await Task.sleep(nanoseconds: RelaySaveTrail.lookAgainAfter)
                fresh = await NostrService.shared.lookupRelayLists(for: account)
                checks = trail.checks(opened: state.published, fresh: fresh, plan: plan)
            }
            // `commit` saves as the live account, so it must still be this one.
            guard draft == state, trail.isStill(visit, account: self.account) else {
                refuse("Not saved: the list changed while it was being checked. Tap Save again.", seconds: 6)
                return
            }
            if let refused = RelaysPageLogic.refusal(relayList: checks.relayList, dmInbox: checks.dmInbox) {
                refuse(refused, seconds: 8)
            } else {
                let page = commit(state, plan: plan)
                answer?(nil)
                await publish(plan, over: fresh, account: account, page: page)
            }
        }
    }

    /// Saves on this device and takes `plan` as published; `publish` sends it.
    @discardableResult
    private func commit(_ state: RelayDraft.State, plan: RelayDraft.Plan) -> UUID {
        let new = state.draft
        let account = account
        RelayDraft.write(state, plan: plan, into: &configService.config, account: account,
                         now: Int64(Date().timeIntervalSince1970))
        if new.search != SearchRelaySettings.relays {
            SearchRelaySettings.relays = new.search
        }
        searchRelays = SearchRelaySettings.relays
        configService.save()
        // The relay reads its write, DM and import lists at start. Settings
        // restarts it after a save, but this screen is also opened from the
        // Vault dashboard, where nothing else would (A3). Coalesced and
        // skipped when nothing the relay reads changed.
        RelayProcessManager.shared.applySavedConfig(configService.config)
        let page = trail.began(plan, opened: state.published)
        let saved = RelayDraft.saved(state, plan: plan)
        if plan.publishes || last.saved != nil { last.saved = saved }
        draft = saved
        return page
    }

    /// Signed as the account the page edits; a refused sign says so
    /// (#3939: the owner's list was refused silently on another account).
    private func publish(_ plan: RelayDraft.Plan, over fresh: RelayDraft.Published, account: String, page: UUID) async {
        async let relayList: Void = publishRelayList(plan, over: fresh.relayListAt, account: account, page: page)
        async let dmInbox: Void = publishInbox(plan, over: fresh.dmListAt, account: account, page: page)
        _ = await (relayList, dmInbox)
    }

    private func publishRelayList(_ plan: RelayDraft.Plan, over: Int64?, account: String, page: UUID) async {
        guard let tags = plan.relayListTags else { return }
        let signedAt = await NostrService.shared.publishRelayListTags(tags, signAsNpub: account, fromDeviceLists: true, over: over)
        trail.settled(.relayList, signedAt: signedAt, of: page)
        if signedAt == nil { Self.notSignedToast(L.Words.relayList) }
    }

    private func publishInbox(_ plan: RelayDraft.Plan, over: Int64?, account: String, page: UUID) async {
        guard let dms = plan.dmRelays else { return }
        let signedAt = await NostrService.shared.publishDMRelays(dms, for: account, over: over)
        trail.settled(.dmInbox, signedAt: signedAt, of: page)
        if signedAt == nil { Self.notSignedToast(L.Words.dmInbox) }
    }

    private static func notSignedToast(_ list: String) {
        Task { @MainActor in
            ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill", message: L.notSigned(list),
                                           tone: .error, seconds: 8)
        }
    }
}

/// The active account's last Save of its relay lists: one record for every
/// screen that saves them, so a Save still at the signer, or not on the relays
/// yet, is known to the next screen too. An account switch starts a new one.
@MainActor
final class RelayLastSave {
    static let shared = RelayLastSave()

    private var account = ""
    private var trail = RelaySaveTrail()
    /// The draft as that Save left it, until the relays have caught up.
    var saved: RelayDraft.State?
    private var switches: AnyCancellable?

    private init() {
        // Also a switch no screen of these was open for. By account, not by
        // turn: a page already reading the new one's lists keeps its place.
        switches = ConfigService.shared.$activeAccountHexPubkey.removeDuplicates().sink { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.trail(for: ConfigService.shared.config.activeRelayAccount) }
        }
    }

    func trail(for account: String) -> RelaySaveTrail {
        if account != self.account { switched(to: account) }
        return trail
    }

    func keep(_ trail: RelaySaveTrail, for account: String) {
        guard account == self.account else { return }
        self.trail = trail
    }

    /// Nothing of the last account's Saves counts for the next one.
    private func switched(to account: String) {
        self.account = account
        trail.switchedAccount()
        saved = nil
    }
}
