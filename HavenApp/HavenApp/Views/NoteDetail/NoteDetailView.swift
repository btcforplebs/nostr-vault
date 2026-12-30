import SwiftUI
import Combine


struct NoteDetailView: View {
    let note: FeedNote
    /// The reposter when this page opened from a repost (`init`).
    let repostedBy: String?

    /// A repost opens the note it reposted: the thread, likes, zaps and
    /// replies all belong to the original. Done here so every way into a
    /// thread gets it, not each caller.
    init(note: FeedNote) {
        // Who reposted it, kept before the swap to the original drops it, so
        // the page still says "X reposted" (Logen 12-14).
        self.repostedBy = note.repostedBy
        self.note = FeedService.shared.threadTarget(for: note)
        let config = ConfigService.shared.config
        // Shown in the feed already: the page opens the same way.
        let rootId = NIP10Thread.rootEventId(kind: self.note.kind, tags: self.note.tags) ?? self.note.id
        _showsMuted = State(initialValue: MutedWordReveal.shared.isThreadRevealed(rootId)
                            || MutedWordReveal.shared.isRevealed(self.note.id))
        _openedAs = State(initialValue: PostingAccount.resolve(active: config.activeAccountNpub, owner: config.ownerNpub))
    }
    /// The account replies from here post as: the one active when the note
    /// opened (opening another account's Vault line switches to it first),
    /// then whichever account a switch makes active. A switch while reading
    /// keeps the note open and moves the reply to the new account, never the
    /// old one (Logen 2026-11-19).
    @State private var openedAs: String
    @StateObject var feedService = FeedService.shared
    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService
    @Environment(\.presentationMode) var presentationMode
    
    @State var composeContext: ComposeContext?
    /// Carded / Uncarded (Settings › Appearance › Posts).
    @AppStorage(PostStyle.storageKey) var postStyleSetting = PostStyle.carded.rawValue
    @State var isLoadingReplies = false
    @State var pendingReplies: [FeedNote] = []
    /// Every reply this page fetched, kept here as well as in the shared feed:
    /// an account switch swaps the feed under an open thread (`ThreadReplyKeep`).
    @State var threadReplyNotes: [FeedNote] = []
    @State var parentNotes: [FeedNote] = []
    @State var isLoadingParents = false
    @State private var threadClient: WebSocketClient?
    /// The reply subscriptions, kept open while the page is on screen so a
    /// reply that lands later (yours once it broadcasts, or anyone's) shows up.
    @State var replyClients: [WebSocketClient] = []
    @State var cancellables = Set<AnyCancellable>()
    @State var showingProfilePubkey: String?
    @State private var showingNoteId: String?
    @State var showingMediaUrl: IdentifiableURL?
    @Namespace private var mediaZoom
    @State private var showingReportDialog = false
    @State private var showingDeleteConfirm = false
    @State private var showingBroadcastSheet = false
    @State private var noLightningAddressAlert = false

    @State var detailedReactions: [NostrEvent] = []
    /// Responses that aren't replies (spec "below the fold"): quotes,
    /// highlights, voice replies. Shown in their own section, not as rows.
    @State var otherResponses: [FeedNote] = []
    /// "Outside your web" opened: replies and quotes from people outside
    /// your Web of Trust show under it (`TrustGate`).
    @State var showsOutsideReplies = false
    /// Show was tapped on the page's muted words row (`mutedAbove`).
    @State var showsMuted: Bool
    /// Replies and context for the replies section (`ThreadReplyPool`).
    @State var replyPool = ThreadReplyPool()
    @State var detailedReposts: [NostrEvent] = []
    @State var detailedZaps: [NostrEvent] = []
    
    @State var showingZappersSheet = false
    @State var showingReactorsSheet = false
    @State var showingRepostersSheet = false

    // Expanded engagement across all thread notes (initialized from config in onAppear)
    @State var perNoteReactions: [String: [NostrEvent]] = [:]
    @State var perNoteReposts: [String: [NostrEvent]] = [:]
    @State var perNoteZaps: [String: [NostrEvent]] = [:]
    @State var isLoadingExpandedEngagement = false

    @State var focusedNoteId: String = ""

    /// Replies, likes and other responses come in one frame after the page's
    /// first on an iPhone (`BelowTheSlide`). The opened note and the thread
    /// above it are there from the first frame.
    @State var revealsBelow = !BelowTheSlide.waits

    /// Replies and the conversation above drawn as condensed lines, the same
    /// lines the threaded feed uses. The note you are reading always stays
    /// full size with its action bar, so replying is still one tap: that is
    /// what the old compact mode got wrong (#56). Remembered across threads.
    @AppStorage("thread.condensedReplies") var condensedReplies = false

    /// Owns every move of the page: the landing, then the reader's taps
    /// (`NoteDetailView+Landing`).
    @State var stage = MotionStage(readerKeepsIt: true)
    /// Where the rows are, for the one that becomes the main note.
    @State var rowFrames = TappedRowFrames()
    /// A tapped note is in focus: it stands in the middle of the screen, not
    /// on the landing line.
    @State var centresNote = false
    @State var centredNote = CentredNote()
    /// Keeps what is being read in place while the page fills in.
    @State var hold = ReadingHold()
    /// Height of the scroll view, for the room left under a short thread.
    @State private var viewportHeight: CGFloat = 0
    /// Space under the last row; counts toward the room above.
    private static let bottomPadding: CGFloat = 90

    var threadRootId: String {
        NIP10Thread.rootEventId(kind: note.kind, tags: note.tags) ?? note.id
    }

    /// The root's `kind:pubkey:d` address when it's an addressable or
    /// replaceable event. Comments root on `A` there, and an edited article
    /// has a new event id, so `#E` alone misses them.
    var threadRootCoordinate: String? {
        if note.kind == NIP10Thread.commentKind {
            return note.tags.first(where: { $0.count >= 2 && $0[0] == "A" })?[1]
        }
        guard threadRootId == note.id else { return nil }
        return NIP10Thread.coordinate(kind: note.kind, pubkey: note.pubkey, tags: note.tags)
    }

    var focusedNote: FeedNote {
        if focusedNoteId.isEmpty {
            return note
        }
        return feedService.findNote(id: focusedNoteId)
            ?? parentNotes.first(where: { $0.id == focusedNoteId })
            ?? note
    }

    var dynamicParents: [FeedNote] {
        var ancestors: [FeedNote] = []
        var current = focusedNote
        // A bad or crafted parent can point back into the chain: stop at a
        // note already seen (and at the 64 hops FeedThreadGrouping allows),
        // or this loops forever on the main thread.
        var seen: Set<String> = [current.id]
        while let parentId = current.parentEventId, ancestors.count < 64, seen.insert(parentId).inserted {
            if let parent = feedService.findNote(id: parentId) {
                ancestors.insert(parent, at: 0)
                current = parent
            } else if let parentFromList = parentNotes.first(where: { $0.id == parentId }) {
                ancestors.insert(parentFromList, at: 0)
                current = parentFromList
            } else {
                break
            }
        }
        return ancestors
    }

    /// All notes visible to this thread view: the live feed, the opened note
    /// itself, and every fetched ancestor (parentNotes / parentNotesCache).
    /// Ancestors never enter feedService.notes, so filtering replies against
    /// feedService.notes alone drops any branch that passes through a parent —
    /// e.g. focus a grandparent and the parent (plus the reply you came from)
    /// silently disappears.
    var allThreadNotes: [FeedNote] {
        var seen = Set<String>()
        var pool: [FeedNote] = []
        for n in feedService.notes where seen.insert(n.id).inserted { pool.append(n) }
        if seen.insert(note.id).inserted { pool.append(note) }
        for n in parentNotes where seen.insert(n.id).inserted { pool.append(n) }
        for n in threadReplyNotes where seen.insert(n.id).inserted { pool.append(n) }
        for n in feedService.parentNotesCache.values where seen.insert(n.id).inserted { pool.append(n) }
        return pool
    }

    /// The opened note and the notes above it: always shown, whoever wrote them.
    var contextNoteIds: Set<String> {
        Set([note.id, focusedNote.id] + dynamicParents.map(\.id))
    }

    /// Replies under the opened note, at any depth. `feedService.notes` holds
    /// every note in memory, Global's firehose included, so replies go
    /// through the one gate (`WebGate`: blocks, mutes, your web) and the spam
    /// check. Replies from outside your web are folded with everything under
    /// them, behind "Outside your web".
    /// Replies hidden only by a muted word stay in, named in `wordMuted`: the
    /// section folds them into one row.
    func threadReplySplit(in all: [FeedNote]) -> (inside: [FeedNote], outside: [FeedNote], wordMuted: Set<String>) {
        let fullGate = replyGate
        let gate = MutedWordRows.gateKeepingWordRows(fullGate)
        let always = replyAlwaysShown
        // Only a repost or a reply needs a note's author by id: built on the
        // first such lookup, not for all of memory on every redraw.
        var byId: [String: String]?
        func author(of id: String) -> String? {
            if byId == nil { byId = Dictionary(all.map { ($0.id, $0.pubkey) }, uniquingKeysWith: { first, _ in first }) }
            return byId?[id]
        }
        var verdicts: [String: WebGate.Verdict] = [:]
        func verdict(_ n: FeedNote) -> WebGate.Verdict {
            if let v = verdicts[n.id] { return v }
            let v = WebGate.judge(.feed(n, authorOf: author(of:)), in: gate, always: always)
            verdicts[n.id] = v
            return v
        }
        let split = ThreadReplyVisibility.split(under: replyTargetId, in: all, id: \.id, parentId: \.parentEventId, isHidden: { n in
            verdict(n) == .blocked || FeedNote.isNoiseOrSpam(content: n.content, tags: n.tags)
        }, isOutside: { n in
            verdict(n) != .inside
        })
        return (split.inside, split.outside,
                MutedWordRows.wordMutedIds(split.inside + split.outside, gate: fullGate, authorOf: author(of:)))
    }

    /// The gate replies and quotes go through: your web, blocks and mutes.
    /// The Everyone shield is Global's alone; a thread keeps to your web.
    var replyGate: WebGate.Web { feedService.feedGate }

    /// Always shown, whatever the web says: you, and whoever wrote the notes
    /// this thread is about.
    var replyAlwaysShown: Set<String> {
        Set([configService.activeAccountHexPubkey, note.pubkey, focusedNote.pubkey] + dynamicParents.map(\.pubkey))
    }

    var replyTargetId: String {
        (focusedNote.kind == 6 && focusedNote.repostedEventId != nil) ? focusedNote.repostedEventId! : focusedNote.id
    }

    private var noteDetailFeedActions: FeedActions {
        .make(feedService: feedService, nostrService: nostrService)
    }

    var body: some View {
        let above = mutedAbove
        return ScrollViewReader { proxy in
            ScrollView {
                ThreadPageLayout(viewportHeight: viewportHeight, reachesLine: hasContentAbove,
                                 reachesCentre: centresNote && hasContentAbove, centred: centredNote, bottomPadding: Self.bottomPadding) {
                    VStack(alignment: .leading, spacing: 12) {
                        // Thread History (Parents) — only revealed once all parents are loaded
                        if !above.shown.isEmpty && !isLoadingParents {
                            threadHistory(above.shown, proxy: proxy)
                                .transition(.threadRow)
                        }

                        // Loading indicator while thread is being fetched
                        if isLoadingParents && note.parentEventId != nil {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(Color.havenPurple)
                                Text("Loading thread\u{2026}")
                                    .font(.appSystem(size: 12, weight: .medium, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .transition(.opacity)
                        }
                    }
                    .holdSection(.above, hold)

                    // The note's container: it stays when the note in it
                    // changes, so the page always has it to scroll to.
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 0).id(Self.landingMark)
                        if focusedNoteBlockState == .placeholder {
                            blockedNotePlaceholder
                        } else if above.isFolded {
                            mutedPageRow
                        } else {
                            // Main Note (focused hero note) + engagement merged into one card
                            mainNoteSection()
                        }
                    }
                    .centreMark(viewportHeight: viewportHeight)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named(Self.contentSpace))
                    } action: {
                        hold.noteMoved(to: $0)
                        landOnOpenedNote(proxy)
                    }
                    // Over the rows it rises from. Last: under another
                    // modifier the layout doesn't see it.
                    .zIndex(1)

                    VStack(alignment: .leading, spacing: 12) {
                        if focusedNoteBlockState != .placeholder && !above.isFolded && revealsBelow {
                            repliesSection(proxy: proxy)
                                .transition(.opacity)

                            otherResponsesSection
                                .transition(.opacity)
                        }
                    }
                    .holdSection(.below, hold)
                }
                .coordinateSpace(.named(Self.contentSpace))
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.pageSpace)).minY } action: {
                    stage.moved()
                    hold.contentMoved(to: $0)
                }
                .padding(.bottom, Self.bottomPadding)
                // iPad: a note's text runs to a readable measure down the
                // middle of the pane rather than the full 13in. The scroll
                // view and its background stay full width.
                .readableWidthCap()
                // No refresh pull: the page updates live. Pulling down from
                // the top closes it instead, like a sheet.
                .pullDownToClose { presentationMode.wrappedValue.dismiss() }
            }
            // The gap to the landing line. A margin rather than padding, so
            // top-anchored scrolls stop on the line instead of the bar's edge,
            // and a note with nothing above it sits on the line too.
            .contentMargins(.top, TapLandingLine.gap, for: .scrollContent)
            .coordinateSpace(.named(Self.pageSpace))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                viewportHeight = $0
                hold.viewportHeight = $0
                stage.placed()
            }
            .reportsFinger(to: stage)
            .environment(\.readingHold, hold)
            .onAppear { holdReading(proxy) }
            .onChange(of: viewportHeight) { _, _ in landOnOpenedNote(proxy) }
            .task {
                guard !revealsBelow else { return }
                // The next frame: the slide has started, and only the
                // replies on screen are built (lazy lists).
                NextFrame.run { revealsBelow = true }
            }
            // Blocked the author of the reply you tapped into: back to the
            // note you opened, as the reply itself is now hidden.
            .onChange(of: focusedNoteBlockState) { _, state in
                guard state == .backToOpened else { return }
                backToOpenedNote(proxy)
            }
            .onChange(of: focusedNoteId) { _, newId in
                guard !newId.isEmpty else { return }
                // What comes back changes heights: not during the move.
                stage.whenStill {
                    fetchEngagement(for: newId)
                    fetchRepliesForNote(newId)
                }
            }
        }
        .background(Color.platformWindowBackground)
        .navigationTitle("")
        .environment(\.feedActions, noteDetailFeedActions)
        .hashtagLinks()

        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        #endif
        .toolbar {
            ToolbarItem(placement: .automatic) {
                HStack(spacing: 8) {
                    // Condensed / full replies
                    IconFilterButton(
                        icon: condensedReplies ? "list.bullet.indent" : "rectangle.grid.1x2",
                        tooltip: condensedReplies ? "Condensed replies" : "Full replies",
                        isSelected: condensedReplies,
                        color: .havenPurple
                    ) {
                        toggleCondensed()
                    }

                    // Both act on the note shown full size. Behind the
                    // blocked placeholder that is the blocked person's note;
                    // behind the muted words row, one the reader can't see.
                    if focusedNoteBlockState != .placeholder && !above.isFolded {
                        // Reply button
                        IconFilterButton(
                            icon: "arrowshape.turn.up.left.fill",
                            tooltip: "Reply",
                            isSelected: false,
                            color: .havenPurple
                        ) {
                            // The toolbar replies to whatever note is focused, the
                            // same target the focused card's own reply button uses.
                            // Pointing it at the entry note instead let the two
                            // buttons disagree once you tapped into a reply.
                            composeContext = ComposeContext(replyTo: feedService.replyTarget(for: focusedNote), quoteTo: nil)
                        }

                        // Event info / re-broadcast
                        IconFilterButton(
                            icon: "antenna.radiowaves.left.and.right",
                            tooltip: "Broadcast",
                            isSelected: false,
                            color: .havenPurple
                        ) {
                            showingBroadcastSheet = true
                        }
                    }
                }
            }
        }
        .sheet(item: $composeContext) { ctx in
            ComposeView(onDismiss: { composeContext = nil }, replyTo: ctx.replyTo, quoteTo: ctx.quoteTo,
                        postAs: openedAs)
                .environmentObject(nostrService)
                .environmentObject(configService)
        }
        .sheet(isPresented: $showingReportDialog) {
            UGCReportingDialog(eventId: note.id, pubkey: note.pubkey, onDismiss: { showingReportDialog = false }) {
                nostrService.objectWillChange.send()
                showingReportDialog = false
            }
            .environmentObject(nostrService)
            .environmentObject(configService)
        }
        .onAppear {
            rebuildReplyPool()
            watchReplyPoolNotes()
            fetchAllThreadEngagement()
            // Coming back to the page keeps what it already showed; the
            // fetch below adds to it (each list skips ids it already has).
            if focusedNoteId.isEmpty {
                focusedNoteId = note.id
            }
            fetchParents()
            fetchReplies()
            feedService.fetchNoteStats(for: note.id)
            let profile = nostrService.profiles[note.pubkey]
            if profile == nil {
                nostrService.fetchMissingProfiles(for: [note.pubkey])
            }
        }
        .onChange(of: replyPoolInputs) { old, new in
            // Another note, or a block: now. Posts that came in: at rest.
            if old.target != new.target || old.gate != new.gate {
                rebuildReplyPool()
            } else {
                stage.whenResting { rebuildReplyPool() }
            }
        }
        .onChange(of: configService.config.activeAccountNpub) { _, active in
            openedAs = PostingAccount.resolve(active: active, owner: configService.config.ownerNpub)
        }
        .onDisappear {
            threadClient?.disconnect()
            replyClients.forEach { $0.disconnect() }
            replyClients.removeAll()
            cancellables.removeAll()
        }
        .sheet(item: Binding<IdentifiableString?>(
            get: { showingProfilePubkey.map { IdentifiableString(id: $0) } },
            set: { showingProfilePubkey = $0?.id }
        )) { p in
            ProfileView(pubkey: p.id, onDismiss: { showingProfilePubkey = nil })
        }
        .sheet(item: Binding<IdentifiableString?>(
            get: { showingNoteId.map { IdentifiableString(id: $0) } },
            set: { showingNoteId = $0?.id }
        )) { noteId in
            NoteDetailViewWrapper(noteId: noteId.id, onDismiss: { showingNoteId = nil })
                .environmentObject(nostrService)
                .environmentObject(configService)
        }
        .mediaViewer(item: $showingMediaUrl, namespace: mediaZoom)
        .sheet(isPresented: $showingBroadcastSheet) {
            // Broadcast follows focus for the same reason Reply does: the
            // toolbar acts on the note you are looking at, not the one you
            // happened to arrive on.
            EventBroadcastSheet(note: focusedNote)
                .environmentObject(nostrService)
                .environmentObject(configService)
        }
        .sheet(isPresented: $showingZappersSheet) {
            ZappersListView(zaps: parsedZaps, recipients: zapRecipients, onDismiss: { showingZappersSheet = false })
                .environmentObject(nostrService)
        }
        .sheet(isPresented: $showingReactorsSheet) {
            ReactorsListView(reactors: reactorsMapped, onDismiss: { showingReactorsSheet = false })
                .environmentObject(nostrService)
        }
        .sheet(isPresented: $showingRepostersSheet) {
            RepostersListView(pubkeys: repostersMapped, onDismiss: { showingRepostersSheet = false })
                .environmentObject(nostrService)
        }
        .alert("No Lightning Address", isPresented: $noLightningAddressAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("This user hasn't configured a lightning address, so they can't receive zaps.")
        }
        .alert("Delete Post", isPresented: $showingDeleteConfirm) {
            Button("Delete", role: .destructive) {
                nostrService.deleteNote(id: note.id)
                FeedService.shared.removeNote(id: note.id)
                presentationMode.wrappedValue.dismiss()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Request deletion of this post? Not all relays honor NIP-09 deletion requests.")
        }
    }
}
