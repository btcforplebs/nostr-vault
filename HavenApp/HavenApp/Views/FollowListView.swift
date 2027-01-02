import SwiftUI
import Combine

/// The page a profile's Following / Followers counts open: everyone on either
/// list, split into people you follow, your web of trust and everyone else,
/// with a Follow button on each row. Tapping a row pushes that profile onto
/// this page's own stack.
struct FollowListView: View {
    /// The profile whose lists these are.
    let subject: String
    let subjectName: String
    /// Contact-list order.
    let following: [String]
    /// Follower → when their list naming `subject` was published.
    let followers: [String: Int64]
    /// The profile header's numbers, repeated on the tabs so the list says
    /// the same number it was opened from.
    let followingTotal: FollowerTotal?
    let followersTotal: FollowerTotal?
    /// The profile header's follower number as it read it ("103", "40+",
    /// "—"), so the tab repeats it (Logen f4396781, matches Android).
    let followersNumber: String?
    /// Follower Counts from Vertex was on: the number counts everyone
    /// ("In network"), not only your web ("In web of trust").
    let followersNetwork: Bool
    /// True while the follower list is known to be partial.
    let followersHaveMore: Bool
    /// Finished follower pages, so the loader can ask again after an empty one.
    var followerPagesDone = 0
    /// True when `followers` is the subject's own complete ledger, so every
    /// row follows the viewer and the "follows you" tag would say nothing.
    let isViewersOwnFollowers: Bool
    /// People who follow the viewer, for the "follows you" tag.
    let followsViewer: Set<String>
    /// Spam, hidden from both lists.
    let hidden: Set<String>
    var onLoadMoreFollowers: (() -> Void)? = nil

    @State private var tab: FollowListTab
    @State private var query = ""
    @State private var showOutside = false
    @State private var path: [FollowListRoute] = []
    @State private var trustRank: [String: Int] = [:]
    @State private var webOfTrust: Set<String> = []
    @State private var sortByTab = FollowListSortMemory.shared.sorts
    @StateObject private var follows = FollowListFollowWatch()
    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService
    @Environment(\.dismiss) private var dismiss

    init(
        subject: String,
        subjectName: String,
        startOn tab: FollowListTab,
        following: [String],
        followers: [String: Int64],
        followingTotal: FollowerTotal?,
        followersTotal: FollowerTotal?,
        followersNumber: String? = nil,
        followersNetwork: Bool = true,
        followersHaveMore: Bool,
        followerPagesDone: Int = 0,
        isViewersOwnFollowers: Bool,
        followsViewer: Set<String>,
        hidden: Set<String>,
        onLoadMoreFollowers: (() -> Void)? = nil
    ) {
        self.subject = subject
        self.subjectName = subjectName
        self.following = following
        self.followers = followers
        self.followingTotal = followingTotal
        self.followersTotal = followersTotal
        self.followersNumber = followersNumber
        self.followersNetwork = followersNetwork
        self.followersHaveMore = followersHaveMore
        self.followerPagesDone = followerPagesDone
        self.isViewersOwnFollowers = isViewersOwnFollowers
        self.followsViewer = followsViewer
        self.hidden = hidden
        self.onLoadMoreFollowers = onLoadMoreFollowers
        _tab = State(initialValue: tab)
    }

    private var sort: FollowListSort { sortByTab[tab] ?? .trusted }

    /// Spam, plus everyone the active account blocks: both are dropped from
    /// both lists and from the counts beside the switch. The lists
    /// themselves are untouched, so an unblock brings them back.
    private var dropped: Set<String> {
        FollowListLogic.dropped(spam: hidden, blocked: configService.activeAccountBlockedHexPubkeys)
    }

    var body: some View {
        NavigationStack(path: $path) {
            list
                .navigationTitle(subjectName)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(tab.title.lowercased())")
                #else
                .searchable(text: $query, prompt: "Search \(tab.title.lowercased())")
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel("Close")
                    }
                    ToolbarItem(placement: .primaryAction) { sortMenu }
                }
                #if os(iOS)
                .toolbarBackground(Color.platformWindowBackground, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                #endif
                .navigationDestination(for: FollowListRoute.self) { route in
                    ProfileView(pubkey: route.pubkey, embeddedInNavigation: true)
                }
                .background(Color.platformWindowBackground.ignoresSafeArea())
        }
        #if os(macOS)
        // On iPhone and iPad the lane is drawn above every sheet already.
        .overlay(alignment: .top) { PillLaneStack() }
        #endif
        .onAppear(perform: loadTrust)
        // Follower pages add people the group has not judged yet.
        .onChange(of: followers.count) { _, _ in loadTrust() }
    }

    // MARK: - List

    private var list: some View {
        let sections = currentSections
        return ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                if sections.isEmpty {
                    emptyState
                } else {
                    ForEach(sections, id: \.group) { section in
                        Section {
                            if section.group != .outside || showOutside || !query.isEmpty {
                                ForEach(section.people, id: \.pubkey) { person in
                                    row(person)
                                    Divider().padding(.leading, 72)
                                }
                            }
                        } header: {
                            sectionHeader(section)
                        }
                    }
                }

                if tab == .followers, followersHaveMore, let onLoadMoreFollowers {
                    ProgressView()
                        .padding(.vertical, 20)
                        // A new identity per finished page, so a loader still
                        // on screen after a page asks for the next one.
                        .id(followerPagesDone)
                        .onAppear(perform: onLoadMoreFollowers)
                }
            }
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.immediately)
        .solidTopEdge()
        // Title, search and the switch stay put on a solid bar; rows and the
        // pinned group headers slide under it, never show through it.
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                tabPicker
                if let showing = showingLine {
                    Text(showing)
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
            .frame(maxWidth: 720)
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)
            .background(Color.platformWindowBackground)
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    private var currentSections: [FollowListSection] {
        FollowListLogic.sections(
            people: people(for: tab),
            // Held since the page opened, so a tap changes only its button
            // (FollowListPlacement).
            follows: follows.grouping,
            webOfTrust: webOfTrust,
            trustRank: trustRank,
            hidden: dropped,
            sort: sort,
            query: query
        )
    }

    private func people(for tab: FollowListTab) -> [FollowListPerson] {
        switch tab {
        case .following:
            return followingRows.enumerated().map { index, key in
                person(key, recency: Int64(index))
            }
        case .followers:
            return followers.map { key, at in person(key, recency: at) }
        }
    }

    /// Your own Following tab keeps an unfollowed row while the page is open
    /// (FollowListPlacement.rows); anyone else's list is as it was loaded.
    private var followingRows: [String] {
        subject == configService.activeAccountHexPubkey ? follows.rows(following) : following
    }

    private func person(_ key: String, recency: Int64) -> FollowListPerson {
        let profile = nostrService.profiles[key]
        return FollowListPerson(
            pubkey: key,
            name: profile?.bestName ?? Self.shortNpub(key),
            nip05: profile?.nip05 ?? "",
            recency: recency
        )
    }

    private var tabPicker: some View {
        Picker("List", selection: $tab) {
            Text("Following \(followingTotal?.text ?? FollowerTotal.short(followingShown))")
                .tag(FollowListTab.following)
            Text("\(followersNetwork ? "In network" : "In web of trust") \(followersNumber ?? followersTotal?.text ?? "—")")
                .tag(FollowListTab.followers)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    /// "Showing 100 of 1.3k" when the open tab holds fewer people than its
    /// number. Blocked people and spam are left out of the rows, so the
    /// line counts what is on screen.
    private var showingLine: String? {
        switch tab {
        case .following:
            return FollowerTotal.showingLine(listed: followingShown, total: followingTotal)
        case .followers:
            // The rows hold everyone the relays name, so only an "in
            // network" number gets "Showing X of M" (as Android does).
            return followersNetwork
                ? FollowerTotal.showingLine(listed: followersShown, total: followersTotal) : nil
        }
    }

    /// The rows each list shows, so a blocked person is gone from both the
    /// rows and the "Showing" line.
    private var followingShown: Int {
        FollowListLogic.shownCount(following, dropped: dropped)
    }

    private var followersShown: Int {
        FollowListLogic.shownCount(Array(followers.keys), dropped: dropped)
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: Binding(
                get: { sort },
                set: { newValue in
                    sortByTab[tab] = newValue
                    FollowListSortMemory.shared.sorts[tab] = newValue
                }
            )) {
                ForEach(FollowListSort.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort, \(sort.title)")
    }

    private func sectionHeader(_ section: FollowListSection) -> some View {
        let collapsible = section.group == .outside && query.isEmpty
        return HStack(spacing: 6) {
            Text(section.group.title.uppercased())
                .font(.appSystem(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundColor(.secondary)
            Text("\(section.people.count)")
                .font(.appSystem(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(.secondary)
            Spacer()
            if collapsible {
                Image(systemName: "chevron.right")
                    .font(.appSystem(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                    .rotationEffect(.degrees(showOutside ? 90 : 0))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: collapsible ? 44 : 32)
        .background(Color.platformWindowBackground)
        .contentShape(Rectangle())
        .onTapGesture {
            guard collapsible else { return }
            withAnimation(Motion.fade) { showOutside.toggle() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(collapsible ? .isButton : [])
        .accessibilityHint(collapsible ? (showOutside ? "Hides this group" : "Shows this group") : "")
    }

    private var emptyState: some View {
        Text(emptyText)
            .font(.appSystem(size: 14))
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
    }

    private var emptyText: String {
        if !query.isEmpty { return "No one matches “\(query)”" }
        return tab == .following ? "Not following anyone yet" : "No followers found yet"
    }

    // MARK: - Row

    private func row(_ person: FollowListPerson) -> some View {
        let isViewer = person.pubkey == configService.activeAccountHexPubkey
        return FollowListRow(
            pubkey: person.pubkey,
            name: person.name,
            profile: nostrService.profiles[person.pubkey],
            followsYou: !isViewer && !(tab == .followers && isViewersOwnFollowers) && followsViewer.contains(person.pubkey),
            followState: isViewer ? nil : follows.state(for: person.pubkey),
            onOpen: {
                // This page already shows that profile, and you are not
                // someone to open from a list of your own.
                guard !isViewer, person.pubkey != subject else { return }
                path.append(FollowListRoute(pubkey: person.pubkey))
            },
            onToggleFollow: { follows.toggle(person.pubkey, name: person.name) }
        )
        .onAppear { follows.needProfile(person.pubkey, from: nostrService) }
    }

    private func loadTrust() {
        let feed = FeedService.shared
        // The relay's graph loads lazily; this reads it if nothing has yet.
        _ = feed.relayTabTrustedPubkeys()
        // The "Web of Trust" group is who the one gate lets in, nobody wider
        // (Logen 11-27). The extended network only orders the rows.
        let gate = feed.feedGate
        webOfTrust = Set((following + Array(followers.keys)).filter { WebGate.isInside($0, in: gate) })
        var rank: [String: Int] = [:]
        for (index, key) in feed.extendedNetworkPubkeys.enumerated() where rank[key] == nil {
            rank[key] = index
        }
        trustRank = rank
    }

    static func shortNpub(_ hex: String) -> String {
        let npub = Bech32.encode(hrp: "npub", data: Data(hexString: hex) ?? Data()) ?? hex
        return String(npub.prefix(16)) + "…"
    }
}

private extension View {
    /// iOS 26 blurs content up into the bar; this page's bar is solid.
    @ViewBuilder
    func solidTopEdge() -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            self.scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
    }
}

struct FollowListRoute: Hashable {
    let pubkey: String
}

/// The sort chosen on each tab, kept for the rest of the session.
@MainActor
final class FollowListSortMemory {
    static let shared = FollowListSortMemory()
    var sorts: [FollowListTab: FollowListSort] = [:]
}

// MARK: - Row view

struct FollowListRow: View {
    let pubkey: String
    let name: String
    let profile: FeedProfile?
    let followsYou: Bool
    /// nil hides the button (your own row).
    let followState: FollowButtonState?
    let onOpen: () -> Void
    let onToggleFollow: () -> Void
    /// A profile that never arrives stops shimmering after a while.
    @State private var gaveUpWaiting = false
    @State private var shimmer = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            // The row's tap target. The Follow button is a sibling, never
            // inside it: a Button nested in a Button never gets the tap.
            HStack(alignment: .top, spacing: 12) {
                AvatarView(url: profile?.pictureURL, pubkey: pubkey, size: 44, neutralPlaceholder: true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(name)
                            .font(.appSystem(size: 15, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        if let nip05 = profile?.nip05, !nip05.isEmpty {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.appSystem(size: 11))
                                .foregroundColor(Color.havenVerified)
                                .accessibilityLabel("Verified")
                        }
                        if followsYou {
                            Text("Follows you")
                                .font(.appSystem(size: 10, weight: .semibold))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.secondary.opacity(0.16)))
                                .fixedSize()
                        }
                    }
                    bio
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)

            if let followState {
                FollowListButton(state: followState, name: name, action: onToggleFollow)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
        .task(id: pubkey) {
            guard profile == nil else { return }
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            gaveUpWaiting = true
        }
    }

    /// Always two lines tall, so rows keep one height as profiles land.
    @ViewBuilder
    private var bio: some View {
        if profile == nil && !gaveUpWaiting {
            Text(verbatim: "Loading this person's bio so it can be shown here on two lines")
                .font(.appSystem(size: 13))
                .lineLimit(2, reservesSpace: true)
                .redacted(reason: .placeholder)
                .opacity(shimmer ? 0.5 : 1.0)
                .animation(Motion.shimmer, value: shimmer)
                .onAppear { if Motion.shimmer != nil { shimmer = true } }
                .accessibilityHidden(true)
        } else {
            // Plain text: links in a bio are not tappable here, so the whole
            // row stays one tap target.
            Text(verbatim: CleanMode.shown(FollowListLogic.bioLine(profile?.about) ?? " "))
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
        }
    }
}

enum FollowButtonState: Equatable {
    case follow
    case following
    /// Tapped before the follow list loaded; lands once it does.
    case pending(follow: Bool)
}

/// Filled "Follow", outlined "Following". The drawn capsule is 30pt tall; the
/// hit area is at least 44pt.
struct FollowListButton: View {
    let state: FollowButtonState
    /// Whose button this is, so VoiceOver and Voice Control can tell rows apart.
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(filled ? .onAccent : .primary)
                .frame(minWidth: 84, minHeight: 30)
                .background(
                    Capsule().fill(filled ? Color.havenPurple : Color.clear)
                )
                .overlay(
                    Capsule().strokeBorder(filled ? Color.clear : Color.secondary.opacity(0.45), lineWidth: 1)
                )
                .opacity(isPending ? 0.6 : 1)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(filled ? "Follow \(name)" : "Following \(name)")
        .accessibilityHint(filled ? "" : "Unfollows")
    }

    private var filled: Bool {
        switch state {
        case .follow: return true
        case .following: return false
        case .pending(let follow): return !follow
        }
    }

    private var isPending: Bool {
        if case .pending = state { return true }
        return false
    }

    private var label: String { filled ? "Follow" : "Following" }
}

// MARK: - Follow state

/// Watches only the viewer's follow list, so the page redraws for a follow
/// and not for every note the main feed takes in.
@MainActor
final class FollowListFollowWatch: ObservableObject {
    @Published private(set) var followed: [String] = FeedService.shared.followedPubkeys
    /// The follows the rows are grouped by: held from when the list is
    /// known, unlike the buttons' `followed` (FollowListPlacement).
    @Published private(set) var grouping: Set<String> = []
    /// Taps queued until the follow list loads: pubkey → follow?
    @Published private var queued: [String: Bool] = [:]
    private let placement = FollowListPlacement()
    private var known = FeedService.shared.followListIsKnown
    private var cancellable: AnyCancellable?
    private var knownWatch: AnyCancellable?
    private var profileBatch = Set<String>()
    private var profileFlush: DispatchWorkItem?

    init() {
        let feed = FeedService.shared
        grouping = placement.groups(feed.followedPubkeys, known: known)
        cancellable = feed.$followedPubkeys
            .receive(on: RunLoop.main)
            .sink { [weak self] list in
                guard let self else { return }
                self.followed = list
                self.known = feed.followListIsKnown
                let groups = self.placement.groups(list, known: self.known)
                if groups != self.grouping { self.grouping = groups }
                // A queued tap has landed once the list agrees with it.
                let set = Set(list)
                self.queued = self.queued.filter { key, follow in set.contains(key) != follow }
            }
        // The list becoming known without changing (a confirmed load of the
        // same follows) fixes the groups from then on.
        knownWatch = Publishers.CombineLatest3(feed.$hasAttemptedContactLoad, feed.$isLoadingContacts, feed.$contactListConfirmed)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.known = feed.followListIsKnown
                let groups = self.placement.groups(feed.followedPubkeys, known: self.known)
                if groups != self.grouping { self.grouping = groups }
            }
    }

    /// Your own Following tab's rows, held like the groups.
    func rows(_ following: [String]) -> [String] {
        placement.rows(following, known: known)
    }

    func state(for pubkey: String) -> FollowButtonState {
        if let follow = queued[pubkey] { return .pending(follow: follow) }
        return followed.contains(pubkey) ? .following : .follow
    }

    /// Changes the follow at once. A refusal leaves the list untouched, so
    /// the button rolls straight back; the banner offers Undo on success.
    func toggle(_ pubkey: String, name: String) {
        set(pubkey, name: name, follow: !followed.contains(pubkey), offerUndo: true)
    }

    /// Undo names its direction: if the change was already rolled back, it
    /// does nothing rather than flip the follow again.
    private func set(_ pubkey: String, name: String, follow: Bool, offerUndo: Bool) {
        let feed = FeedService.shared
        let banner = FollowNotificationManager.shared
        guard followed.contains(pubkey) != follow else { return }
        // The list changes now; if the new list cannot be published the feed
        // puts it back and the button follows.
        let failed = FollowActions.publishFailed(name, follow: follow, subjects: [pubkey])
        let result = follow
            ? feed.followUser(pubkey, onPublishFailed: failed)
            : feed.unfollowUser(pubkey, onPublishFailed: failed)
        switch result {
        case .success:
            let undo: (() -> Void)? = offerUndo ? { [weak self] in
                self?.set(pubkey, name: name, follow: !follow, offerUndo: false)
            } : nil
            banner.add(recipientName: name, kind: follow ? .followed : .unfollowed, undo: undo, subjects: [pubkey])
        case .failure(.contactsNotLoaded), .failure(.listUnavailable):
            queued[pubkey] = follow
            banner.addPending(pubkey: pubkey, recipientName: name, follow: follow)
        case .failure(let err):
            banner.add(recipientName: name, kind: .failed(Self.message(err, follow: follow)))
        }
    }

    /// Profiles load in small batches as rows scroll into view.
    func needProfile(_ pubkey: String, from nostr: NostrService) {
        guard nostr.profiles[pubkey] == nil else { return }
        profileBatch.insert(pubkey)
        profileFlush?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.profileBatch.isEmpty else { return }
            nostr.fetchMissingProfiles(for: Array(self.profileBatch))
            self.profileBatch.removeAll()
        }
        profileFlush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private static func message(_ err: FeedService.FollowActionError, follow: Bool) -> String {
        switch err {
        case .alreadyFollowing: return follow ? "Already following" : "Unfollow failed"
        case .cannotUnfollowSelf: return follow ? "Follow failed" : "Can't unfollow yourself"
        case .readOnly: return ContactManager.publishFailedMessage(follow: follow, readOnly: true)
        case .contactsNotLoaded, .listUnavailable:
            return follow ? "Following once your follow list loads…" : "Unfollowing once your follow list loads…"
        }
    }
}
