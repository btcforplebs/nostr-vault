import Foundation
import Combine
#if os(iOS)
import UIKit
#endif

/// NIP-29 groups for the active account (groups rebuild A2,
/// RESEARCH/NV_GROUPS_REBUILD_PLAN_2026_12_03.md): which groups it is in,
/// their names, members and messages, and one socket per group relay.
///
/// - Which groups: the account's kind 10009, read from its own relays, plus
///   joins and leaves made here until the list catches up. The last list
///   shown is saved, so rows appear before the network answers.
/// - Connects at launch (`start`, next to `DMService.startListening`) and on
///   account switch, not when a screen opens.
/// - Every send, join and leave ends in a state the screen can show
///   (`GroupService+Sending.swift`). Nothing is dropped silently.
/// - Group events stay here: they never reach the mesh, the Vault or the blast queue.
///
/// Android twin: service/groups/GroupService.kt.
@MainActor
final class GroupService: ObservableObject {
    static let shared = GroupService()

    struct GroupState: Equatable {
        var timeline = GroupTimeline()
        var info: GroupInfo?
        var admins: [GroupMember]?
        /// nil until the relay sends a 39002; a relay may hide it ("Members hidden by the relay").
        var members: [GroupMember]?
        /// The history REQ answered EOSE.
        var loaded = false
        /// The metadata REQ answered EOSE.
        var metadataLoaded = false
        /// Why the relay won't show this group (its CLOSED reason), shown on the row.
        var problem: String?
        /// The request that CLOSED was for; the relay answering it ends `problem`.
        var problemRole: SubRole?
        /// The group's voice room from its 39000, and who is in it (39004)
        /// (`GroupService+Voice.swift`).
        var voice: GroupVoiceSupport?
        var voiceParticipants: [String]?
        /// The newest 39000's tags, resent whole by an admin's 9002 edit.
        var metadataTags: [[String]]?
        /// Kind 7 reactions to its messages, by message id.
        var reactions = MessageReactionSet()
        /// created_at of the 39000 shown: an older copy (a re-sent REQ
        /// returns the stored one) never replaces a newer one.
        var metadataAt = 0
        /// The same for `members`: an old list must not take you out, or put you back.
        var membersAt = 0
        var removals = GroupRemovals()
    }

    /// A message of ours that hasn't come back from the relay yet.
    struct Outgoing: Identifiable, Equatable {
        let id: String
        let ref: GroupRef
        let text: String
        let createdAt: Int
        /// The signed tags (imeta, q, p, h…), so the copy put in the
        /// timeline at OK is the event that went out, not a bare one.
        var tags: [[String]] = []
        let frame: String
        var state: GroupSend.State
    }

    /// The account was taken out of a group, or the group was deleted (`receiveRemoval`).
    let removedFrom = PassthroughSubject<GroupRef, Never>()

    @Published private(set) var entries: [GroupList10009.Entry] = []
    // Set only by GroupService and its extensions (GroupService+Sending.swift).
    @Published var states: [GroupRef: GroupState] = [:]
    @Published var outgoing: [String: Outgoing] = [:]
    @Published private(set) var relayStates: [String: WebSocketClient.ConnectionState] = [:]
    /// The 10009 read finished (found or not) for this account.
    @Published private(set) var listLoaded = false
    /// Join requests waiting for an admin (`GroupService+Requests.swift`), oldest first.
    @Published var requested: [GroupRequestStore.Request] = []
    /// Each group relay's member list (NIP-43 13534, `GroupService+RelayInvite`), by relay URL;
    /// only for relays that support it, once the list came in.
    @Published var relayMembers: [String: Set<String>] = [:]
    /// The relay invite steps waiting for an answer (`GroupService+RelayInvite`).
    var relayInvite = GroupRelayInviteState()

    /// The account everything here belongs to. Every async step checks it.
    private(set) var account = ""
    var sockets: [String: GroupSocket] = [:]
    /// Subscription id → the group it reads, and what it is for.
    var subscriptions: [String: (ref: GroupRef, role: SubRole)] = [:]
    /// 39000-39002 that came before their relay's NIP-11 key, by relay
    /// URL, with their sub id: replayed (and checked) once the key is in.
    var parked: [String: [(event: GroupWireEvent, sub: String)]] = [:]
    static let parkedCap = 100
    var pendingJoins: [String: PendingJoin] = [:]
    var pendingLeaves: [String: PendingLeave] = [:]
    /// Chat sends waiting for their relay's OK, by event id.
    var machines: [String: GroupSend] = [:]
    /// How many times each chat send went out, so an old deadline can't fail a retry.
    var sendAttempts: [String: Int] = [:]
    /// Relays of joins in progress: signed in to, though not in the list yet.
    var joiningRelays: [String: Int] = [:]
    /// Joins the user cancelled while they were still being signed.
    var cancelledJoins = Set<GroupRef>()
    /// 9000s naming us whose signer isn't known to be an admin yet, by group.
    var heldPutUsers: [GroupRef: [GroupWireEvent]] = [:]
    /// The membership watch of each waiting request, by group (GroupService+Requests).
    var requestWatches: [GroupRef: String] = [:]
    /// Groups a preview screen is showing, and how many (GroupService+Requests).
    var previewing: [GroupRef: Int] = [:]
    /// The newest 10009 read or written here (GroupService+List.swift).
    var publishedList: GroupWireEvent?
    /// A 10009 write is running; another was asked for meanwhile.
    var listWriting = false
    var listWriteAgain = false
    /// Groups created closed here (GroupService+List.swift): never listed publicly.
    var createdClosed = Set<GroupRef>()
    var generation = 0
    /// The second of each group's last admin event (GroupService+Admin):
    /// the next one waits until a later second.
    var lastAdminSecond: [GroupRef: Int] = [:]
    /// Each group's last queued 9002 edit: the next waits for it (GroupService+Admin).
    var editTails: [GroupRef: Task<Void, Never>] = [:]
    private var nextSub = 0
    private var started = false
    /// The account's own write relays the last list read asked (lowercased).
    /// When its 10002 comes in later with others, the list is read again.
    private var listReadFrom = Set<String>()
    private var lifecycle = Set<AnyCancellable>()

    typealias SubRole = GroupSubRole

    struct PendingJoin {
        let ref: GroupRef
        var machine: GroupJoin
        let watch: String
        let frame: String
        let continuation: CheckedContinuation<GroupJoin.State, Never>
    }

    struct PendingLeave {
        let ref: GroupRef
        var machine: GroupSend
        let frame: String
        let continuation: CheckedContinuation<GroupSend.State, Never>
    }

    /// ws:// to this device: only for the local test relay, in a debug
    /// build launched with `NV_GROUPS_TEST_RELAY=1`. Never from plain DEBUG:
    /// a debug Mac build shares live data, and a hostile 10009 entry could
    /// otherwise point it at its own Vault port (Tron, #2940).
    nonisolated static var allowLoopback: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["NV_GROUPS_TEST_RELAY"] == "1"
        #else
        return false
        #endif
    }

    // MARK: - Start

    /// Connects the active account's groups. Safe to call often (every
    /// foreground and window open): it only redials sockets that are down.
    func start() {
        if lifecycle.isEmpty {
            ConfigService.shared.activeAccountSwitches
                .sink { [weak self] _ in self?.load(account: ConfigService.shared.activeAccountHexPubkey) }
                .store(in: &lifecycle)
            // The account's 10002 came in (or changed) after the list was
            // read: read the list again where the account keeps it.
            NostrService.shared.$outboxRelays
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.ownRelaysMayHaveChanged() }
                .store(in: &lifecycle)
            #if os(iOS)
            // Back in front: sockets the system dropped come back now, not at the next backoff step.
            NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.start() }
                .store(in: &lifecycle)
            #endif
            followUnreadBadge(into: &lifecycle)
            followLiveBadge(into: &lifecycle)
        }
        let active = ConfigService.shared.activeAccountHexPubkey
        guard started, active == account else {
            started = true
            load(account: active)
            return
        }
        sockets.values.forEach { $0.open() }
    }

    private func load(account next: String) {
        generation &+= 1
        for (_, p) in pendingJoins { p.continuation.resume(returning: .failed(Self.accountChanged)) }
        for (_, p) in pendingLeaves { p.continuation.resume(returning: .failed(Self.accountChanged)) }
        pendingJoins.removeAll()
        pendingLeaves.removeAll()
        machines.removeAll()
        sendAttempts.removeAll()
        joiningRelays.removeAll()
        cancelledJoins.removeAll()
        heldPutUsers.removeAll()
        requestWatches.removeAll()
        previewing.removeAll()
        requested = []
        resetRelayInvite()
        lastAdminSecond.removeAll()
        editTails.removeAll()
        sockets.values.forEach { $0.close() }
        sockets.removeAll()
        subscriptions.removeAll()
        parked.removeAll()
        states.removeAll()
        relayStates.removeAll()
        publishedList = nil
        listLoaded = false
        listReadFrom.removeAll()
        account = next
        outgoing = Self.unsent(account: next)
        entries = []
        updateRelayKeys()
        guard !next.isEmpty else { return }
        requested = GroupRequestStore.load(account: next).requests
        apply(GroupListStore.load(account: next).shown)
        Task { await refreshList() }
    }

    static let accountChanged = "You switched accounts."

    private func ownRelaysMayHaveChanged() {
        guard !account.isEmpty else { return }
        let own = Set(NostrService.ownListRelays(for: account).map { $0.lowercased() })
        guard !own.isEmpty, !own.isSubset(of: listReadFrom) else { return }
        listReadFrom.formUnion(own)
        Task { await refreshList() }
    }

    /// Reads the account's newest kind 10009 from its own relays and shows it,
    /// with this device's joins and leaves on top. A failed read keeps the saved rows.
    func refreshList() async {
        let gen = generation, me = account
        guard !me.isEmpty else { return }
        let config = ConfigService.shared.config
        var own = NostrService.ownListRelays(for: me)
        if own.isEmpty {
            // No 10002 here yet (a fresh launch): look it up first, as Android
            // does, so the list is read where the account keeps it. Without it
            // only the default relays were asked, and an old empty copy there
            // won (Tory e481a243 + ea31e156).
            if let list = await NostrService.shared.fetchNewestReplaceable(
                kind: 10002, for: me, alsoAsk: Array(config.readRelays.prefix(3)) + NostrService.profileIndexRelays) {
                guard gen == generation else { return }
                NostrService.shared.applyRelayList(ProfileRepository.parseRelayListTags(list.tags),
                                                   pubkey: list.pubkey, createdAt: list.created_at)
                own = NostrService.ownListRelays(for: me)
            }
            guard gen == generation else { return }
        }
        listReadFrom = Set(own.map { $0.lowercased() })
        let relays = GroupList10009.readRelays(own: own, write: config.blastrRelays(forAccount: me),
                                               read: config.readRelays, profile: NostrService.profileIndexRelays)
        let found = await NostrService.shared.fetchEvents(
            filter: ["kinds": [GroupKinds.simpleGroupsList], "authors": [me], "limit": 3], from: relays)
        guard gen == generation else { return }
        let wire = found.map {
            GroupWireEvent(id: $0.id, pubkey: $0.pubkey, createdAt: Int($0.created_at), kind: $0.kind, tags: $0.tags, content: $0.content)
        }
        let newestFound = GroupList10009.newest(wire, author: me)
        var privateTags: [[String]]? = []
        if let newestFound { privateTags = await Self.privateGroupTags(newestFound.content, author: me) }
        guard gen == generation else { return }
        var store = GroupListStore.load(account: me)
        // A read that finished first (an earlier launch's, or one before the
        // 10002 came in) may have held a newer copy: never step back to an older one.
        // (Android refreshList does the same.)
        if let newest = newestFound,
           publishedList.map({ GroupList10009.newest([newest, $0], author: me) == newest }) ?? true {
            publishedList = newest
            store.remote = listEntries(newest, privateTags: privateTags, held: store.remote)
            GroupListStore.save(store, account: me)
        }
        apply(store.shown)
        listLoaded = true
        // Joins and leaves an earlier write couldn't save are tried again.
        writeList()
    }

    // MARK: - Rows and sockets

    /// Shows `next`, saves it, and opens or closes subscriptions to match.
    func apply(_ next: [GroupList10009.Entry]) {
        entries = next
        var store = GroupListStore.load(account: account)
        store.shownTags = GroupList10009.tags(next)
        GroupListStore.save(store, account: account)
        let wanted = Set(next.map(\.ref))
        for (id, sub) in subscriptions where sub.role != .joinWatch && !wanted.contains(sub.ref)
            && !pendingJoins.values.contains(where: { $0.ref == sub.ref }) && !keepsMetadata(sub.ref) {
            sockets[sub.ref.relayURL]?.unsubscribe(id)
            subscriptions[id] = nil
            states[sub.ref] = nil
        }
        for ref in wanted { watch(ref, content: true) }
        for ref in previewing.keys { followPageChat(ref) }
        watchRequests()
        closeIdleSockets()
        updateRelayKeys()
    }

    /// Opens the metadata (and, for a group we're in, the content) REQs for `ref`.
    func watch(_ ref: GroupRef, content: Bool) {
        let socket = socket(for: ref.relayURL)
        if states[ref] == nil { states[ref] = GroupState() }
        if !subscriptions.values.contains(where: { $0.ref == ref && $0.role == .metadata }) {
            let id = subId("gm")
            subscriptions[id] = (ref, .metadata)
            socket.subscribe(id, filters: GroupFrames.metadataFilters(ref))
        }
        if content, !subscriptions.values.contains(where: { $0.ref == ref && $0.role == .content }) {
            let id = subId("gc")
            subscriptions[id] = (ref, .content)
            socket.subscribe(id, filters: [GroupFrames.contentFilter(ref), GroupFrames.reactionFilter(ref),
                                           GroupFrames.removalFilter(ref)])
        }
        socket.open()
    }

    /// Asks for `ref` again from scratch: after a join, the relay answers
    /// REQs it refused before ("not a member").
    func reopen(_ ref: GroupRef) {
        for (id, sub) in subscriptions where sub.ref == ref && sub.role != .joinWatch {
            sockets[ref.relayURL]?.unsubscribe(id)
            subscriptions[id] = nil
        }
        states[ref]?.problem = nil
        watch(ref, content: true)
    }

    func subId(_ prefix: String) -> String {
        nextSub += 1
        return "\(prefix)-\(nextSub)"
    }

    func socket(for url: String) -> GroupSocket {
        if let s = sockets[url] { return s }
        let s = GroupSocket(url: url)
        let gen = generation
        s.onFrame = { [weak self, weak s] frame in
            guard let self, let s, gen == self.generation else { return }
            self.handle(frame, from: s)
        }
        s.onRelayKey = { [weak self, weak s] _ in
            guard let self, let s, gen == self.generation else { return }
            self.replayParked(from: s)
        }
        s.onState = { [weak self] state in
            guard let self, gen == self.generation else { return }
            self.relayStates[url] = state
        }
        sockets[url] = s
        return s
    }

    func closeIdleSockets() {
        for (url, s) in sockets where !s.hasSubscriptions && joiningRelays[url] == nil
            && !outgoing.values.contains(where: { $0.ref.relayURL == url && $0.state == .sending })
            && !pendingLeaves.values.contains(where: { $0.ref.relayURL == url }) {
            s.close()
            sockets[url] = nil
            relayStates[url] = nil
            parked[url] = nil
        }
    }

    /// The relays `RelayAuthResponder` may sign in to for groups: those of
    /// the rows and of joins in progress.
    func updateRelayKeys() {
        let urls = entries.map(\.ref.relayURL) + Array(joiningRelays.keys) + requested.map(\.ref.relayURL)
        if GroupRelayKeys.set(urls, account: account) {
            RelayAuthResponder.shared.update(NostrService.relayAuthPolicy())
        }
    }

    // MARK: - Frames

    /// Every frame counts only on the socket of the relay it is about
    /// (`GroupRouting`): sub ids and event ids are ours, and another group
    /// relay could send them too.
    func handle(_ frame: GroupSocket.Frame, from socket: GroupSocket) {
        guard sockets[socket.url] === socket else { return }
        if handleRelayInvite(frame, from: socket) { return }
        switch frame {
        case let .event(event, sub):
            guard let (ref, role) = GroupRouting.route(sub, from: socket.url, in: subscriptions) else { return }
            switch GroupRouting.verdict(for: event, relayKey: socket.relayKey) {
            case .accept: receive(event, ref: ref, role: role)
            case .wait:
                var list = parked[socket.url, default: []]
                if list.count >= Self.parkedCap { list.removeFirst() }
                list.append((event, sub))
                parked[socket.url] = list
            case .drop: break
            }
        case let .eose(sub):
            guard let (ref, role) = GroupRouting.route(sub, from: socket.url, in: subscriptions) else { return }
            if role == .content { states[ref]?.loaded = true }
            if role == .metadata { states[ref]?.metadataLoaded = true }
            if let state = states[ref], state.problem != nil,
               SubRole.recovers(refused: state.problemRole, answered: role) {
                states[ref]?.problem = nil
            }
        case let .answer(.closed(sub, message)):
            guard let (ref, role) = GroupRouting.route(sub, from: socket.url, in: subscriptions),
                  role != .joinWatch else { return }
            if GroupFrames.isAuthRequired(message), socket.awaitsAuthRetry(sub) { return }
            states[ref]?.problem = GroupFrames.isAuthRequired(message)
                ? Self.asksToSignIn(ref) : GroupFrames.reason(message)
            states[ref]?.problemRole = role
        case let .answer(answer):
            answered(answer, on: socket)
        }
    }

    /// The relay's key is in: what it sent before is checked now, in order.
    private func replayParked(from socket: GroupSocket) {
        for item in parked.removeValue(forKey: socket.url) ?? [] {
            handle(.event(item.event, subscription: item.sub), from: socket)
        }
        for ref in heldPutUsers.keys where ref.relayURL == socket.url { recheckHeldPutUsers(for: ref) }
    }

    /// The admins or the relay's key changed: held 9000s get another look.
    private func recheckHeldPutUsers(for ref: GroupRef) {
        guard let held = heldPutUsers.removeValue(forKey: ref) else { return }
        for event in held { confirmJoins(event, ref: ref) }
    }

    static func asksToSignIn(_ ref: GroupRef) -> String {
        "\(ref.host) asks you to sign in to show this group."
    }

    private func receive(_ event: GroupWireEvent, ref: GroupRef, role: SubRole) {
        switch event.kind {
        case GroupKinds.chat:
            guard role == .content, let message = GroupMessage(event: event, ref: ref, me: account) else { return }
            // One write to the published states per new message (none for a
            // repeat): each write redraws every observer and copies the timeline.
            if var state = states[ref], state.timeline.insert(message) {
                state.problem = nil
                states[ref] = state
                // After the history's EOSE it is new: the DM-style notice (LocalNotificationService+Groups).
                LocalNotificationService.shared.groupMessageArrived(message, ref: ref, live: state.loaded && isMember(ref))
            }
            if outgoing[event.id] != nil { outgoing[event.id] = nil; keepUnsent() }
        case GroupKinds.reaction:
            // Its `h` must be this group, like a message's.
            guard role == .content, event.firstTagValue("h") == ref.groupId,
                  let reaction = MessageReaction(id: event.id, pubkey: event.pubkey, content: event.content,
                                                 tags: event.tags, createdAt: Int64(event.createdAt)) else { return }
            states[ref]?.reactions.insert(reaction)
        case GroupKinds.deletion:
            // Only a reaction's own author can take it back (MessageReactionSet.delete).
            guard role == .content, event.firstTagValue("h") == ref.groupId else { return }
            let ids = event.tags.filter { $0.count >= 2 && $0[0] == "e" }.map { $0[1] }
            states[ref]?.reactions.delete(ids, by: event.pubkey, at: Int64(event.createdAt))
        case GroupKinds.metadata:
            guard GroupAdmin.isNewerMetadata(event.createdAt, than: states[ref]?.metadataAt ?? 0) else { break }
            if let info = GroupInfo(event: event, ref: ref) {
                states[ref]?.info = info
                states[ref]?.metadataAt = event.createdAt
                followPageChat(ref)
                groupDetailsSeen(ref, hidden: info.isPrivate || info.isClosed)
            }
            receiveVoice(event, ref: ref, relayKey: sockets[ref.relayURL]?.relayKey ?? .unknown)
        case GroupKinds.livekitParticipants:
            receiveVoice(event, ref: ref, relayKey: sockets[ref.relayURL]?.relayKey ?? .unknown)
        case GroupKinds.admins:
            if let list = GroupMember.list(from: event, ref: ref) {
                states[ref]?.admins = list
                recheckHeldPutUsers(for: ref)
            }
        case GroupKinds.members:
            if let list = GroupMember.list(from: event, ref: ref) { receiveMembers(list, at: event.createdAt, ref: ref) }
            confirmJoins(event, ref: ref)
            confirmRequest(event, ref: ref)
        case GroupKinds.putUser:
            confirmJoins(event, ref: ref)
            confirmRequest(event, ref: ref)
        case GroupKinds.removeUser, GroupAdmin.deleteGroupKind:
            if role == .content { receiveRemoval(event, ref: ref) }
        case GroupAdmin.deleteEventKind:
            if role == .content { receiveModeration(event, ref: ref) }
        default:
            break
        }
    }
}
