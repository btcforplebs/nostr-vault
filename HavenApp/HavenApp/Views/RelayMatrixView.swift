import Network
import SwiftUI

/// Settings › Relays: one plain page (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md,
/// Logen go 2026-12-11), drawn by `RelaysSimpleView`, with Advanced
/// (`RelaysAdvancedView`), a relay's page (`RelayStatusPage`) and the Save
/// confirm (`RelaySaveSheet`) over it. This view holds the one draft
/// (`RelayDraft`): every edit waits for Save, which reads the published lists
/// again and publishes through `RelayDraft.plan` (it keeps the entries the page
/// can't show: ws:// and home-network relays, Desktop Vault entries and the
/// Vault's `fipsmesh` tags). The health fix is the one edit that publishes
/// after its own confirm (Logen Q1), through the same Save. Twin of web
/// `RelaysPage.jsx` (#3508) and Android `RelayMatrixScreen.kt`.
struct RelayMatrixView: View {
    typealias L = RelaysPageLogic

    @EnvironmentObject var configService: ConfigService
    @StateObject private var probe = RelayProbe()
    @StateObject private var network = RelaysNetworkWatch()
    /// Shown as a sheet (setup's Change link): Done closes it when nothing is unsaved.
    var inSheet = false

    @State private var refusedCertificates: [String] = LocalTLSTrust.refusedHosts
    @State private var followSuggestions: [RelayMatrix.FollowSuggestion] = []
    @State private var blockedPublishTask: Task<Void, Never>?
    @State private var searchRelays: [String] = SearchRelaySettings.relays
    /// The relay whose page (`RelayStatusPage`) is open.
    @State private var relayPage: String?
    @State private var showingAdvanced = false
    /// The list a typed relay goes into.
    @State private var addingTo: L.List?
    @State private var newRelay = ""
    /// Nil until the published lists have been looked up.
    @State private var draft: RelayDraft.State?
    /// This page's own last Save on this account, until the relays send it back.
    @State private var trail = RelaySaveTrail()
    /// The draft is from this device's lists and the cached copies while
    /// the published lists are looked up: shown at once, edited after.
    @State private var checking = true
    @State private var confirming = false
    @State private var confirmingDiscard = false
    /// A leave asked for from outside this page: a Settings row, or Close.
    @ObservedObject private var leaveGuard = MediaServersLeaveGuard.relays
    @State private var fixing: FixAsk?
    @Environment(\.dismiss) private var dismiss

    /// The health fix waiting for its confirm.
    struct FixAsk: Identifiable {
        let fix: L.Fix
        let next: RelayDraft.State
        let added: [String]
        let others: Int
        /// "No relay list found anywhere. Publish this one?" when the fix
        /// publishes a list found nowhere; "Add and publish" confirms both.
        let noList: String?
        var id: String { added.joined() }
    }

    // MARK: - Lists

    /// The account this page edits: the active one (#3939: it was always
    /// the owner, whichever account was active).
    private var account: String { configService.config.activeRelayAccount }

    /// The owner's page: their relay and Haven inbox are pinned. Another
    /// account has neither (the owner's inbox only takes the owner's DMs).
    private var isOwner: Bool { configService.config.otherActiveRelayAccount == nil }

    /// This device's saved lists for `account`.
    private var savedLists: RelayMatrix.Lists {
        let mine = configService.config.relayLists(for: account)
        return RelayMatrix.Lists(
            read: mine.read,
            write: mine.write,
            dms: mine.dms,
            search: searchRelays,
            importing: configService.config.importSeedRelays)
    }

    private var lists: RelayMatrix.Lists { draft?.draft ?? savedLists }

    /// Every desktop Vault address is pinned: Vault entries are their
    /// switches' (Desktop Vaults P4), shown read only, never rows.
    private var pinned: [String] {
        [ownRelay] + ownInboxes + configService.config.desktopVaultWssURLs
    }

    private var changes: Int { draft.map(RelayDraft.changeCount) ?? 0 }

    /// The owner's own relay: the Mac relay on iPhone, this relay's public
    /// address on a Mac. Empty when there is none others can reach.
    private var ownRelay: String {
        guard isOwner else { return "" }
        return configService.config.ownPublicRelays.first { !$0.isEmpty } ?? ""
    }

    private var ownInboxes: [String] {
        isOwner ? configService.config.ownHavenDMInboxURLs.filter { !$0.isEmpty } : []
    }

    private var ownInbox: String { ownInboxes.first ?? "" }

    private var rows: [RelayDraft.Row] { draft.map(RelayDraft.rows) ?? [] }

    private var blocked: [String] { configService.config.blockedRelays }

    private var readOnly: Bool { false }

    /// Changes the draft; nothing is written until `save`.
    private func edit(_ change: (RelayDraft.State) -> RelayDraft.State) {
        guard let state = draft, !checking else { return }
        let next = change(state)
        guard next != state else { return }
        draft = next
        // Only relays with no speed yet, so the timed rows keep their dots.
        probe.probe(next.layout.map(\.url))
    }

    /// Rows draw at once from this device's lists and the last copies seen;
    /// the lookup then replaces them and editing starts (perf review
    /// 2026-11-28 #2: rows used to wait 0.26-0.35 s for the network).
    private func loadDraft() {
        guard draft == nil else { return }
        let cached = RelayDraft.start(savedLists, published: NostrService.shared.cachedRelayLists(for: account), pinned: pinned)
        draft = cached
        checking = true
        probe.probe(cached.layout.map(\.url))
        lookUp()
    }

    private func lookUp() {
        let account = account
        let visit = trail.visit(account)
        Task {
            let published = await NostrService.shared.lookupRelayLists(for: account)
            // Another account's page by now: its own lookup fills it.
            guard trail.isStill(visit, account: self.account) else { return }
            // Edits made meanwhile stay: only an untouched draft starts again.
            if let current = draft, RelayDraft.changeCount(current) > 0, !checking { return }
            guard trail.reloads(from: published) else { checking = false; return }
            let state = RelayDraft.start(savedLists, published: published, pinned: pinned)
            draft = state
            checking = false
            probe.probe(state.layout.map(\.url))
            refreshSuggestions()
        }
    }

    /// The health line's Check again: every listed relay asked again, and a
    /// list that couldn't be checked read again.
    private func checkAgain() {
        probe.probe(([ownRelay] + ownInboxes + rows.map(\.url)).filter { !$0.isEmpty }, force: true)
        if let p = draft?.published, p.hasAccount, !p.relayListKnown || !p.dmListKnown, changes == 0 {
            checking = true
            lookUp()
        }
    }

    private var plan: RelayDraft.Plan? { draft.map { plan(for: $0) } }

    private func plan(for state: RelayDraft.State, confirmedNoList: Bool = false) -> RelayDraft.Plan {
        // On a phone the Vault entries go out as published (Published
        // .vaultRelays/.vaultInboxes), not from this device's own copy.
        #if os(iOS)
        RelayDraft.plan(state, ownRelays: [], ownInbox: "", confirmedNoList: confirmedNoList)
        #else
        RelayDraft.plan(state, ownRelays: isOwner ? configService.config.ownPublicRelays : [],
                        ownInbox: ownInbox, confirmedNoList: confirmedNoList)
        #endif
    }

    private var saveProblem: String? {
        draft.flatMap { L.saveProblem($0, ownRelay: ownRelay, ownInboxes: ownInboxes) }
    }

    /// The one place the relay lists are written and published. A Save that
    /// publishes first reads the published lists again: if another app
    /// changed one since this page opened, or the relays can't say, nothing
    /// is saved or published, and the words name the list (Tron #3508 1).
    /// `confirmedNoList`: the user said Publish to "No relay list found
    /// anywhere" (`RelaySaveSheet.publishAnyway`).
    private func save(confirmedNoList: Bool = false) {
        guard let state = draft else { return }
        let plan = plan(for: state, confirmedNoList: confirmedNoList)
        guard plan.publishes else { commit(state, plan: plan); return }
        // The last Save has its turn until the signer answers: say so now.
        if let waiting = trail.atSigner(plan), let refused = RelaysPageLogic.refusal(relayList: waiting.relayList, dmInbox: waiting.dmInbox) {
            ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill", message: refused, tone: .error, seconds: 8)
            return
        }
        let account = account
        let visit = trail.visit(account)
        // Checked and signed in one turn with the Vault switches: two that
        // overlapped built on the same list, and the last one signed won.
        DesktopVaultListEdit.inTurn {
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
                ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill",
                                               message: "Not saved: the list changed while it was being checked. Tap Save again.",
                                               tone: .error, seconds: 6)
                return
            }
            if let refused = RelaysPageLogic.refusal(relayList: checks.relayList, dmInbox: checks.dmInbox) {
                ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill", message: refused, tone: .error, seconds: 8)
            } else {
                let page = commit(state, plan: plan)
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
        draft = RelayDraft.saved(state, plan: plan)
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

    // MARK: - Use your published lists (#3939 repair)

    private var offersUsePublished: Bool {
        guard let draft, !checking, changes == 0 else { return false }
        return L.offersUsePublished(device: configService.config.relayLists(for: account), published: draft.published,
                                    accounts: configService.allAccountHexes.count)
    }

    /// This device's lists for the account become its published ones; the
    /// page starts again from them. Nothing is published.
    private func usePublished() {
        guard let published = draft?.published else { return }
        let next = L.usingPublished(configService.config.relayLists(for: account), published: published)
        configService.config.setRelayLists(next, for: account)
        configService.save()
        if isOwner { RelayProcessManager.shared.applySavedConfig(configService.config) }
        draft = RelayDraft.start(savedLists, published: published, pinned: pinned)
    }

    // MARK: - Health fix

    /// The fix's draft, or why it can't go out (Save's rules, Tron #3508 3).
    private func askFix(_ fix: L.Fix) {
        guard let state = draft, !checking else { return }
        let next = L.addRecommended(state, fix: fix)
        guard !next.added.isEmpty else { checkAgain(); return } // already there: ask them again
        let nextPlan = plan(for: next.state)
        if let why = L.fixProblem(next.state, plan: nextPlan, ownRelay: ownRelay, ownInboxes: ownInboxes) {
            ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill", message: why, tone: .error, seconds: 6)
            return
        }
        fixing = FixAsk(fix: fix, next: next.state, added: next.added, others: changes, noList: L.Words.noListAsk(nextPlan))
    }

    // MARK: - Blocked relays

    /// Blocked now (kind 10006), out of the lists on Save.
    private func block(_ url: String) {
        setBlocked(RelayMatrix.blocking(url, lists: lists, blocked: blocked).1)
        edit { RelayDraft.remove($0, key: RelayMatrix.key(url)) }
    }

    private func unblock(_ url: String) {
        setBlocked(RelayMatrix.unblocking(url, blocked: blocked))
    }

    private func setBlocked(_ new: [String]) {
        guard new != blocked else { return }
        configService.config.blockedRelays = new
        refreshSuggestions()
        blockedPublishTask?.cancel()
        blockedPublishTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            blockedPublishTask = nil
            NostrService.shared.publishBlockedRelayList()
        }
    }

    // MARK: - Recommended

    private func refreshSuggestions() {
        followSuggestions = RelayMatrix.followSuggestions(
            follows: FeedService.shared.followedPubkeys, outbox: NostrService.shared.outboxRelays,
            lists: lists, blocked: blocked, pinned: [ownRelay, ownInbox])
        probe.probe(RelayMatrix.wellKnownRelays.filter { !RelayBlocklist.isBlocked($0) } + followSuggestions.map(\.url))
    }

    private var picks: [L.Pick] {
        guard let draft, !checking else { return [] }
        var milliseconds: [String: Int] = [:]
        for (key, result) in probe.results {
            if case .answered(let ms) = result { milliseconds[key] = ms }
        }
        let fast = RelayMatrix.fastest(RelayMatrix.wellKnownRelays, milliseconds: milliseconds, lists: lists, blocked: blocked,
                                       pinned: [ownRelay, ownInbox])
            .map { (url: $0, ms: milliseconds[RelayMatrix.key($0)] ?? 0) }
        let follows = followSuggestions.filter {
            if case .unreachable = probe.result(for: $0.url) { return false }
            return true
        }
        return L.picks(draft, follows: follows, fastest: fast, blocked: blocked)
    }

    private var problems: [RelayMatrix.Problem] {
        guard let draft else { return [] }
        var published = RelayDraft.yoursLists(draft)
        if !ownRelay.isEmpty {
            published.read.append(ownRelay)
            published.write.append(ownRelay)
        }
        return RelayMatrix.problems(published, ownDMInbox: ownInbox, unreachable: [])
    }

    // MARK: - Body

    /// On the Mac a Form, like the other Settings pages: those sit in one
    /// scroll view, where a List gets no height and the page was empty.
    @ViewBuilder
    private var list: some View {
        #if os(macOS)
        Form { sections }.groupedFormStyleCompat()
        #else
        List { sections }
        #endif
    }

    @ViewBuilder
    private var sections: some View {
        RelaysSimpleView(
            draft: draft, checking: checking, online: network.online,
            ownRelay: ownRelay, ownInboxes: ownInboxes, problems: problems, picks: picks,
            result: { probe.result(for: $0) },
            set: { url, list, on in edit { L.set($0, url: url, list: list, on: on) } },
            add: { list in newRelay = ""; addingTo = list },
            addPick: { pick in edit { RelayDraft.add($0, url: pick.url, jobs: pick.jobs) } },
            fix: askFix,
            checkAgain: checkAgain,
            open: { relayPage = $0 },
            openAdvanced: { showingAdvanced = true },
            readOnly: readOnly)
        if offersUsePublished {
            Section {
                Button(L.usePublishedTitle, action: usePublished)
            } footer: {
                Text(L.usePublishedFooter)
            }
        }
    }

    var body: some View {
        list
        #if os(iOS)
        .listStyle(.insetGrouped)
        // Speeds are kept app-wide for a few minutes; pulling asks again.
        .refreshable { checkAgain() }
        #endif
        .safeAreaInset(edge: .bottom) {
            if draft != nil, !checking, changes > 0 { saveBar }
        }
        #if os(iOS)
        // Leaving with unsaved edits asks first: nothing was saved or published.
        .navigationBarBackButtonHidden(changes > 0)
        #endif
        .interactiveDismissDisabled(changes > 0)
        .onChange(of: changes > 0, initial: true) { _, unsaved in leaveGuard.hasChanges = unsaved }
        .toolbar {
            if inSheet && changes == 0 {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            #if os(iOS)
            if changes > 0 {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        confirmingDiscard = true
                    } label: {
                        Label("Back", systemImage: "chevron.backward")
                    }
                }
            }
            #endif
        }
        .alert(L.Words.add, isPresented: Binding(get: { addingTo != nil }, set: { if !$0 { addingTo = nil } })) {
            TextField("relay.example.com", text: $newRelay)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .autocorrectionDisabled(true)
            Button(L.Words.addButton) { addTyped() }
            Button(L.Health.cancel, role: .cancel) {}
        } message: {
            Text(L.Words.addFooter)
        }
        .sheet(isPresented: Binding(get: { relayPage != nil }, set: { if !$0 { relayPage = nil } })) {
            if let url = relayPage {
                RelayStatusPage(
                    url: url, probe: probe,
                    jobs: { rows.first { $0.id == RelayMatrix.key(url) && !$0.removed && $0.entry.section == .yours }?.jobs },
                    set: { job, on in
                        let list: L.List = job == .write ? .posts : job == .read ? .read : .messages
                        edit { L.set($0, url: url, list: list, on: on) }
                    },
                    block: { block(url); relayPage = nil },
                    remove: { edit { RelayDraft.remove($0, key: RelayMatrix.key(url)) }; relayPage = nil })
            }
        }
        .sheet(isPresented: $showingAdvanced) {
            RelaysAdvancedView(
                rows: rows,
                searchEmpty: !lists.search.contains { !HavenConfig.normalizedRelayURL($0).isEmpty },
                blocked: blocked,
                refusedCertificates: refusedCertificates,
                toggle: { key, job in edit { RelayDraft.toggle($0, key: key, job: job) } },
                useDefaultSearch: {
                    edit { RelayDraft.resetSearch($0, defaults: SearchRelayDefaults.effective(stored: nil), pinned: pinned) }
                },
                unblock: unblock,
                trust: { hostPort in
                    LocalTLSTrust.forget(hostPort)
                    refusedCertificates = LocalTLSTrust.refusedHosts
                },
                startOver: { edit(L.startOver) },
                locked: draft == nil || checking,
                readOnly: readOnly)
        }
        .sheet(isPresented: $confirming) {
            if let plan { RelaySaveSheet(plan: plan, changes: changes, save: { save() }, hasAccount: draft?.published.hasAccount ?? true,
                                          publishAnyway: { save(confirmedNoList: true) }) }
        }
        .confirmationDialog(fixing.map { L.Health.confirmTitle($0.added.map(RelayMatrix.label)) } ?? "",
                            isPresented: Binding(get: { fixing != nil }, set: { if !$0 { fixing = nil } }),
                            titleVisibility: .visible, presenting: fixing) { ask in
            Button(L.Health.confirm) {
                draft = ask.next
                fixing = nil
                save(confirmedNoList: ask.noList != nil)
            }
            Button(L.Health.cancel, role: .cancel) { fixing = nil }
        } message: { ask in
            Text(L.fixConfirmBody(fix: ask.fix, others: ask.others, noList: ask.noList))
        }
        .confirmationDialog(L.Words.discard(changes),
                            isPresented: Binding(get: { confirmingDiscard || leaveGuard.pendingLeave != nil },
                                                 set: { if !$0 { confirmingDiscard = false; leaveGuard.cancel() } }),
                            titleVisibility: .visible) {
            Button(L.Words.discardButton, role: .destructive) {
                if leaveGuard.pendingLeave != nil { leaveGuard.proceed() } else { dismiss() }
            }
            Button(L.Words.keepEditing, role: .cancel) {}
        } message: {
            Text(L.Words.discardBody)
        }
        .onAppear {
            leaveGuard.hasChanges = changes > 0
            searchRelays = SearchRelaySettings.relays
            probe.probe(([ownRelay] + ownInboxes + rows.map(\.url)).filter { !$0.isEmpty })
            loadDraft()
            refreshSuggestions()
        }
        // Another account: its own lists, never the last one's draft (#3939).
        .onReceive(configService.$activeAccountHexPubkey.removeDuplicates().dropFirst()) { _ in
            draft = nil
            trail.switchedAccount()
            checking = true
            loadDraft()
        }
        .onReceive(NotificationCenter.default.publisher(for: LocalTLSTrust.certificateChanged)) { _ in
            refusedCertificates = LocalTLSTrust.refusedHosts
        }
        .onDisappear {
            // Gone: the next page isn't held up.
            leaveGuard.cancel()
            leaveGuard.hasChanges = false
            // Leaving mid-debounce must not drop the blocked list publish.
            if blockedPublishTask != nil {
                blockedPublishTask?.cancel()
                NostrService.shared.publishBlockedRelayList()
            }
        }
    }

    /// The Add alert: into the list it was opened from. An address only this
    /// network can reach goes under Advanced › Used only on this device.
    private func addTyped() {
        guard let list = addingTo else { return }
        addingTo = nil
        guard let url = RelayMatrix.relayURL(from: newRelay) else {
            ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill", message: L.Words.notAnAddress, tone: .error, seconds: 5)
            return
        }
        if !RelayDraft.listable(url) {
            edit { RelayDraft.add($0, url: url, jobs: [list.job]) }
            ActionToastManager.shared.show(icon: "info.circle.fill", message: L.Words.privateAddress, tone: .warning, seconds: 6)
            return
        }
        edit { L.set($0, url: url, list: list, on: true) }
    }

    private var saveBar: some View {
        VStack(spacing: 6) {
            Button {
                confirming = true
            } label: {
                Text(L.Words.save(changes))
                    .font(.appBody.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(.havenPurple)
            .disabled(saveProblem != nil)
            if let saveProblem {
                Text(saveProblem).font(.appCaption).foregroundColor(.red).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

/// Whether this device has a network path, for the health line's offline state.
@MainActor
final class RelaysNetworkWatch: ObservableObject {
    @Published private(set) var online = true
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor [weak self] in self?.online = up }
        }
        monitor.start(queue: DispatchQueue(label: "relays.network.watch"))
    }

    deinit { monitor.cancel() }
}
