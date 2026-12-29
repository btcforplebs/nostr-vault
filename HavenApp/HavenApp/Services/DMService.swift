import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif
import Combine

// MARK: - DMService

@MainActor
class DMService: ObservableObject {
    static let shared = DMService()

    @Published var conversations: [DMConversation] = [] {
        didSet { trustMemo.conversationsChanged() }
    }
    @Published var isLoading: Bool = false
    /// Messages that arrived but the signer could not open yet (remote signer
    /// offline, slow or refused). Shown on the Messages screen, retried on
    /// their own, and again on every refresh.
    @Published var waitingForSignerCount = 0
    /// The inbox's "hidden by muted words" row was tapped: those
    /// conversations show until the app restarts (DMService+MutedWords).
    @Published var showsMutedWordConversations = false

    /// The inbox as shown: conversations with a blocked person are hidden, and
    /// so are strangers outside your Web of Trust (`DMTrust`), who wait under
    /// `requestConversations`. Both stay in `conversations` (and on disk), so
    /// unblocking, trusting or answering brings them back.
    var visibleConversations: [DMConversation] { trustSplit.inbox }

    /// Conversations started by people outside your Web of Trust whom you
    /// never answered. Never in the unread badge, never notified.
    var requestConversations: [DMConversation] { trustSplit.requests }

    /// Worked out once per change to the conversations, the trust graph,
    /// blocks or muted words (`DMTrustSplitMemo`). It used to be worked out on
    /// every read: ~30-40 full scans of every message per incoming DM, and
    /// 36 a minute with the inbox idle (Messages perf review 2026-11-28 #2).
    private var trustSplit: DMTrustSplitMemo.Split {
        return trustMemo.split(DMTrustSplitMemo.Key(
            blocked: ConfigService.shared.activeAccountBlockedHexPubkeys,
            mutes: MuteListStore.shared.active,
            showsMuted: showsMutedWordConversations,
            own: loadedAccountPubkey)) { [self] in
            let unblocked = withoutMutedWords(
                BlockedPeople.visibleConversations(conversations, blocked: ConfigService.shared.activeAccountBlockedHexPubkeys) { $0.id })
            return DMTrust.split(unblocked, trusted: dmTrusted, own: [loadedAccountPubkey],
                                 counterparty: { $0.id },
                                 youWrote: { $0.messages.contains(where: \.isFromMe) })
        }
    }
    let trustMemo = DMTrustSplitMemo()

    /// Whether a conversation with `counterparty` belongs in the inbox.
    func isInboxConversation(_ counterparty: String) -> Bool {
        let youWrote = conversations.first(where: { $0.id == counterparty })?
            .messages.contains(where: \.isFromMe) ?? false
        return DMTrust.isInbox(counterparty: counterparty, youWrote: youWrote,
                               trusted: dmTrusted, own: [loadedAccountPubkey])
    }

    /// Your Web of Trust for DMs: the relay's saved graph plus who you follow
    /// now. Followers are not in it. Kept here, not read per render, because
    /// the graph is thousands of keys.
    var dmTrusted: Set<String> = [] {
        didSet { if dmTrusted != oldValue { trustMemo.trustChanged(); objectWillChange.send() } }
    }

    var totalUnreadCount: Int { trustSplit.unread }

    var inboxClient: WebSocketClient?       // /chat (NIP-17 gift wraps)
    var nip04Client: WebSocketClient?        // /inbox (NIP-04 legacy DMs)
    var externalClients: [WebSocketClient] = [] // temporary external relay clients
    /// Signed-in DM reads kept for the next fetch (DMService+SignedInReads).
    var signedInReads = DMSignedInReads<DMReadAuthLink>()
    var cancellables = Set<AnyCancellable>()
    /// Subscriptions tied to the current chat/NIP-04 clients.
    /// Cancelled on reconnect to prevent stale clients from firing events.
    var connectionCancellables = Set<AnyCancellable>()
    var seenGiftWrapIds = Set<String>()
    private let maxSeenGiftWrapIds = 10_000

    /// Gift wraps that opened to something that is not a chat message (or
    /// could never be opened). Saved per account, so a launch does not send
    /// them to a remote signer again — with NIP-46 each one costs the user's
    /// signer two NIP-44 decrypts, every launch, forever.
    var unreadableGiftWrapIds = Set<String>()
    let maxUnreadableGiftWrapIds = 5_000
    /// Reactions whose conversation has no message here yet (wraps open
    /// newest first, so a reaction can come before its message), by
    /// conversation id. Moved onto the conversation once it exists.
    var parkedReactions: [String: MessageReactionSet] = [:]

    /// Gift wraps the signer did not open, by id, waiting for another try.
    /// A failure used to leave the id in `seenGiftWrapIds`, so the wrap was
    /// skipped for the rest of the session: the relay's notification went out,
    /// and the message only appeared after the app was relaunched.
    var signerWaiting: [String: NostrEvent] = [:]
    /// The signer's two lines, by event kind (1059 and 4).
    var signerLines: [Int: DMSignerLine] = [:]
    /// What the signer refused, saved per account: its relay is not asked for
    /// it again, so without the file a relaunch would lose it.
    var refusedEvents: [String: NostrEvent] = [:]
    /// Own relays that want a sign-in before they hand out messages, for an
    /// account whose signer is only asked on a tap (DMService+SignInHint).
    @Published var relaysAskingSignIn: [String] = []
    /// Wraps the signer refused: asked about again only by Retry
    /// (DMSignerPolicy, signer audit item 5).
    var refusedWraps = DMRefusedWraps()
    /// Signer work was held because the app was not in front. Only then does
    /// becoming active resume it: Control Center, an alert or the Face ID
    /// sheet going away must not send the waiting wraps to a bunker again.
    var signerWorkHeld = false

    /// /inbox (NIP-04 and the gift wraps stored there) reconnects on its own,
    /// like /chat. Before, it came back only when the app returned to the
    /// foreground, so with the app open new DMs stopped reaching the inbox
    /// while the relay still announced them.
    var inboxReconnectTask: Task<Void, Never>?
    var inboxReconnectAttempt = 0

    /// Gift wraps waiting to be opened. Drained newest first by at most
    /// `maxGiftWrapWorkers` at a time: the backlog used to start one Task per
    /// wrap at once, which flooded a remote signer with decrypt requests.
    var pendingGiftWraps: [NostrEvent] = []
    /// NIP-04 DMs waiting to be opened, one at a time like gift wraps. Until
    /// this account's cache has loaded they are only held: the cache says
    /// which are already in the inbox.
    var pendingNIP04: [NostrEvent] = []
    var nip04WorkerRuns = false
    var giftWrapWorkers = 0
    let maxGiftWrapWorkers = 1

    /// Rebuild the dedup set from retained conversation messages once it
    /// outgrows the cap — it otherwise accumulates an entry for every gift
    /// wrap ever observed across a long-running session.
    func trimSeenGiftWrapIdsIfNeeded() {
        guard seenGiftWrapIds.count > maxSeenGiftWrapIds else { return }
        seenGiftWrapIds = Set(conversations.flatMap { $0.messages.map { $0.id } })
            .union(conversations.flatMap { $0.reactionWrapIds })
            .union(unreadableGiftWrapIds)
    }
    var dmUpdateSubject = PassthroughSubject<Void, Never>()
    let processingQueue = DispatchQueue(label: "com.haven.dm-processing", qos: .userInitiated)
    /// The /chat AUTH challenge kept for one retry once the owner's bunker connects.
    var authRetry = PendingAuthRetry()
    var isAuthenticated = false
    var loadedAccountPubkey: String = ""
    /// Saves of the DM cache, off the main thread and coalesced (`DMCacheFile`).
    let cacheWriter = DMCacheWriter { data, url in
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try PrivateFile.write(data, to: url)
    }
    /// False while this account's cache is still being read (launch, account
    /// switch). Saves wait — the file holds history not in memory yet — and so
    /// do gift wraps, whose cached ids say which are already open.
    var cacheLoaded = false
    /// The saved chats are there but can't be opened yet (`loadAgainSoon`): the inbox says so.
    @Published var savedChatsWait = false
    /// A save asked for while `cacheLoaded` was false; done once it is.
    var cacheSaveWanted = false
    /// Which `loadConversations` call may apply its result: the newest.
    var cacheLoadGeneration: UInt64 = 0
    var switchGeneration: UInt64 = 0 // incremented on each account switch to invalidate stale callbacks

    // Watch-only (local signing with no usable key) can neither decrypt NIP-04
    // DMs nor sign NIP-42 AUTH. Without gating, a catch-up batch logs one
    // identical "no key" error per DM and every AUTH challenge logs a failure.
    // These latch the notice to once per incapable streak; reset on account switch.
    var warnedNIP04Unavailable = false
    var warnedAuthUnavailable = false

    /// Tracks event IDs already injected into the local relay to prevent duplicate writes.
    var injectedDmIds = Set<String>()
    let maxInjectedDmIds = 5_000

    /// When the last DM catch-up from external relays ran, to space them out,
    /// one per account (`DMCatchUp`).
    var lastExternalFetchTimestamp: Int64 {
        get { DMCatchUp.believable(Int64(UserDefaults.standard.integer(forKey: DMCatchUp.key(account: loadedAccountPubkey)))) }
    }
    /// The external fetch in flight: its account, start and how many relays sent EOSE.
    var externalCatchUp: DMCatchUp?
    /// Its reads, until every message they brought is open (`DMReadProgress`).
    var readProgress = DMReadProgress()

    private init() {
        loadedAccountPubkey = NostrService.shared.activeHexPubkey
        setupThrottling()
        loadConversations()
        deleteLeftoverMessages()
        followUnreadBadge()

        // React to account switches only (not every config save). Keyed on the
        // resolved hex key, not `activeAccountNpub`: a new account finishes setup
        // as the owner with `activeAccountNpub` still "", so an npub-keyed sink
        // never fired, this service kept the empty key it read while the setup
        // wizard was on screen, and every send failed with "No active account
        // loaded" until the app was relaunched.
        ConfigService.shared.$activeAccountHexPubkey
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleAccountSwitch()
            }
            .store(in: &cancellables)

        // Work held back while the app was not in front (a bunker is never
        // asked then) goes to the signer once it is.
        #if os(iOS)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.resumeSignerWorkInFront() }
            .store(in: &cancellables)
        #endif

        // Saves wait up to a second to coalesce; leaving the app writes them now.
        #if os(iOS)
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                self?.cacheWriter.flush()
                self?.closeSignedInReads()
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.cacheWriter.flushAndWait() }
            .store(in: &cancellables)
        #elseif os(macOS)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.cacheWriter.flushAndWait() }
            .store(in: &cancellables)
        #endif

        // A block or unblock changes what the inbox shows and the unread badge.
        NotificationCenter.default.publisher(for: NSNotification.Name("BlockedAccountsUpdated"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // FeedService holds the trust graph; read it after both singletons exist.
        Task { @MainActor [weak self] in
            guard let self else { return }
            let feed = FeedService.shared
            // Your web out to the Message Requests hop count (DMTrust).
            let hops = UserDefaults.standard.publisher(for: \.dmTrustHops).map { DMTrust.hops(saved: $0) }
                .removeDuplicates()
            let rank = DiscoveryReachStore.shared.$copy
                .map { copy in copy?.people.mapValues(\.hop) ?? [:] }
            feed.$wotPubkeys
                .combineLatest(feed.$followedPubkeys, hops, rank)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] wot, follows, hops, rank in
                    self?.dmTrusted = DMTrust.trusted(hops: hops, follows: follows, web: wot, rankHops: rank)
                }
                .store(in: &self.cancellables)
            // The saved graph, read and parsed off the main thread; the sink
            // above takes it when it lands. Read here synchronously, it held
            // a cold launch's first feed rows back by about 130 ms.
            if feed.wotPubkeys.isEmpty { await feed.loadWotPubkeysInBackgroundIfChanged() }
        }

        // Auto-connect when relay becomes available
        RelayProcessManager.shared.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self = self else { return }
                if state == .running && self.inboxClient == nil {
                    self.startListening()
                } else if state == .idle {
                    self.chatReconnectTask?.cancel()
                    self.chatReconnectTask = nil
                    self.chatReconnectAttempt = 0
                    self.connectionCancellables.removeAll()
                    self.inboxClient?.disconnect()
                    self.inboxClient = nil
                    self.nip04Client?.disconnect()
                    self.nip04Client = nil
                }
            }
            .store(in: &cancellables)
    }

    /// The conversation whose thread is on screen, so a notification for a
    /// message already in front of the user can stay quiet.
    var visibleConversation: String?

    /// The self-copy wraps this device sent, by wrap id, to the bubble each
    /// was sent for. Every DM you send also wraps a copy to yourself; this is
    /// how its notification is recognised without decrypting it (a NIP-46
    /// signer may not answer in time), and which bubble its echo replaces.
    var sentSelfWrapIds = DMSentSelfWraps()

    /// Your messages still waiting on their relays' answers, by message id
    /// (DMService+SendStatus).
    var pendingDeliveries: [String: DMService.PendingDelivery] = [:]

    /// Group-chat messages still waiting on every member's relays, by
    /// message id (DMService+RoomSending).
    var roomDeliveries: [String: DMService.PendingRoomDelivery] = [:]

    /// How to send a not-sent message again this run, by message id: the same
    /// text, file tags and kind, signed afresh (DMService+SendStatus).
    var resends: [String: () async throws -> Void] = [:]

    /// Messages a Try again is sending right now: no second try and no Remove until it ends.
    var resending: Set<String> = []

    /// One-time catch-up, per account, of your own sent copies stranded on
    /// your general (kind 10002) relays. Before the DM inbox list, a sent
    /// copy could go to those relays when your 10002 was found before your
    /// 10050, and no device reads DMs there. The regular fetch only reaches
    /// ~2 days back (gift wraps are backdated up to 2 days), so older copies
    /// are never found by it. This asks, with no time window, your newest
    /// published 10002 relays — fetched fresh, the cache can be long out of
    /// date — plus the cached ones and your DM inbox list. Marked done only
    /// after a fresh 10002 lookup answered and every relay was given its
    /// chance, so a launch without network tries again next time.
    var backfillRunning = false
    /// When each account's catch-up last ran in this app session.
    var backfillTried: [String: Date] = [:]

    /// Shared injection clients for writing fetched DMs into the local relay.
    /// Lazily connected and reused across a batch fetch to avoid per-event connections.
    var chatInjectionClient: WebSocketClient?
    var inboxInjectionClient: WebSocketClient?
    /// Pending events queued while the injection client is still connecting.
    var pendingChatInjections: [[String: Any]] = []
    var pendingInboxInjections: [[String: Any]] = []
    static let maxSignerRetries = 8

    // MARK: - /chat auto-reconnect

    /// Nothing used to redial a dead /chat socket: DMs stopped arriving until
    /// the app was next foregrounded or the relay restarted. Retry with
    /// backoff 1, 2, 4 … 60 s while the relay is running. In the background
    /// iOS suspends us anyway, and the foreground refresh() reconnects.
    var chatReconnectTask: Task<Void, Never>?
    var chatReconnectAttempt = 0
}

// MARK: - Array Extension

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

extension UserDefaults {
    /// The Message Requests hop count, observable for `DMService`. Its key
    /// is `DMTrust.hopsKey`; 0 when unset.
    @objc dynamic var dmTrustHops: Int { integer(forKey: DMTrust.hopsKey) }
}
