import Foundation

/// Settings › Relays as one plain page (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md,
/// Logen go 2026-12-11): the words and the pure parts of the page. Three lists
/// answer three questions: where your posts go (10002 write), where you read
/// (10002 read) and where your messages arrive (10050). They edit the
/// `RelayDraft` draft, and Save publishes through `RelayDraft.plan`, which
/// keeps the published entries the page can't show (`Published.kept`, with the
/// Vault's `fipsmesh` tags, and the Desktop Vault entries). The health line
/// reads the lists as last published and the relays' live status, never
/// fetched. Twin of web `screens/settings/relays-draft.js` (#3508) and Android
/// `RelaysPageLogic.kt`. Free of app types so `MediaLogicTests` can compile it.
enum RelaysPageLogic {
    typealias Job = RelayMatrix.Job

    // MARK: - Words (§1.1, §3, §4), the same on every platform

    enum Words {
        static let intro = "Relays are servers that carry your posts and messages. You can use any you like; Nostr Vault starts you with good ones."
        static let missingPosts = "Missing posts from someone?"
        static let feedLink = "Feed settings can also look on public relays."
        static let add = "Add a relay"
        static let addButton = "Add"
        static let addFooter = "It goes in this list. Save publishes it so other apps see it too."
        static let privateAddress = "This address only works on your own network, so other people can't reach it. It's been added under Advanced › Used only on this device."
        static let notAnAddress = "Not added: that isn't a relay address. Try relay.example.com or wss://relay.example.com."
        static let none = "None yet."
        static let remove = "Remove from this list"
        static let undo = "Undo"
        static let vault = "Your Vault"
        static let vaultRunning = "Running"
        static let vaultFooter = "Keeps a copy of everything you post and receive. Only you can reach it, so it isn't in the lists above."
        static func vaultOnWeb(_ host: String) -> String { "People can reach it at \(host), so it's in your lists too." }
        static let recommended = "Recommended"
        static let recommendedFooter = "Picked for you: open to everyone, fast from here, or where people you follow post."
        static let starterSub = "Works for posts, reading and messages"
        static func followsSub(_ n: Int) -> String { "\(n) \(n == 1 ? "person" : "people") you follow post here" }
        static func fastSub(_ ms: Int) -> String { "Fast from here · \(ms) ms" }
        static let advanced = "Advanced"
        static let advancedSub = "Relays used only on this device, blocked relays, starting over"
        static func save(_ n: Int) -> String { "Save (\(n) \(n == 1 ? "change" : "changes"))" }
        static let publishTitle = "Publish your relays?"
        static let publishBody = "Other Nostr apps will use these lists too. Nothing else changes."
        static let publish = "Publish"
        static let deviceTitle = "Save on this device"
        static let deviceBody = "These only change this device. Nothing is published."
        static let held = "Saved on this device, not published: your relays didn't send your latest list, and publishing now could overwrite one set in another app."
        /// The relay list is held but none was found anywhere: one confirm publishes it.
        static let noListConfirm = "No relay list found anywhere. Publish this one?"
        static let noDMListConfirm = "No DM inbox list found anywhere. Publish this one?"
        static let noListsConfirm = "No relay list or DM inbox list found anywhere. Publish them?"
        /// The confirm's question for the lists `plan` would publish only after it, or nil.
        static func noListAsk(_ plan: RelayDraft.Plan) -> String? {
            switch (plan.relayListConfirmable, plan.dmListConfirmable) {
            case (true, true): return noListsConfirm
            case (true, false): return noListConfirm
            case (false, true): return noDMListConfirm
            case (false, false): return nil
            }
        }
        static let keepOnDevice = "Keep on this device only"
        static let keepEditing = "Keep editing"
        static func discard(_ n: Int) -> String { "Discard \(n) \(n == 1 ? "change" : "changes")?" }
        static let discardBody = "Nothing has been saved or published."
        static let discardButton = "Discard"
        static let relayList = "Relay list"
        static let dmInbox = "DM inbox"
    }

    enum Health {
        static let fine = "Everything's working"
        static let checking = "Checking your relays…"
        static let offline = "You're offline. Your posts wait in your Vault and go out when you're back."
        static let noPosts = "Your posts aren't going anywhere. Add a relay so people can read you."
        static let noInbox = "Nobody can send you private messages yet."
        static let noneAnswering = "None of your relays are answering. Your posts and messages can't get through."
        static let unchecked = "Your relays couldn't be checked just now, so this may not be your newest list. Check again before you change it."
        static let fix = "Add recommended relays"
        static let checkAgain = "Check again"
        static func confirmTitle(_ hosts: [String]) -> String { "Add \(listWords(hosts))?" }
        static func confirmBody(_ what: String) -> String { "They'll carry your \(what). You can change this any time." }
        static func confirmAlso(_ n: Int) -> String { "Your other \(n) \(n == 1 ? "change is" : "changes are") published too." }
        static let confirm = "Add and publish"
        static let cancel = "Cancel"
    }

    enum Advanced {
        static let title = "Advanced"
        static let device = "Used only on this device"
        static let deviceFooter = "Nostr Vault uses these to look people up, search and fill gaps. They're never published. Look-ups also ask primus.nostr1.com."
        static let lookups = "Look-ups"
        static let noSearch = "Search won't find people or posts until one is set."
        static let useDefault = "Use default"
        static let blocked = "Blocked relays"
        static let blockedFooter = "Nostr Vault never connects to these, even when someone you follow uses them. Other Nostr apps see this list too."
        static let blockedEmpty = "No blocked relays."
        static let unblock = "Unblock"
        static let certificate = "Changed certificate"
        static func certificateText(_ host: String) -> String { "\(host) has a new security certificate. Trust it only if you reset or reinstalled that relay yourself." }
        static let trust = "Trust new certificate"
        static let startOver = "Start over with recommended relays"
        static let startOverConfirm = "Replace all three lists with the recommended relays? Relays you added are turned off. Saving removes them from your list."
        static let startOverButton = "Start over"
    }

    private static func listWords(_ items: [String]) -> String {
        items.count < 2 ? items.joined() : items.dropLast().joined(separator: ", ") + " and " + items.last!
    }

    // MARK: - The three lists

    enum List: String, CaseIterable, Identifiable {
        case posts, read, messages
        var id: String { rawValue }
        var job: Job { switch self { case .posts: return .write; case .read: return .read; case .messages: return .dms } }
        var title: String {
            switch self {
            case .posts: return "Where your posts go"
            case .read: return "Where you read"
            case .messages: return "Where your messages arrive"
            }
        }
        /// The Nostr word, a small caption beside the heading.
        var nostr: String { switch self { case .posts: return "Outbox"; case .read: return "Inbox"; case .messages: return "DM inbox" } }
        var footer: String {
            switch self {
            case .posts: return "People who follow you read your posts here."
            case .read: return "Replies and mentions reach you here. Posts from people you follow come from their own relays."
            case .messages: return "Private messages to you are sent here. Two is safer than one."
            }
        }
        /// What the empty list's fix adds to.
        var fix: Fix { switch self { case .posts: return .posts; case .read: return .all; case .messages: return .messages } }
    }

    struct Entry: Equatable, Identifiable {
        let url: String
        /// Taken out of this list in the draft: drawn struck through with Undo until Save.
        let removed: Bool
        var id: String { RelayMatrix.key(url) }
    }

    /// One list's rows: the draft's own relays (Yours) doing that job, in the
    /// screen's fixed order, and any that did it when the page opened but
    /// don't now (`removed`). Relays of this device only are under Advanced.
    static func entries(_ state: RelayDraft.State, list: List) -> [Entry] {
        let job = list.job
        let on = Set(state.draft[job].map(RelayMatrix.key))
        let was = Set(state.start[job].map(RelayMatrix.key))
        return state.layout.filter { $0.section == .yours }.compactMap { entry in
            if on.contains(entry.key) && state.removed[entry.key] == nil { return Entry(url: entry.url, removed: false) }
            if was.contains(entry.key) { return Entry(url: entry.url, removed: true) }
            return nil
        }
    }

    /// A list's switch for one relay: on adds it to that list (a relay of this
    /// device only becomes Yours), off takes it out of that list only. A row
    /// removed from every list comes back with its jobs first.
    static func set(_ state: RelayDraft.State, url: String, list: List, on: Bool) -> RelayDraft.State {
        var s = state
        if on, s.removed[RelayMatrix.key(url)] != nil { s = RelayDraft.undo(s, key: RelayMatrix.key(url)) }
        return RelayDraft.setJobs(s, url: url, jobs: [list.job], on: on)
    }

    /// The thin-list warnings that stay, under their own list (same words);
    /// the empty ones are the health line's.
    static func warning(_ problems: [RelayMatrix.Problem], list: List) -> String? {
        let wanted: RelayMatrix.Problem
        switch list {
        case .posts: wanted = .tooManyWrite
        case .read: wanted = .oneRead
        case .messages: wanted = .oneDM
        }
        return problems.contains(wanted) ? wanted.title : nil
    }

    // MARK: - Recommended

    enum Target: Equatable { case all, read, fast }

    struct Pick: Equatable, Identifiable {
        let url: String
        let sub: String
        let target: Target
        let starter: Bool
        var id: String { RelayMatrix.key(url) }
        var jobs: Set<Job> {
            switch target { case .all: return [.read, .write, .dms]; case .read: return [.read]; case .fast: return [.read, .write] }
        }
    }

    static let followsShown = 3, fastShown = 2

    /// The Recommended section: the starter relays not already in all three
    /// lists, then up to 3 relays people you follow post to, then up to 2
    /// fast ones. Empty hides the section.
    static func picks(_ state: RelayDraft.State, follows: [RelayMatrix.FollowSuggestion], fastest: [(url: String, ms: Int)],
                      blocked: [String]) -> [Pick] {
        let lists = RelayDraft.yoursLists(state)
        let blockedKeys = Set(blocked.map(RelayMatrix.key))
        func inAll(_ url: String) -> Bool {
            [Job.read, .write, .dms].allSatisfy { job in lists[job].contains { RelayMatrix.key($0) == RelayMatrix.key(url) } }
        }
        let taken = Set([Job.read, .write, .dms].flatMap { lists[$0] }.map(RelayMatrix.key))
        let starters = RelayMatrix.recommended.filter { !inAll($0) && !blockedKeys.contains(RelayMatrix.key($0)) }
        let starterKeys = Set(RelayMatrix.recommended.map(RelayMatrix.key))
        let people = follows.filter { !taken.contains(RelayMatrix.key($0.url)) && !starterKeys.contains(RelayMatrix.key($0.url)) }
            .prefix(followsShown)
        let shown = starterKeys.union(people.map { RelayMatrix.key($0.url) })
        let quick = fastest.filter { !taken.contains(RelayMatrix.key($0.url)) && !shown.contains(RelayMatrix.key($0.url)) }
            .prefix(fastShown)
        return starters.map { Pick(url: $0, sub: Words.starterSub, target: .all, starter: true) }
            + people.map { Pick(url: $0.url, sub: Words.followsSub($0.follows), target: .read, starter: false) }
            + quick.map { Pick(url: $0.url, sub: Words.fastSub($0.ms), target: .fast, starter: false) }
    }

    // MARK: - Health line (§3)

    enum Fix: Equatable {
        case posts, messages, all
        var carries: String { switch self { case .posts: return "posts"; case .messages: return "messages"; case .all: return "posts and messages" } }
    }

    /// How a listed relay is doing: online, down, or not known yet.
    enum Reach: Equatable { case online, down, pending }

    static func reach(_ line: RelayStatusLine.Line) -> Reach {
        line.online ? .online : line.dot == .red ? .down : .pending
    }

    struct Line: Equatable {
        enum Kind: Equatable { case fine, checking, offline, unchecked, noPosts, noInbox, noneAnswering }
        let kind: Kind
        let dot: RelayStatusLine.Dot
        let text: String
        var fix: Fix?
        var check = false
    }

    /// The health line, worst first, from the lists as last published
    /// (`published`, nil while loading), the Vault's own relay and inboxes
    /// (always in the lists) and each listed relay's reach. A list the relays
    /// didn't settle (`relayListKnown`/`dmListKnown` false) proves nothing
    /// when empty, so the line asks to check again rather than calling the
    /// account broken (Tron #3508 2).
    static func health(online: Bool, published: RelayDraft.Published?, ownRelay: String, ownInboxes: [String],
                       reach: [Reach]) -> Line {
        guard online else { return Line(kind: .offline, dot: .grey, text: Health.offline) }
        guard let p = published else { return Line(kind: .checking, dot: .grey, text: Health.checking) }
        // A list found nowhere is empty, not unchecked: the line names what's
        // missing and its fix leads to the one confirm (Logen 98fe1822).
        if p.hasAccount, !(p.relayListKnown || p.relayListNoneFound) || !(p.dmListKnown || p.dmListNoneFound) {
            return Line(kind: .unchecked, dot: .yellow, text: Health.unchecked, check: true)
        }
        let posts = p.write + p.vaultRelays.filter { $0.count == 2 || $0[2] == "write" }.map { $0[1] } + [ownRelay]
        if !posts.contains(where: { !$0.isEmpty }) { return Line(kind: .noPosts, dot: .red, text: Health.noPosts, fix: .posts) }
        let inbox = p.dms + p.vaultInboxes + ownInboxes
        if !inbox.contains(where: { !$0.isEmpty }) { return Line(kind: .noInbox, dot: .red, text: Health.noInbox, fix: .messages) }
        if reach.contains(.pending) { return Line(kind: .checking, dot: .grey, text: Health.checking) }
        if !reach.isEmpty, reach.allSatisfy({ $0 == .down }) {
            return Line(kind: .noneAnswering, dot: .red, text: Health.noneAnswering, fix: .all, check: true)
        }
        return Line(kind: .fine, dot: .green, text: Health.fine)
    }

    /// The fix (§3, Logen Q1: publishes after one confirm): the recommended
    /// relays missing from the lists `fix` names, added, never replacing
    /// anything. -> the draft and the relays added.
    static func addRecommended(_ state: RelayDraft.State, fix: Fix) -> (state: RelayDraft.State, added: [String]) {
        let jobs: [Job]
        switch fix {
        // A list with no reading relay can't go out either (`saveProblem`):
        // an account found nowhere has none, so its posts fix adds Read too.
        case .posts: jobs = RelayDraft.yoursLists(state).read.isEmpty ? [.write, .read] : [.write]
        case .messages: jobs = [.dms]
        case .all: jobs = [.write, .read, .dms]
        }
        var s = state
        var added: [String] = []
        for url in RelayMatrix.recommended {
            let have = RelayDraft.jobs(s.draft, RelayMatrix.key(url))
            let yours = s.yours.contains(RelayMatrix.key(url))
            let missing = jobs.filter { !have.contains($0) || !yours }
            guard !missing.isEmpty else { continue }
            s = RelayDraft.add(s, url: url, jobs: Set(missing))
            added.append(url)
        }
        return (s, added)
    }

    /// Why Save can't go out with this draft, or nil: what others would see
    /// needs a relay for your posts and one for mentions, and a DM inbox you
    /// emptied would leave nobody able to message you. The Vault's own relay
    /// and inboxes count.
    static func saveProblem(_ state: RelayDraft.State, ownRelay: String, ownInboxes: [String]) -> String? {
        var lists = RelayDraft.yoursLists(state)
        if !ownRelay.isEmpty { lists.read.append(ownRelay); lists.write.append(ownRelay) }
        let problems = RelayMatrix.problems(lists, ownDMInbox: "", unreachable: [])
        if problems.contains(.noWrite) { return RelayMatrix.Problem.noWrite.title }
        if problems.contains(.noRead) { return RelayMatrix.Problem.noRead.title }
        let inbox = lists.dms + state.published.vaultInboxes + ownInboxes
        let hadInbox = !RelayDraft.yoursLists(RelayDraft.State(start: state.start, draft: state.start, layout: state.layout,
                                                              removed: [:], published: state.published)).dms.isEmpty
        if hadInbox, !inbox.contains(where: { !$0.isEmpty }) { return RelayMatrix.Problem.noDMs.title }
        return nil
    }

    /// Why the fix can't publish what it would make, or nil: Save's rules for
    /// the whole draft (Tron #3508 3), and the lists it publishes must be
    /// known, or the change would only be kept on this device.
    static func fixProblem(_ next: RelayDraft.State, plan: RelayDraft.Plan, ownRelay: String, ownInboxes: [String]) -> String? {
        if plan.heldForGood { return Health.unchecked }
        return saveProblem(next, ownRelay: ownRelay, ownInboxes: ownInboxes)
    }

    /// The fix confirm's words: the none-found question first when the fix
    /// publishes a list found nowhere (one confirm, the same as Save's).
    static func fixConfirmBody(fix: Fix, others: Int, noList: String?) -> String {
        [noList, Health.confirmBody(fix.carries), others > 0 ? Health.confirmAlso(others) : nil]
            .compactMap { $0 }.joined(separator: " ")
    }

    /// Start over (Advanced): every recommended relay in all three lists;
    /// every other relay of yours turned off, so Save removes it.
    static func startOver(_ state: RelayDraft.State) -> RelayDraft.State {
        RelayDraft.useRecommended(state, recommended: RelayMatrix.recommended)
    }

    // MARK: - Save, list by list

    /// Each list's check before a Save signs it, on its own, so the words
    /// name the list that stopped the Save (Tron #3508 1).
    static func checks(opened: RelayDraft.Published, fresh: RelayDraft.Published, plan: RelayDraft.Plan)
        -> (relayList: RelayDraft.SaveCheck?, dmInbox: RelayDraft.SaveCheck?) {
        func only(_ tags: [[String]]?, _ dms: [String]?) -> RelayDraft.Plan {
            RelayDraft.Plan(relayListTags: tags, relayListChanges: [], dmRelays: dms, dmChanges: [], localChanges: [],
                            relayListHeld: false, dmListHeld: false, confirmedNoList: plan.confirmedNoList,
                            confirmedNoDMList: plan.confirmedNoDMList)
        }
        let relayList = plan.relayListTags.map { RelayDraft.saveCheck(opened: opened, fresh: fresh, plan: only($0, nil)) }
        let dmInbox = plan.dmRelays.map { RelayDraft.saveCheck(opened: opened, fresh: fresh, plan: only(nil, $0)) }
        return (relayList, dmInbox)
    }

    /// What a refused Save says, list by list. A Save goes out whole or not
    /// at all, so "Nothing was changed" is true here; each list says why.
    static func refusal(relayList: RelayDraft.SaveCheck?, dmInbox: RelayDraft.SaveCheck?) -> String? {
        func why(_ check: RelayDraft.SaveCheck?) -> String? {
            switch check {
            case .changed?: return "it changed in another app since this page opened"
            case .changedHere?: return "it was changed on this device since this page opened"
            case .unknown?: return "your relays didn't answer, so the newest copy isn't known"
            case .signing?: return "your last save is still waiting for your signer"
            case .lagging?: return "your last save hasn't reached your relays yet"
            case .ok?, nil: return nil
            }
        }
        let parts = [why(relayList).map { "\(Words.relayList) not saved: \($0)." },
                     why(dmInbox).map { "\(Words.dmInbox) not saved: \($0)." }].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        let other = relayList == .ok ? " Your relay list was held back too, so nothing was changed."
            : dmInbox == .ok ? " Your DM inbox was held back too, so nothing was changed." : " Nothing was changed."
        // The page starts from the old list, so trying again would not help.
        if stopped(.changedHere, relayList, dmInbox) {
            return parts.joined(separator: " ") + other + " Your edits are still on this page. To save them, open Relays again and redo them."
        }
        // Only waiting for the signer: opening the page again wouldn't help.
        let stops: [RelayDraft.SaveCheck] = [relayList, dmInbox].compactMap { $0 }
        let signing: Bool = !stops.contains(.changed) && !stops.contains(.unknown) && !stops.contains(.lagging)
        return parts.joined(separator: " ") + other
            + (signing ? " Try again in a moment." : " Close Relays and open it again, or try again in a moment.")
    }

    private static func stopped(_ by: RelayDraft.SaveCheck, _ lists: RelayDraft.SaveCheck?...) -> Bool { lists.contains(by) }

    // MARK: - Per account (#3939)

    /// What a Save says when the signer didn't sign a list. The edit stays
    /// on this device unstamped, so the next launch puts the published list
    /// back over it (Tron nit #3942). It used to say nothing while another
    /// account's signer refused the owner's list.
    static func notSigned(_ list: String) -> String {
        "\(list) not published: your signer didn't sign it. "
            + "This device keeps your change until the next launch, when your published list replaces it."
    }

    static let usePublishedTitle = "Use your published lists"
    static let usePublishedFooter = "This device's relays are missing some from your published lists. "
        + "Use the published ones on this device. Nothing is published."

    /// The repair for a phone where an older build let one account's Save
    /// land in another's lists (#3939): offered when a list known from the
    /// relays has a relay this device's copy lacks. Only on a device with
    /// more than one account, the only place that could happen, so a
    /// one-account device never sees it.
    static func offersUsePublished(device: AccountRelayLists, published: RelayDraft.Published, accounts: Int) -> Bool {
        guard accounts > 1, published.hasAccount else { return false }
        func lacks(_ mine: [String], _ theirs: [String]) -> Bool {
            !Set(theirs.map(RelayMatrix.key)).isSubset(of: Set(mine.map(RelayMatrix.key)))
        }
        let relayList = published.relayListKnown
            && (lacks(device.read, published.read) || lacks(device.write, published.write))
        let dmList = published.dmListKnown && lacks(device.dms, published.dms)
        return relayList || dmList
    }

    /// The device lists after "Use your published lists": each known,
    /// non-empty published list replaces this device's public relays;
    /// relays only this device can use (ws://, home network) stay, and so
    /// do the stamps: no older copy is adopted over it, and any newer one is.
    static func usingPublished(_ device: AccountRelayLists, published: RelayDraft.Published) -> AccountRelayLists {
        func replaced(_ mine: [String], with theirs: [String]) -> [String] {
            theirs.isEmpty ? mine : theirs + mine.filter { !RelayDraft.listable($0) }
        }
        var next = device
        if published.relayListKnown {
            next.read = replaced(device.read, with: published.read)
            next.write = replaced(device.write, with: published.write)
        }
        if published.dmListKnown { next.dms = replaced(device.dms, with: published.dms) }
        return next
    }
}
