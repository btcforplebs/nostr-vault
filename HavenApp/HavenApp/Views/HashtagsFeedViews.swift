import SwiftUI
import Combine

/// The Hashtags feed: posts carrying the hashtags you follow (your kind 10015
/// interest list). Same scope as the hashtag sheet: people you follow first,
/// then your network, Everyone only through the app-wide shield.
struct HashtagsFeedSection<Row: View, ThreadRow: View>: View {
    /// Threaded layout: whole conversations instead of loose posts.
    let threaded: Bool
    /// Draws one post the way the main feed does (navigation, actions).
    let row: (FeedNote) -> Row
    /// Draws one conversation the way the main feed's threaded layout does.
    let threadRow: (FeedThread<FeedNote>) -> ThreadRow

    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService
    @ObservedObject private var feedService = FeedService.shared
    @ObservedObject private var interests = InterestListService.shared
    @ObservedObject private var guide = FillYourVaultCoordinator.shared
    @StateObject private var model = HashtagFeedModel(tags: [])
    /// What is on screen: the model's posts, held still while the list moves.
    @StateObject private var hold = HashtagPostsHold<FeedNote>(stage: .feed)
    @StateObject private var suggestions = HashtagSuggestionsModel()
    /// The chip narrowing the feed to one tag; nil is All.
    @State private var selected: String?
    @State private var showingFollowFailed = false

    init(
        threaded: Bool,
        @ViewBuilder row: @escaping (FeedNote) -> Row,
        @ViewBuilder threadRow: @escaping (FeedThread<FeedNote>) -> ThreadRow
    ) {
        self.threaded = threaded
        self.row = row
        self.threadRow = threadRow
    }

    private var everyone: Bool { configService.config.globalShowsEveryone }
    /// Under 5 follows (Everyone still locked) the web is empty or tiny.
    /// Rather than show nothing, the topic feed opens to everyone, screened,
    /// and says so: it is where a new account finds its first people
    /// (`TrustScopeLock.hashtagsScreened`).
    private var unfilteredForNewAccount: Bool {
        TrustScopeLock.hashtagsScreened(everyoneIsOn: everyone, followCount: feedService.trustLockFollowCount,
                                        noWebYet: feedService.hasNoWebOfTrustYet)
    }
    /// Once the open list is being screened it stays screened while this
    /// view lives: the empty web of trust is rebuilt every 2 minutes, and the
    /// moment the guide's follows give it names, flipping to the network
    /// feed wiped the list under the reader (Tron, 2026-10-08).
    @State private var screenLatched = false
    private var screened: Bool { !everyone && (unfilteredForNewAccount || screenLatched) }
    /// The guide is up below 5: strangers first, follows capped
    /// (GuideTopicOrder), and no older pages of follows' backlogs.
    private var guideOrder: Bool {
        GuideTopicOrder.applies(phase: guide.phase, follows: guide.meter.count)
    }
    /// In the guide, someone followed here after the feed loaded moves out
    /// of the strangers and under the same 2-post cap at once.
    private var shownFollows: [FeedNote] {
        guard guideOrder else { return hold.shown.follows }
        let followed = Set(feedService.followedPubkeys)
        return GuideTopicOrder.capped(hold.shown.follows + hold.shown.others.filter { followed.contains($0.pubkey) }) { $0.pubkey }
    }
    private var shownOthers: [FeedNote] {
        guard guideOrder else { return hold.shown.others }
        let followed = Set(feedService.followedPubkeys)
        return hold.shown.others.filter { !followed.contains($0.pubkey) }
    }
    private var shownTags: [String] {
        if let selected, interests.hashtags.contains(selected) { return [selected] }
        return interests.hashtags
    }

    var body: some View {
        VStack(spacing: 12) {
            if !configService.activeAccountHexPubkey.isEmpty {
                AddHashtagsField(follow: followMany, alreadyFollowed: interests.hashtags)
            }
            if interests.hashtags.isEmpty {
                noTagsState
            } else {
                chipRow
                if screened { unfilteredBanner }
                if hold.shown.isEmpty {
                    noPostsState
                }
                if threaded {
                    threadedList
                } else {
                    LazyVStack(spacing: 12) {
                        if guideOrder {
                            othersRows
                            followsRows
                        } else {
                            followsRows
                            othersRows
                        }
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .onAppear {
            interests.refreshIfNeeded()
            restart()
            hold.showNow(read: read)
        }
        .onDisappear { model.stop() }
        .onReceive(feedService.ownFeedRefresh) { model.reload(restart) }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("BlockedAccountsUpdated"))) { _ in model.pruneBlocked() }
        // Both say so just before they change; the hold reads after it.
        .onReceive(model.objectWillChange) { hold.changed(paging: model.loadingOlder, read: read) }
        .onReceive(feedService.objectWillChange) { hold.changed(paging: model.loadingOlder, read: read) }
        .onChange(of: threaded) { _, _ in hold.showNow(read: read) }
        .onChange(of: interests.hashtags) { _, tags in
            if let selected, !tags.contains(selected) { self.selected = nil }
            restart()
        }
        .onChange(of: selected) { _, _ in restart() }
        // Your web changed: the follow list or trust graph arrived after the
        // feed opens, you followed someone here, or you switched accounts. A count
        // missed a swap that kept the size, so this listens to the web itself.
        .onReceive(TrustPathService.webChanged) { restart() }
        .onChange(of: everyone) { _, _ in restart() }
        .onChange(of: feedService.wotCacheRead) { _, _ in restart() }
        .alert("Couldn't save", isPresented: $showingFollowFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your relays didn't answer, so your hashtag list wasn't changed. Try again in a moment.")
        }
    }

    @ViewBuilder
    private var followsRows: some View {
        let notes = shownFollows
        if !notes.isEmpty {
            sectionHeader("From people you follow")
            ForEach(notes) { note in
                withPills(row(note), [note.pubkey]).onAppear {
                    // Capped in the guide: paging their backlog would only load hidden posts.
                    if !guideOrder { model.rowAppeared(note, in: .follows) }
                }
            }
            if model.loadingOlder == .follows { olderSpinner }
        }
    }

    @ViewBuilder
    private var othersRows: some View {
        let others = shownOthers
        if !others.isEmpty {
            if !everyone && !screened { sectionHeader("More from your network") }
            ForEach(others) { note in
                withPills(row(note), [note.pubkey]).onAppear { model.rowAppeared(note, in: .others) }
            }
            if model.loadingOlder == .others { olderSpinner }
        }
    }

    /// Your own posts count with your follows, like the hashtag sheet.
    private func restart() {
        var follows = Set(feedService.followedPubkeys)
        if !configService.activeAccountHexPubkey.isEmpty { follows.insert(configService.activeAccountHexPubkey) }
        if interests.hashtags.isEmpty {
            model.stop()
            suggestions.load(follows: Set(feedService.followedPubkeys), excluding: [])
            return
        }
        if unfilteredForNewAccount { screenLatched = true }
        if everyone { screenLatched = false }
        let trust = screened ? nil : feedService.globalTrustSet()
        // No web of trust yet: the open list is screened for bots and farms
        // (TopicFeedFilter) rather than shown raw.
        model.start(tags: shownTags, follows: follows, trust: trust, screen: screened)
    }

    private var unfilteredBanner: some View {
        Label("Unfiltered: people you don't know yet", systemImage: "eye")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .accessibilityLabel("Unfiltered. These posts are from people you don't know yet.")
    }

    private func setFollowing(_ tag: String, _ followed: Bool) {
        Task {
            if await !interests.setFollowing(tag, followed) { showingFollowFailed = true }
        }
    }

    /// Every tag from the add field, as one published list.
    private func followMany(_ tags: [String]) async -> Bool {
        let ok = await interests.setFollowing(tags, true)
        if !ok { showingFollowFailed = true }
        return ok
    }

    // MARK: Chips

    /// All, then one chip per followed tag. Tap narrows; long press unfollows.
    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", isSelected: selected == nil) { selected = nil }
                ForEach(interests.hashtags, id: \.self) { tag in
                    chip("#\(tag)", isSelected: selected == tag) {
                        selected = selected == tag ? nil : tag
                    }
                    .contextMenu {
                        Button(role: .destructive) { setFollowing(tag, false) } label: {
                            Label("Unfollow #\(tag)", systemImage: "minus.circle")
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func chip(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.appSystem(size: 13, weight: .semibold))
                .lineLimit(1)
                .foregroundColor(isSelected ? .onAccent : .accentText)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isSelected ? Color.havenPurple : Color.havenPurple.opacity(0.12))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: Empty states

    private var noTagsState: some View {
        VStack(spacing: 12) {
            Image(systemName: "number").font(.appSystem(size: 30)).foregroundColor(.accentText.opacity(0.7))
            Text("Follow a hashtag to see it here")
                .font(.appSystem(size: 16, weight: .bold))
            if suggestions.isLoading && suggestions.tags.isEmpty {
                ProgressView().padding(.top, 8)
            } else if suggestions.tags.isEmpty {
                Text("Tap a #hashtag in any post to follow it.")
                    .font(.appSubheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Text("Popular with people you follow")
                    .font(.appSubheadline.weight(.semibold))
                    .foregroundColor(.secondary)
                    .padding(.top, 8)
                VStack(spacing: 0) {
                    ForEach(suggestions.tags, id: \.self) { tag in
                        suggestionRow(tag)
                        if tag != suggestions.tags.last { Divider() }
                    }
                }
                .background(Color.havenPurple.opacity(0.05))
                .cornerRadius(10)
            }
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 48)
    }

    private func suggestionRow(_ tag: String) -> some View {
        let followed = interests.isFollowing(tag)
        return HStack {
            Text("#\(tag)")
                .font(.appSystem(size: 15, weight: .semibold))
                .lineLimit(1)
            Spacer()
            Button { setFollowing(tag, !followed) } label: {
                HStack(spacing: 6) {
                    Image(systemName: followed ? "checkmark" : "plus")
                        .font(.appSystem(size: 12, weight: .semibold))
                    Text(followed ? "Following" : "Follow")
                        .font(.appSystem(size: 13, weight: .semibold))
                }
                .foregroundColor(followed ? .onAccent : .accentText)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(followed ? Color.havenPurple : Color.havenPurple.opacity(0.12))
                .cornerRadius(6)
            }
            .buttonStyle(.plain)
            .disabled(configService.activeAccountHexPubkey.isEmpty)
            .accessibilityLabel(followed ? "Unfollow #\(tag)" : "Follow #\(tag)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var noPostsState: some View {
        VStack(spacing: 10) {
            if model.isLoading {
                ProgressView()
                Text(HashtagFeedEmptyText.loading)
                    .font(.appSubheadline)
                    .foregroundColor(.secondary)
            } else {
                // Under "Unfiltered" the list is everyone's, so it says so
                // rather than "from people you follow or your network".
                Text(HashtagFeedEmptyText.empty(everyone: everyone, screened: screened))
                    .font(.appSubheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                if HashtagFeedEmptyText.pointsAtShield(everyone: everyone, screened: screened) {
                    Text("The shield above shows everyone.")
                        .font(.appCaption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 48)
    }

    // MARK: Threaded

    /// The posts there are now. Threaded, both sections are grouped into
    /// conversations in one pass, so a reply from your network and one from a
    /// follow land in the same card. A card goes on top when anyone you
    /// follow posted in it: "following first" still holds, and no
    /// conversation is split across the two sections.
    private func read() -> HashtagPosts<FeedNote> {
        var posts = HashtagPosts(follows: model.fromFollows, others: model.fromOthers)
        guard threaded else { return posts }
        let blocked = configService.activeAccountBlockedHexPubkeys
        let mutes = MuteListStore.shared.active
        // Screened, the order is the ranking (posts people responded to first).
        posts.isRanked = model.screening
        posts.threads = FeedThreadGrouping.build(notes: posts.follows + posts.others, keepFeedOrder: model.screening,
                                                 isWordMuted: { MutedWordRows.hiddenByWordsOnly($0, mutes: mutes) }) { id in
            guard let note = feedService.findNote(id: id), !blocked.contains(note.pubkey) else { return nil }
            return note
        }
        return posts
    }

    private var threadedList: some View {
        let followIds = Set(hold.shown.follows.map(\.id))
        let withFollows = hold.shown.threadsWithFollows
        let rest = hold.shown.otherThreads
        // In the guide: at most 2 conversations per person you follow, below the strangers.
        let top = guideOrder
            ? GuideTopicOrder.capped(withFollows) { thread in thread.entries.first { followIds.contains($0.note.id) }?.note.pubkey }
            : withFollows
        return LazyVStack(spacing: 12) {
            if guideOrder { threadedRest(rest) }
            if !top.isEmpty {
                sectionHeader("From people you follow")
                ForEach(top) { thread in
                    withPills(threadRow(thread), thread.entries.map(\.note.pubkey)).onAppear {
                        if !guideOrder, thread.id == top.last?.id { model.reachedEnd(of: .follows) }
                    }
                }
                if model.loadingOlder == .follows { olderSpinner }
            }
            if !guideOrder { threadedRest(rest) }
        }
    }

    @ViewBuilder
    private func threadedRest(_ rest: [FeedThread<FeedNote>]) -> some View {
        if !rest.isEmpty {
            if !everyone && !screened { sectionHeader("More from your network") }
            ForEach(rest) { thread in
                withPills(threadRow(thread), thread.entries.map(\.note.pubkey)).onAppear {
                    if thread.id == rest.last?.id { model.reachedEnd(of: .others) }
                }
            }
            if model.loadingOlder == .others { olderSpinner }
        }
    }

    /// "+ Follow Name" under the row while the meter is up (GuideFollowPills).
    private func withPills<V: View>(_ content: V, _ pubkeys: [String]) -> some View {
        VStack(spacing: 4) {
            content
            if guide.meterShowing {
                GuideFollowPillRow(authors: GuideFollowPills.authors(pubkeys, self: configService.activeAccountHexPubkey))
            }
        }
    }

    private var olderSpinner: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.appSubheadline.weight(.semibold))
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 8)
    }
}

/// One look at recent posts by the people you follow, to suggest the
/// hashtags they use most.
@MainActor
final class HashtagSuggestionsModel: ObservableObject {
    @Published private(set) var tags: [String] = []
    @Published private(set) var isLoading = false

    private var clients: [WebSocketClient] = []
    private var cancellables = Set<AnyCancellable>()
    private var collected: [String: [[String]]] = [:]
    private var loadedFor: Set<String> = []
    private var excluded: Set<String> = []
    private var generation = 0

    /// Asks again only when the follow list changed.
    func load(follows: Set<String>, excluding followed: Set<String>) {
        excluded = followed
        guard !follows.isEmpty else {
            stop()
            tags = []
            isLoading = false
            return
        }
        guard follows != loadedFor else {
            recompute()
            return
        }
        stop()
        loadedFor = follows
        generation += 1
        let gen = generation
        collected = [:]
        isLoading = true

        let filter: [String: Any] = [
            "kinds": [1],
            "authors": Array(follows.sorted().prefix(FeedService.trustedAuthorsCap)),
            "limit": 500,
        ]
        let subId = "tagtop-\(UUID().uuidString.prefix(8))"
        guard let data = try? JSONSerialization.data(withJSONObject: ["REQ", subId, filter] as [Any]),
              let req = String(data: data, encoding: .utf8) else {
            isLoading = false
            return
        }
        let relays = ConfigService.shared.config.accountFeedRelays.compactMap(URL.init(string:))
        var answered = 0
        for relay in relays {
            let client = WebSocketClient()
            client.isTemporary = true
            // NIP-42 on your own relays: a refused REQ is signed for and sent again.
            client.answerRelayAuth()
            clients.append(client)
            var sent = false
            client.$connectionState
                .sink { [weak client] state in
                    guard state == .connected, !sent, let client else { return }
                    sent = true
                    client.send(text: req)
                }
                .store(in: &cancellables)
            client.messageSubject
                .receive(on: DispatchQueue.main)
                .sink { [weak self] message in
                    guard let self, self.generation == gen,
                          let data = message.data(using: .utf8),
                          let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
                          array.count >= 2, let type = array[0] as? String,
                          array[1] as? String == subId else { return }
                    if type == "EOSE" {
                        answered += 1
                        self.recompute()
                        if answered >= relays.count { self.finish(gen) }
                    } else if type == "EVENT", array.count >= 3,
                              let ev = array[2] as? [String: Any],
                              let id = ev["id"] as? String,
                              let tags = ev["tags"] as? [[String]] {
                        self.collected[id] = tags
                    }
                }
                .store(in: &cancellables)
            client.connect(url: relay)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.finish(gen) }
    }

    func stop() {
        clients.forEach { $0.disconnect() }
        clients = []
        cancellables.removeAll()
    }

    private func finish(_ gen: Int) {
        guard generation == gen, isLoading else { return }
        recompute()
        isLoading = false
        stop()
    }

    private func recompute() {
        tags = HashtagSuggestions.top(Array(collected.values), excluding: excluded)
    }
}
