import SwiftUI
import Combine

/// One profile's notes, the notes that tag it, its kind 0 and contact list,
/// and its followers, streamed from the relays it is likely to be on and paged
/// back as the tabs scroll. Shared by your own profile and everyone else's;
/// the screens differ, the loading does not.
@MainActor
final class ProfileFeedLoader: ObservableObject {
    let pubkey: String
    /// Your own profile counts followers from your relay's ledger, which is
    /// complete, and lists who you follow from the feed's own follow list.
    /// Anyone else's come from what the relays return.
    let usesOwnLedger: Bool

    init(pubkey: String, usesOwnLedger: Bool) {
        self.pubkey = pubkey
        self.usesOwnLedger = usesOwnLedger
        // "Delete file and post" from a Media tile takes the post down; drop
        // it here too, or its tile stays up showing a missing file.
        deletedObserver = NotificationCenter.default.publisher(for: .havenOwnEventsDeleted)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let ids = note.object as? Set<String> else { return }
                self.profileNotes.removeAll { ids.contains($0.id) }
                self.heldNotes.removeAll { ids.contains($0.id) }
                self.rebucket()
            }
        // A note you just posted goes on your own profile at once.
        postedObserver = NotificationCenter.default.publisher(for: .havenOwnNotePosted)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let posted = note.object as? FeedNote,
                      OwnPostedNote.belongs(author: posted.pubkey, id: posted.id, onProfileOf: self.pubkey,
                                            have: self.profileNotes.map(\.id) + self.heldNotes.map(\.id)) else { return }
                self.profileNotes.insert(posted, at: 0)
                self.rebucket()
            }
    }

    var nostrService: NostrService { .shared }
    var feedService: FeedService { .shared }
    var config: HavenConfig { ConfigService.shared.config }
    private var deletedObserver: AnyCancellable?
    private var postedObserver: AnyCancellable?

    // MARK: - What the screen reads

    @Published var selectedSection: ProfileSection = .notes
    /// The Tagged tab's "from outside your web" fold is open.
    @Published var showsOutsideTagged = false

    // Not published: views read `buckets`, which every change to these
    // rebuilds, so publishing them too only sent extra change notices.
    private(set) var profileNotes: [FeedNote] = []
    /// This person's posts below the paging floor, newest first: a relay
    /// that may still hold newer posts has not paged down to them yet, so
    /// showing them would put them under a gap (`ProfilePagingCursors`).
    private(set) var heldNotes: [FeedNote] = []
    private(set) var taggedNotes: [FeedNote] = []
    /// The lists the tabs and counts read, worked out once per change to the
    /// notes rather than many times on every redraw.
    @Published private(set) var buckets = ProfileNoteBuckets()
    @Published var isLoadingNotes = false
    /// False until the first load starts, so the first frame reads
    /// "Loading…" rather than "No notes yet".
    @Published var notesLoadStarted = false
    @Published var isLoadingOlderNotes = false
    @Published var hasMoreNotes = true
    @Published var isLoadingOlderTaggedNotes = false
    @Published var hasMoreTaggedNotes = true

    // Following / followers
    @Published var followingCount: Int?
    @Published var followsMe = false
    /// This profile's follows, in contact-list order (other profiles only;
    /// your own come from the feed's follow list).
    @Published var followingList: [String] = []
    @Published var followersCount: Int?
    /// Follower → created_at of their list naming this profile.
    @Published var followerSeenAt: [String: Int64] = [:]
    @Published var followersExhausted = false
    /// Finished follower pages; the list's loader is keyed on it so it asks
    /// again after a page that brought nobody new.
    @Published var followerPagesDone = 0
    /// Largest NIP-45 COUNT any relay gave for this profile's followers.
    @Published var relayFollowerCount: Int?
    /// Vertex's count, the one npub.world shows. Preferred when it answers.
    @Published var vertexFollowerCount: Int?
    /// Vertex's following count from the same answer. Preferred over the
    /// contact list's length when it answers.
    @Published var vertexFollowsCount: Int?
    /// Your own followers on your relay's ledger, spam left out: the rows
    /// your Followers list shows. Only set when `usesOwnLedger`.
    @Published var ownLedgerCount: Int?
    /// Your own ledger, less followers outside your web: "N in web of
    /// trust" while Follower Counts from Vertex is off. Own profile only.
    @Published var ownInsideCount: Int?

    // MARK: - Bookkeeping

    var followerPubkeys = Set<String>()
    var followerPageSubId: String?
    var followerPageToken = 0
    /// Relays that have not answered the follower page in flight.
    var followerPagePending = Set<Int>()
    /// The follower page's own connections, apart from the notes'.
    var followerClients: [WebSocketClient] = []
    var followerCancellables = Set<AnyCancellable>()
    var followerPageCountBefore = 0
    var quietFollowerPages = 0
    /// created_at of the kind 0 and kind 3 now shown. Each relay answers with
    /// its own copy and the answers arrive in any order, so an older copy from
    /// a slow relay must not replace a newer one already on screen.
    var shownMetadataAt: Int64 = 0
    var shownContactsAt: Int64 = 0

    /// Bumped by each opening load, so the fallback timer of an earlier load
    /// cannot end a later one early.
    var notesLoadToken = 0
    /// Relays of the opening load that have not answered yet (EOSE, CLOSED or
    /// a failed connection). Loading ends when the last one answers, not the
    /// first: the phone's own relay always answers first, and for someone
    /// else it usually has nothing.
    var openingPending = Set<Int>()
    /// Which of the opening load's relays are this person's own (their
    /// write relays, or the fallback relays standing in), as indices into
    /// `profileLinks`, and how many of them have sent EOSE.
    var openingWriteRelays = Set<Int>()
    var openingWriteFinished = 0
    /// Posts drawn from the last visit (`ProfileNotesSnapshot`), and what
    /// the relays of the opening load sent: their ids, the oldest, and how
    /// many each relay sent (one at its `limit` may have more).
    var snapshotNotes: [FeedNote] = []
    var openingFetchedIds = Set<String>()
    /// Each relay's place in paging back through this person's posts, by
    /// `relayKey`. Kept across a refresh and a return to the page.
    var cursors = ProfilePagingCursors(limit: ProfileFeedLoader.openingNotesLimit)
    /// The opening load's answers set the cursors: true on a first load,
    /// false on a refresh or a return, where pages have already gone
    /// further back than the opening's `limit` reaches.
    var openingFeedsCursors = true
    /// Relays asked by the page of older posts in flight, by `relayKey`.
    var olderPageRelays = Set<String>()
    /// The engine pages older posts (`loadOlderFromEngine`, lane A-X2): it
    /// keeps a cursor per relay itself, so `cursors` hold nothing back.
    /// Off again when the engine is down and the relays page instead.
    var engineOwnsPaging = false
    /// The engine said every relay has nothing older.
    var engineDone = false
    /// The opening load came back empty once and was tried again. Cleared
    /// when the page goes away or is refreshed.
    var retriedEmptyLoad = false
    /// A relay of the opening load timed out, failed to connect or refused
    /// (CLOSED) instead of sending EOSE. Only then is an empty load retried.
    var openingIncomplete = false
    /// Notes received but not yet on screen. They go in together a moment
    /// later, in one sort and one redraw, instead of one of each per event.
    let pending = PendingProfileNotes()
    var profileLinks: [ProfileRelayLink] = []
    /// The opening load's filters, so relays found later get the same REQ.
    var openingFilters: [Any] = []
    /// Relays the opening load has asked, as `relayKey`s.
    var askedRelays = Set<String>()
    var profileCancellables = Set<AnyCancellable>()
    var seenNoteIds = Set<String>()
    /// Followers received but not yet published, follower → newest
    /// created_at. Published with the notes in one flush: a page brings up
    /// to 100 lists per relay, and publishing each one redrew the whole
    /// page hundreds of times while it scrolled.
    var pendingFollowers: [String: Int64] = [:]
    /// Relay messages are parsed here, off the main thread, in arrival
    /// order (serial, so a relay's EOSE never overtakes its events).
    let parseQueue = DispatchQueue(label: "ProfileFeedLoader.parse", qos: .userInitiated)

    // Paging bookkeeping. A "page" is one round of `older-` REQs sent to every
    // connected relay under a single subscription id; it completes when they have
    // all answered (EOSE or CLOSED), or when the fallback timer fires — whichever
    // comes first. The token guards against a late timer finishing a newer page.
    var olderPageToken = 0
    var olderPageSubId: String?
    var olderPageAnswers = 0
    var olderPageExpected = 0
    var olderPageVisibleBefore = 0
    var olderPageSection: ProfileSection = .notes
    var autoPagedInARow = 0

    // Tagged notes (notes by others that tag/mention/repost/quote this user)
    var seenTaggedIds = Set<String>()
    var olderTaggedToken = 0
    var olderTaggedSubId: String?
    var olderTaggedAnswers = 0
    var olderTaggedExpected = 0
    var olderTaggedCountBefore = 0
    var olderTaggedVisibleBefore = 0
    var quietOlderTaggedPages = 0
    var autoPagedTaggedInARow = 0

    // MARK: - Ordering

    /// A TOTAL order: newest first, ties broken by id. Sorting on the timestamp
    /// alone leaves same-second notes in arrival order, which reshuffles on every
    /// event that lands, and makes `profileNotes.last` — the anchor every `until`
    /// page is built on — an arbitrary member of the tie group. At a page boundary
    /// that drops one note and re-requests another.
    private static func newestFirst(_ a: FeedNote, _ b: FeedNote) -> Bool {
        if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
        return a.id > b.id
    }

    /// Splits the notes into the tab lists. `mediaURLs` scans each note's
    /// text, so this runs when the notes change, never from `body`.
    /// Reposts get their own tab; everything else is a post or a reply.
    /// Media is this person's own pictures and video, posted or replied
    /// with — a repost's media is someone else's, so it stays out.
    /// Articles have their own tab (`ProfileExtrasLoader`, newest version of
    /// each); listing every saved version here too showed them twice.
    func rebucket() {
        let feed = feedService
        let next = ProfileBucketing.buckets(notes: profileNotes, tagged: taggedNotes, owner: pubkey,
                                            gate: feed.feedGate, authorOf: { feed.findNote(id: $0)?.pubkey })
        // Worked out here, once per change to the notes, not on every body
        // pass of the list (Profile perf review 11-27 #5: O(n) per pass).
        taggedOpen = next.taggedOutside.isEmpty ? next.tagged
            : (next.tagged + next.taggedOutside).sorted(by: Self.newestFirst)
        idsHashes = [.notes: Self.idsHash(next.top), .media: Self.idsHash(next.media),
                     .replies: Self.idsHash(next.replies), .reposts: Self.idsHash(next.reposts),
                     .tagged: Self.idsHash(next.tagged)]
        buckets = next
    }

    /// The Tagged tab with its outside fold open, in order.
    private(set) var taggedOpen: [FeedNote] = []
    /// A hash of each tab's note ids, for the list's engagement fetch key.
    private(set) var idsHashes: [ProfileSection: Int] = [:]

    private static func idsHash(_ notes: [FeedNote]) -> Int {
        var hasher = Hasher()
        for note in notes { hasher.combine(note.id) }
        return hasher.finalize()
    }

    /// The Tagged tab fetches no numbers (other people's posts), so its
    /// open fold needs no hash of its own.
    func idsHash(for section: ProfileSection) -> Int { idsHashes[section] ?? 0 }

    /// The floor moved: waiting posts it has passed come on. Posts already
    /// on the page stay, even when a late relay raises the floor
    /// (`ProfileFloorMove`). Also settles whether there is more to page for.
    func applyFloor() {
        if let moved = ProfileFloorMove.apply(shown: profileNotes, held: heldNotes, cursors: floorCursors,
                                              createdAt: { FeedEventTime.seconds($0.createdAt) },
                                              by: Self.newestFirst) {
            profileNotes = moved.shown
            heldNotes = moved.held
            rebucket()
        }
        let more = engineOwnsPaging ? !engineDone || !heldNotes.isEmpty : cursors.hasMore || !heldNotes.isEmpty
        if hasMoreNotes != more { hasMoreNotes = more }
    }

    func scheduleFlush() {
        guard !pending.scheduled else { return }
        pending.scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.flushPendingNotes() }
    }

    /// Puts the waiting notes on screen. Anything that reads the lists to
    /// decide something (paging, end of loading) flushes first.
    func flushPendingNotes() {
        pending.scheduled = false
        flushPendingFollowers()
        guard !pending.notes.isEmpty || !pending.tagged.isEmpty else { return }
        if !pending.notes.isEmpty {
            // Posts under the floor wait for the relays to page down to them.
            let split = floorCursors.split(pending.notes) { FeedEventTime.seconds($0.createdAt) }
            profileNotes.append(contentsOf: split.shown)
            profileNotes.sort(by: Self.newestFirst)
            if !split.held.isEmpty {
                heldNotes.append(contentsOf: split.held)
                heldNotes.sort(by: Self.newestFirst)
            }
            pending.notes.removeAll()
        }
        if !pending.tagged.isEmpty {
            taggedNotes.append(contentsOf: pending.tagged)
            taggedNotes.sort(by: Self.newestFirst)
            pending.tagged.removeAll()
        }
        rebucket()
    }

    private func flushPendingFollowers() {
        guard !pendingFollowers.isEmpty else { return }
        var seenAt = followerSeenAt
        for (follower, at) in pendingFollowers {
            followerPubkeys.insert(follower)
            seenAt[follower] = max(seenAt[follower] ?? 0, at)
        }
        pendingFollowers.removeAll()
        if seenAt != followerSeenAt { followerSeenAt = seenAt }
        if followersCount != followerPubkeys.count { followersCount = followerPubkeys.count }
    }

    // MARK: - Tabs

    func notes(for section: ProfileSection) -> [FeedNote] {
        switch section {
        case .notes: return buckets.top
        case .media: return buckets.media
        case .replies: return buckets.replies
        case .reposts: return buckets.reposts
        case .tagged:
            return showsOutsideTagged && ConfigService.shared.config.showsOutsideUnderPosts ? taggedOpen : buckets.tagged
        case .shop, .articles, .divines, .music: return []
        }
    }

    var currentSectionNotes: [FeedNote] { notes(for: selectedSection) }

    /// True until paging has found no older notes. A short profile shows the
    /// sentinel at once, so it pages to the end and drops the "+" quickly.
    func hasMore(for section: ProfileSection) -> Bool {
        switch section {
        case .notes, .media, .replies, .reposts: return hasMoreNotes
        case .tagged: return hasMoreTaggedNotes
        default: return false
        }
    }

    /// More may be older AND there is a note to page back from. A profile
    /// with nothing at all has no anchor, so it has nothing to look back for.
    func canPageOlder(for section: ProfileSection) -> Bool {
        guard hasMore(for: section), !profileLinks.isEmpty else { return false }
        return section == .tagged ? !taggedNotes.isEmpty : !profileNotes.isEmpty
    }

    func isLoadingOlder(for section: ProfileSection) -> Bool {
        section == .tagged ? isLoadingOlderTaggedNotes : isLoadingOlderNotes
    }

    /// Asks for the page before the oldest note of the tab's own stream.
    func loadOlder(for section: ProfileSection) {
        if section == .tagged { loadOlderTaggedNotes() } else { loadOlderProfileNotes() }
    }

    /// Automatic pages already spent on each empty tab. Capped so a tab that
    /// is empty for good (someone who never reposts) cannot walk the whole
    /// archive on its own; past the cap the tab offers "Look further back".
    private var emptyTabPages: [ProfileSection: Int] = [:]

    /// An empty tab is on screen with nothing in flight: page back for it,
    /// up to 8 pages. Called again each time a page finishes, so a tab
    /// chosen while another tab's page was loading still gets its turn.
    func autoPageEmptyTab(_ section: ProfileSection) {
        guard notes(for: section).isEmpty, canPageOlder(for: section),
              !isLoadingOlder(for: section) else { return }
        let spent = emptyTabPages[section, default: 0]
        guard spent < 8 else { return }
        emptyTabPages[section] = spent + 1
        loadOlder(for: section)
    }

    // MARK: - Follow counts

    /// The Followers number, for deciding whether the list may hold more
    /// to load. See `followersTotal`.
    var displayedFollowersCount: Int? { followersTotal?.count }

    /// Who this profile follows: your own from the feed's follow list, which
    /// is the one you edit; anyone else's from their newest contact list.
    var followingPubkeys: [String] {
        usesOwnLedger ? feedService.followedPubkeys.filter { $0 != pubkey } : followingList
    }

    var followingCountShown: Int? {
        usesOwnLedger ? feedService.followedPubkeys.filter { $0 != pubkey }.count : followingCount
    }
}
