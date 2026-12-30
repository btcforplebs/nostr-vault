import Combine
import Foundation

/// The active account's group relays and chats as Messages, its swipe-up and
/// the Groups feed show them (`MessagesRelay`). Follows `GroupService`, the
/// read marks, the mutes and the relays' names, and works the rows out at most
/// a few times a second, so a burst of messages redraws a screen once and
/// nothing is sorted while drawing. Asks no relay for anything.
@MainActor
final class MessagesRelays: ObservableObject {
    static let shared = MessagesRelays()

    @Published private(set) var rows: [MessagesRelay] = []
    /// The relay whose chats Messages is on, for the swipe-up's checkmark. Not published.
    var showing: String?

    private var account = ""
    private var following = Set<AnyCancellable>()

    private static func key(_ account: String) -> String { "messages.relays.v1.\(account)" }

    /// Called by `GroupService.start`.
    func start() {
        guard following.isEmpty else { return }
        GroupService.shared.objectWillChange.map { _ in () }
            .merge(with: GroupSeenStore.shared.objectWillChange.map { _ in () },
                   GroupMuteStore.shared.objectWillChange.map { _ in () },
                   RelayPageStore.shared.objectWillChange.map { _ in () })
            // Not a debounce: a relay that never goes quiet must still show.
            .throttle(for: .milliseconds(250), scheduler: RunLoop.main, latest: true)
            // "Will change": the change is in place one turn later.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &following)
    }

    func relay(_ url: String) -> MessagesRelay? { rows.first { $0.url == url } }

    func chat(_ ref: GroupRef) -> MessagesChat? { relay(ref.relayURL)?.chats.first { $0.ref == ref } }

    /// Also called straight after an account loads, so the old one's rows are never drawn for the new one.
    func refresh() {
        let groups = GroupService.shared, seen = GroupSeenStore.shared, mutes = GroupMuteStore.shared
        let pages = RelayPageStore.shared
        if groups.account != account {
            account = groups.account
            rows = Self.saved(account)
        }
        guard !account.isEmpty else { return }
        let old = Dictionary(rows.flatMap(\.chats).map { ($0.ref, $0) }, uniquingKeysWith: { a, _ in a })
        let chats = groups.entries.map { entry -> MessagesChat in
            let ref = entry.ref, state = groups.states[ref], before = old[ref]
            var chat = MessagesChat(ref: ref, name: GroupService.displayName(entry, state: state))
            if state?.info == nil, let before { chat.name = before.name }
            chat.picture = state?.info.map(\.picture) ?? before?.picture
            chat.quiet = mutes.isQuiet(ref, account: account)
            chat.voice = GroupLive.count(state?.voiceParticipants)
            chat.problem = groups.problem(for: ref)
            chat.fill(messages: state?.timeline.messages ?? [], loaded: state?.loaded == true,
                      seen: seen.seen(ref, account: account), old: before)
            return chat
        }
        let next = MessagesRelay.list(chats, requested: groups.requested.map(\.ref),
                                      name: { pages.name($0) }, icon: { pages.info($0)?.icon })
        guard next != rows else { return }
        rows = next
        if let data = try? JSONEncoder().encode(next) { UserDefaults.standard.set(data, forKey: Self.key(account)) }
    }

    private static func saved(_ account: String) -> [MessagesRelay] {
        guard !account.isEmpty, let data = UserDefaults.standard.data(forKey: key(account)) else { return [] }
        return (try? JSONDecoder().decode([MessagesRelay].self, from: data)) ?? []
    }

    /// Factory Reset: what is held here would be saved again. The saved rows
    /// carry their account in the key, so the settings sweep takes the others'.
    func forgetForReset() {
        if !account.isEmpty { UserDefaults.standard.removeObject(forKey: Self.key(account)) }
        account = ""
        rows = []
        showing = nil
    }
}
