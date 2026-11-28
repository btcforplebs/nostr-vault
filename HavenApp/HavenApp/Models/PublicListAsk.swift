import Foundation

/// When an account's own lists (mute list, emoji list) are also asked of the
/// public relays that usually hold them (`MuteListStore.extraRelays`):
/// at most once a day per list and account. The account's own relays are
/// asked every launch. Before this, every launch reached purplepag.es,
/// relay.damus.io and relay.primal.net even when every list the user set
/// pointed elsewhere (launch perf review 2026-11-28 #2). Edits still ask them
/// every time, so a change never builds on an old copy.
enum PublicListAsk {
    static func defaultsKey(_ list: String, account: String) -> String {
        "\(list).publicAsk.\(account)"
    }

    static func isDue(_ list: String, account: String, defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        ProfileRefreshPlan.isDue(lastCheck: defaults.object(forKey: defaultsKey(list, account: account)) as? Date, now: now)
    }

    /// Counts the day once one of `publicRelays` answered: an offline launch
    /// asks again next time.
    static func noteAnswered(_ list: String, account: String, answeredBy: Set<String>, publicRelays: [String],
                             defaults: UserDefaults = .standard, now: Date = Date()) {
        let wanted = Set(publicRelays.map(RelayMatrix.key))
        guard answeredBy.contains(where: { wanted.contains(RelayMatrix.key($0)) }) else { return }
        defaults.set(now, forKey: defaultsKey(list, account: account))
    }
}
