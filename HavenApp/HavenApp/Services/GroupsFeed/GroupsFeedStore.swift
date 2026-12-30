import Combine
import Foundation

/// The Groups feed's bar and row: which relay, which feeds it has, which is
/// open, who is live or in voice. Worked out when something changes, never
/// while drawing, and apart from the posts, so a post coming in doesn't
/// redraw them. Asks no relay for anything, but for what a relay runs, once
/// a day while its feed is open (`RelayPageChecks`, as on the relay's page).
@MainActor
final class GroupsFeedStore: ObservableObject {
    static let shared = GroupsFeedStore()

    struct Relay: Equatable, Identifiable {
        let url: String
        let name: String
        let icon: URL?
        var id: String { url }
    }

    struct Room: Equatable, Identifiable {
        let ref: GroupRef
        let name: String
        let picture: URL?
        let people: [String]
        var id: GroupRef { ref }
    }

    /// Everything the bar and the row draw.
    struct Page: Equatable {
        /// nil: no group relay (or not known yet, `isKnown`).
        var relay: Relay?
        /// Your relays, newest activity first.
        var relays: [Relay] = []
        var spot = GroupsFeedSpot.tab(.notes)
        var tabs: [GroupsFeedTab] = [.notes]
        /// "…": the special feeds anyone may read.
        var feeds: [RelayFeed] = []
        var isLive = false
        var inVoice = false
        /// Your list of groups came in (or was saved).
        var isKnown = false
        /// A chat on this relay has something new.
        var hasUnread = false

        var address: String? { relay.map { spot.address(on: $0.url) } }
    }

    @Published private(set) var page = Page()
    /// The chosen relay's voice rooms: the ones with people first.
    @Published private(set) var rooms: [Room] = []

    private var account = ""
    private var places = GroupsFeedPlaces()
    private var following = Set<AnyCancellable>()
    private var checking: Task<Void, Never>?
    private var checkedRelay = ""

    /// Called by `GroupService.start`.
    func start() {
        guard following.isEmpty else { return }
        GroupService.shared.objectWillChange.map { _ in () }
            .merge(with: MessagesRelays.shared.objectWillChange.map { _ in () },
                   RelayPageStore.shared.objectWillChange.map { _ in () },
                   GroupVoiceService.shared.objectWillChange.map { _ in () },
                   GroupsFeedLive.shared.objectWillChange.map { _ in () })
            // Not a debounce: a relay that never goes quiet must still show.
            .throttle(for: .milliseconds(250), scheduler: RunLoop.main, latest: true)
            // "Will change": the change is in place one turn later.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &following)
        ConfigService.shared.activeAccountSwitches
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &following)
        refresh()
    }

    func refresh() {
        let groups = GroupService.shared
        let active = ConfigService.shared.activeAccountHexPubkey
        if active != account {
            account = active
            places = Self.saved(active)
            checkedRelay = ""
        }
        guard !account.isEmpty else { set(Page(), rooms: []); return }
        // Still the last account's groups: the saved place stands in.
        let isMine = groups.account == account
        let entries = isMine ? groups.entries : []
        let rows = isMine ? MessagesRelays.shared.rows : []
        var urls = rows.map(\.url)
        for entry in entries where !urls.contains(entry.ref.relayURL) { urls.append(entry.ref.relayURL) }
        let isKnown = isMine && (groups.listLoaded || !urls.isEmpty)

        var next = Page()
        next.isKnown = isKnown
        next.relays = urls.map(Self.relay)
        if !entries.isEmpty { offerStar() }
        guard let url = places.current(joined: isKnown ? urls : nil) else { set(next, rooms: []); return }
        next.relay = Self.relay(url)
        GroupsFeedLive.shared.follow(url)

        let here = entries.filter { $0.ref.relayURL == url }
        let rooms = here.filter { groups.voiceSupport($0.ref)?.hasRoom == true }.map { entry in
            Room(ref: entry.ref, name: GroupService.displayName(entry, state: groups.states[entry.ref]),
                 picture: groups.states[entry.ref]?.info?.pictureURL,
                 people: groups.inVoice(entry.ref, session: GroupVoiceService.shared.session))
        }
        // Without all of its groups' answers the saved button stays.
        if !rooms.isEmpty || (!here.isEmpty && here.allSatisfy { groups.states[$0.ref]?.info != nil }) {
            change { $0.voice(!rooms.isEmpty, on: url) }
        }
        let answer = RelayPageStore.shared.entries[url]?.answer
        let live = !GroupsFeedLive.shared.live.isEmpty
        next.isLive = live
        next.inVoice = rooms.contains { !$0.people.isEmpty }
        next.feeds = GroupsFeedMenu.feeds(answer)
        next.tabs = places.tabs(url, streams: live || answer?.services.contains(.streaming) == true)
        next.spot = places.spot(url, tabs: next.tabs)
        next.hasUnread = rows.first { $0.url == url }.map { $0.unread > 0 } ?? false
        set(next, rooms: rooms.sorted { a, b in
            if a.people.isEmpty != b.people.isEmpty { return b.people.isEmpty }
            if a.people.count != b.people.count { return a.people.count > b.people.count }
            let order = a.name.localizedCaseInsensitiveCompare(b.name)
            return order == .orderedSame ? a.ref.groupId < b.ref.groupId : order == .orderedAscending
        })
    }

    private func set(_ next: Page, rooms: [Room]) {
        if page != next { page = next }
        if self.rooms != rooms { self.rooms = rooms }
    }

    private static func relay(_ url: String) -> Relay {
        let store = RelayPageStore.shared
        return Relay(url: url, name: store.name(url), icon: store.info(url)?.iconURL)
    }

    // MARK: - Picking

    /// Opens `url` where you last were on it, or at `spot`.
    func open(_ url: String, at spot: GroupsFeedSpot? = nil) {
        refresh()
        change { $0.open(url, at: spot, now: Int(Date().timeIntervalSince1970)) }
        refresh()
    }

    func open(_ spot: GroupsFeedSpot) {
        guard let url = page.relay?.url else { return }
        open(url, at: spot)
    }

    /// The relay on screen is the one to come back to, whichever way it was picked.
    func opened() {
        guard let url = page.relay?.url, places.relay != url else { return }
        open(url)
    }

    /// What the relay's posts turned out to be.
    func found(_ shown: GroupsFeedBook.Shown, complete: Bool, on url: String) {
        let before = places
        change { $0.found(notes: shown.hasNotes, media: shown.hasMedia, complete: complete, on: url) }
        if places != before { refresh() }
    }

    // MARK: - What the relay runs

    /// Once a day, after the posts: its special feeds and whether it streams.
    func checkServices() {
        guard let url = page.relay?.url, checkedRelay != url else { return }
        checkedRelay = url
        checking?.cancel()
        guard RelayPageStore.shared.answer(url) == nil else { return }
        checking = Task {
            guard await RelayPageChecks.allows(url), !Task.isCancelled,
                  let info = await RelayPageChecks.info(url).info, !Task.isCancelled else { return }
            RelayPageStore.shared.remember(info, for: url)
            let result = await RelayPageChecks.run(url, info: info)
            guard !Task.isCancelled, result.complete else { return }
            RelayPageStore.shared.keep(result.answer, for: url)
        }
    }

    // MARK: - Saved

    private func change(_ edit: (inout GroupsFeedPlaces) -> Void) {
        var next = places
        edit(&next)
        guard next != places else { return }
        places = next
        guard !account.isEmpty, let data = try? JSONEncoder().encode(next) else { return }
        UserDefaults.standard.set(data, forKey: GroupsFeedPlaces.key(account))
    }

    private static func saved(_ account: String) -> GroupsFeedPlaces {
        guard !account.isEmpty, let data = UserDefaults.standard.data(forKey: GroupsFeedPlaces.key(account)) else { return .init() }
        return (try? JSONDecoder().decode(GroupsFeedPlaces.self, from: data)) ?? .init()
    }

    /// Someone's first group: Groups joins the starred feeds, once.
    private func offerStar() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: FeedMenuEntry.groupsOfferedKey) else { return }
        defaults.set(true, forKey: FeedMenuEntry.groupsOfferedKey)
        guard let starred = FeedMenuEntry.starringGroups(FeedMenuEntry.starredFromSettings) else { return }
        defaults.set(FeedMenuOrder.encode(starred.map(\.rawValue)), forKey: FeedMenuEntry.starredKey)
    }

    /// Factory Reset: the places are saved again otherwise.
    func forgetForReset() {
        checking?.cancel()
        GroupsFeedModel.shared.forgetForReset()
        GroupsFeedLive.shared.forgetForReset()
        if !account.isEmpty { UserDefaults.standard.removeObject(forKey: GroupsFeedPlaces.key(account)) }
        account = ""
        places = .init()
        set(Page(), rooms: [])
    }
}
